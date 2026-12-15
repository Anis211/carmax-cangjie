package carmax_server.ai

import std.collection.*
import std.convert.*
import std.math.*
import std.env.*
import std.sync.*
import std.time.*
import stdx.encoding.json.*
import carmax_server.util.*

public const EMBEDDING_DIMENSIONS = 1536
const DEFAULT_OPENAI_EMBEDDING_MODEL = "text-embedding-3-small"
const DEFAULT_GEMINI_EMBEDDING_MODEL = "gemini-embedding-001"
const GEMINI_BATCH_LIMIT = 100
const OPENAI_BATCH_LIMIT = 2048
const EMBEDDING_RETRIES = 4
const EMBEDDING_MEMO_MAX = 2000
const EMBEDDING_CALL_TIMEOUT_MILLIS = 30_000
let EMBEDDING_BACKOFF_BASE = Duration.millisecond * 250
let EMBEDDING_QUOTA_COOLDOWN = Duration.minute * 10

let embeddingLock = Mutex()
let embeddingMemo = HashMap<String, Array<Float64>>()
let embeddingMemoOrder = ArrayList<String>()
var quotaExhaustedAt: ?MonoTime = None

public class Embedder {
    public Embedder(public let provider: String, let baseUrl: String, public let model: String, let apiKey: String,
        let dimensions: ?Int64, let transport: Transport, let backoffBase!: Duration = EMBEDDING_BACKOFF_BASE) {}

    public func embed(texts: Array<String>): (Array<?Array<Float64>>, Int64) {
        let vectors = Array<?Array<Float64>>(texts.size, repeat: None)
        let pending = ArrayList<Int64>()
        for (index in 0..texts.size) {
            match (readMemo(texts[index])) {
                case Some(known) => vectors[index] = known
                case None => pending.add(index)
            }
        }
        if (pending.isEmpty()) {
            return (vectors, 0)
        }
        if (embeddingQuotaBlocked()) {
            throw AiError(429, "Embedding provider credit balance exhausted", code: "credit_balance_exhausted")
        }
        var tokens = 0
        var start = 0
        let limit = batchLimit()
        while (start < pending.size) {
            let chunk = pending.toArray()[start..min(start + limit, pending.size)]
            let reply = try {
                withRetries(EMBEDDING_RETRIES, backoffBase, None, isRetryable) {
                    => request(chunk |> map { index: Int64 => texts[index] } |> collectArray)
                }
            } catch (e: AiError) {
                noteQuotaFailure(e)
                throw e
            }
            let items = jsonObjects(reply.get("data"))
            for (position in 0..items.size) {
                let slot = match (items[position].get("index")) {
                    case Some(n: JsonInt) => n.getValue()
                    case _ => position
                }
                if (slot < 0 || slot >= chunk.size) {
                    continue
                }
                if (let Some(vector) <- floatsOf(items[position].get("embedding"))) {
                    vectors[chunk[slot]] = vector
                    writeMemo(texts[chunk[slot]], vector)
                }
            }
            recordAiCost("embedding", usageCost(model, reply.get("usage")), estimated: usageCostIsEstimate(reply.get("usage")))
            tokens += match (reply.get("usage")) {
                case Some(usage: JsonObject) => Int64.tryParse(jsonScalar(usage.get("total_tokens"))) ?? 0
                case _ => 0
            }
            start += limit
        }
        (vectors, tokens)
    }

    func request(input: Array<String>): JsonObject {
        let body = jsonObjectOf([("model", JsonString(model)),
            ("input", JsonArray(input |> map { text: String => (JsonString(text) as JsonValue).getOrThrow() } |> collectArrayList)),
            ("encoding_format", JsonString("float"))])
        if (let Some(size) <- dimensions) {
            body.put("dimensions", JsonInt(size))
        }
        let reply = try {
            send(transport, "${baseUrl}/embeddings", body, [("Authorization", "Bearer ${apiKey}")],
                MonoTime.now() + Duration.millisecond * EMBEDDING_CALL_TIMEOUT_MILLIS)
        } catch (e: AiError) {
            throw e
        } catch (e: Exception) {
            throw AiError(0, "${provider} embeddings: ${e.message}", code: "transport")
        }
        if (!reply.ok) {
            throw AiError(Int64(reply.status), "${provider} embeddings ${reply.status}: ${errorDetail(reply.body)}",
                code: providerErrorCode(reply.body))
        }
        JsonValue.fromStr(reply.body).asObject()
    }

    func batchLimit(): Int64 {
        match (Int64.tryParse(getVariable("EMBEDDING_BATCH_LIMIT") ?? "")) {
            case Some(limit) where limit > 0 => limit
            case _ => if (provider == "gemini" || provider == "openrouter") { GEMINI_BATCH_LIMIT } else { OPENAI_BATCH_LIMIT }
        }
    }

    func memoKey(text: String): String {
        "${model}|${dimensions.map { d: Int64 => d.toString() } ?? ""}|${text}"
    }

    func readMemo(text: String): ?Array<Float64> {
        synchronized(embeddingLock) {
            embeddingMemo.get(memoKey(text))
        }
    }

    func writeMemo(text: String, vector: Array<Float64>): Unit {
        let key = memoKey(text)
        synchronized(embeddingLock) {
            if (embeddingMemo.contains(key)) {
                embeddingMemoOrder.removeIf { known: String => known == key }
            }
            embeddingMemo[key] = vector
            embeddingMemoOrder.add(key)
            if (embeddingMemoOrder.size > EMBEDDING_MEMO_MAX) {
                embeddingMemo.remove(embeddingMemoOrder.remove(at: 0))
            }
        }
    }
}

public func embedder(transport!: Transport = httpsTransport): ?Embedder {
    let requested = (getVariable("EMBEDDING_PROVIDER") ?? "").trimAscii().toAsciiLower()
    let configuredModel = nonEmpty(getVariable("EMBEDDING_MODEL")).map { m: String => m.trimAscii() }
    let (provider, keyVar, baseUrl, model, dimensions) = match (requested) {
        case "gemini" => ("gemini", "GEMINI_API_KEY",
            nonEmpty(getVariable("GEMINI_EMBEDDING_BASE_URL")).map { url: String => url.trimAscii().trimEnd("/") } ??
                DEFAULT_GEMINI_CHAT_BASE_URL, configuredModel ?? DEFAULT_GEMINI_EMBEDDING_MODEL, Some(EMBEDDING_DIMENSIONS))
        case "openrouter" => ("openrouter", "OPENROUTER_API_KEY", QWEN_BACKENDS["openrouter"].baseUrl,
            configuredModel ?? "google/${DEFAULT_GEMINI_EMBEDDING_MODEL}", Some(EMBEDDING_DIMENSIONS))
        case _ => ("openai", "OPENAI_API_KEY", openAICompatibleBase(getVariable("OPENAI_EMBEDDING_BASE_URL")) ?? DEFAULT_OPENAI_BASE_URL,
            configuredModel ?? DEFAULT_OPENAI_EMBEDDING_MODEL, None<Int64>)
    }
    let key = nonEmpty(getVariable(keyVar)) ?? return None
    Embedder(provider, baseUrl, model, key.trimAscii(), dimensions, transport)
}

public func cosineSimilarity(left: Array<Float64>, right: Array<Float64>): ?Float64 {
    if (left.size != right.size || left.isEmpty()) {
        return None
    }
    var dot = 0.0
    var leftSquares = 0.0
    var rightSquares = 0.0
    for (index in 0..left.size) {
        dot += left[index] * right[index]
        leftSquares += left[index] * left[index]
        rightSquares += right[index] * right[index]
    }
    if (leftSquares == 0.0 || rightSquares == 0.0) {
        return None
    }
    let score = dot / (sqrt(leftSquares) * sqrt(rightSquares))
    if (score.isNaN() || score.isInf()) { None } else { score }
}

func floatsOf(value: ?JsonValue): ?Array<Float64> {
    let list = match (value) {
        case Some(found: JsonArray) => found
        case _ => return None
    }
    let floats = ArrayList<Float64>()
    for (index in 0..list.size()) {
        match (list[index]) {
            case n: JsonFloat => floats.add(n.getValue())
            case n: JsonInt => floats.add(Float64(n.getValue()))
            case _ => return None
        }
    }
    if (floats.isEmpty()) { None } else { floats.toArray() }
}

func embeddingQuotaBlocked(): Bool {
    synchronized(embeddingLock) {
        match (quotaExhaustedAt) {
            case Some(at) => MonoTime.now() - at < EMBEDDING_QUOTA_COOLDOWN
            case None => false
        }
    }
}

func noteQuotaFailure(error: AiError): Unit {
    if (!isPermanentQuotaError(error)) {
        return
    }
    let wasBlocked = embeddingQuotaBlocked()
    synchronized(embeddingLock) {
        quotaExhaustedAt = MonoTime.now()
    }
    if (!wasBlocked) {
        println("[Embedding] credit balance exhausted — pausing embedding calls for 10 minutes. Semantic retrieval is " +
            "degraded to lexical-only until the account is topped up.")
    }
}

func resetEmbeddingQuota(): Unit {
    synchronized(embeddingLock) {
        quotaExhaustedAt = None
        embeddingMemo.clear()
        embeddingMemoOrder.clear()
    }
}
