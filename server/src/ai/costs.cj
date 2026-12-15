package carmax_server.ai

import std.collection.*
import std.math.*
import std.sync.*
import stdx.encoding.json.*

public let GROUNDING_QUERY_USD = 14.0 / 1000.0
let TOKENS_PER_PRICE = 1_000_000.0
let COST_DIGITS = 6
let KIND_DIGITS = 5

class TokenPrice {
    TokenPrice(let input: Float64, let output: Float64, let cached: Float64) {}
}

let GEMINI_PRICES = HashMap<String, TokenPrice>([
    ("gemini-3.5-flash-lite", TokenPrice(0.3, 2.5, 0.03)),
    ("gemini-3.1-flash-lite", TokenPrice(0.25, 1.5, 0.025)),
    ("gemini-3-flash-preview", TokenPrice(0.5, 3.0, 0.05)),
    ("gemini-3.6-flash", TokenPrice(0.75, 3.75, 0.075)),
    ("gemini-3.7-flash", TokenPrice(0.75, 3.75, 0.075)),
    ("gemini-3.8-flash", TokenPrice(0.75, 3.75, 0.075)),
    ("gemini-embedding-001", TokenPrice(0.15, 0.0, 0.0))])
let GEMINI_FALLBACK = TokenPrice(0.75, 3.75, 0.075)

func priceFor(model: String): ?TokenPrice {
    var id = model.trimAscii()
    for (prefix in ["google/", "models/"]) {
        if (id.startsWith(prefix)) {
            id = id[prefix.size..]
        }
    }
    GEMINI_PRICES.get(id) ?? (if (id.startsWith("gemini-")) { Some(GEMINI_FALLBACK) } else { None })
}

public func estimateTokenCost(model: String, inputTokens: Int64, outputTokens: Int64, cachedTokens!: Int64 = 0): ?Float64 {
    let price = priceFor(model) ?? return None
    let cached = max(0, cachedTokens)
    let input = max(0, inputTokens - cached)
    (Float64(input) * price.input + Float64(cached) * price.cached + Float64(max(0, outputTokens)) * price.output) /
        TOKENS_PER_PRICE
}

class CostBucket {
    var calls = 0
    var cost = 0.0
    var estimates = 0
}

public class AiCostSnapshot {
    AiCostSnapshot(public let cost: Float64, public let calls: Int64, public let byKind: Array<(String, Int64, Float64)>,
        public let estimates!: Int64 = 0) {}

    public prop estimated: Bool {
        get() { estimates > 0 }
    }

    public func minus(earlier: AiCostSnapshot): AiCostSnapshot {
        let kinds = byKind |> map { entry: (String, Int64, Float64) =>
            let before = (earlier.byKind |> filter { e: (String, Int64, Float64) => e[0] == entry[0] } |> first) ?? (entry[0], 0, 0.0)
            (entry[0], entry[1] - before[1], entry[2] - before[2])
        } |> filter { entry: (String, Int64, Float64) => entry[1] > 0 } |> collectArray
        AiCostSnapshot(cost - earlier.cost, calls - earlier.calls, kinds, estimates: estimates - earlier.estimates)
    }

    public func format(scope: String): String {
        let parts = byKind |> map { entry: (String, Int64, Float64) => "${entry[0]}=${entry[1]}/$${fixed(entry[2], KIND_DIGITS)}" } |>
            collectArray
        let suffix = if (parts.isEmpty()) { "" } else { " ${String.join(parts, delimiter: " ")}" }
        "[COST][${scope}] $${fixed(cost, COST_DIGITS)}${if (estimated) { " (incl. estimate)" } else { "" }} calls=${calls}${suffix}"
    }
}

func fixed(value: Float64, digits: Int64): String {
    let scale = 10.0 ** Float64(digits)
    let whole = Int64(round(value * scale))
    let text = abs(whole).toString().padStart(digits + 1, padding: "0")
    "${if (whole < 0) { "-" } else { "" }}${text[..text.size - digits]}.${text[text.size - digits..]}"
}

let costLock = Mutex()
let costKinds = HashMap<String, CostBucket>()
let costOrder = ArrayList<String>()

public func recordAiCost(kind: String, cost: ?Float64, estimated!: Bool = false): Unit {
    synchronized(costLock) {
        if (!costKinds.contains(kind)) {
            costKinds[kind] = CostBucket()
            costOrder.add(kind)
        }
        costKinds[kind].calls++
        costKinds[kind].cost += cost ?? 0.0
        if (estimated) {
            costKinds[kind].estimates++
        }
    }
}

public func aiCostSnapshot(): AiCostSnapshot {
    synchronized(costLock) {
        let kinds = costOrder.toArray() |> map { kind: String => (kind, costKinds[kind].calls, costKinds[kind].cost) } |> collectArray
        AiCostSnapshot(kinds |> fold(0.0) { sum: Float64, e: (String, Int64, Float64) => sum + e[2] },
            kinds |> fold(0) { sum: Int64, e: (String, Int64, Float64) => sum + e[1] }, kinds,
            estimates: costOrder |> fold(0) { sum: Int64, kind: String => sum + costKinds[kind].estimates })
    }
}

public func usageCostIsEstimate(usage: ?JsonValue): Bool {
    match (usage) {
        case Some(found: JsonObject) => match (found.get("cost")) {
            case Some(_: JsonFloat) | Some(_: JsonInt) => false
            case _ => true
        }
        case _ => true
    }
}

public func usageCost(model: String, usage: ?JsonValue): ?Float64 {
    let found = (usage ?? return None) as JsonObject ?? return None
    match (found.get("cost")) {
        case Some(cost: JsonFloat) => return cost.getValue()
        case Some(cost: JsonInt) => return Float64(cost.getValue())
        case _ => ()
    }
    let number = { key: String => match (found.get(key)) {
        case Some(n: JsonInt) => n.getValue()
        case _ => 0
    } }
    let cached = match (found.get("prompt_tokens_details")) {
        case Some(details: JsonObject) => match (details.get("cached_tokens")) {
            case Some(n: JsonInt) => n.getValue()
            case _ => 0
        }
        case _ => 0
    }
    estimateTokenCost(model, number("prompt_tokens"), number("completion_tokens"), cachedTokens: cached)
}
