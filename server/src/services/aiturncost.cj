package carmax_server.services

import std.env.*
import stdx.crypto.crypto.*
import stdx.encoding.hex.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

const MAX_CHAT_KEY = 128
const TURN_ID_BYTES: Int32 = 16
let ORDER_TOOLS = ["order_parts", "add_to_cart", "review_cart", "remove_from_cart", "restore_to_cart", "checkout_cart"]
let turnIds = SecureRandom()

public class AiTurnLabels {
    public AiTurnLabels(public let turnId: String, public let scope: String, public let channel!: String = "",
        public let chatKey!: String = "", public let intent!: String = "", public let tool!: String = "",
        public let durationMs!: ?Int64 = None) {}
}

public func newAiTurnId(): String {
    toHexString(turnIds.nextBytes(TURN_ID_BYTES))
}

public func classifyTurnIntent(tool: String, listActive: Bool): String {
    if (ORDER_TOOLS.contains(tool)) {
        "order"
    } else if (listActive) {
        "list"
    } else if (tool == "") {
        "chat"
    } else if (tool == SCRAPE_TOOL) {
        "search"
    } else {
        "other"
    }
}

func optionalJsonText(value: String): JsonValue {
    if (value == "") { JsonNull() } else { JsonString(value) }
}

public func buildAiTurnCostRow(spent: AiCostSnapshot, labels: AiTurnLabels): ?JsonObject {
    if (spent.calls <= 0 || labels.turnId == "") {
        return None
    }
    let byKind = JsonObject()
    for ((kind, calls, cost) in spent.byKind) {
        byKind.put(kind, jsonOf([("calls", JsonInt(calls)), ("cost", JsonFloat(cost))]))
    }
    let chatKey = if (labels.chatKey.size > MAX_CHAT_KEY) { labels.chatKey[..MAX_CHAT_KEY] } else { labels.chatKey }
    jsonOf([("turn_id", JsonString(labels.turnId)), ("scope", JsonString(labels.scope)),
        ("channel", optionalJsonText(labels.channel)), ("chat_key", optionalJsonText(chatKey)),
        ("intent", optionalJsonText(labels.intent)), ("tool", optionalJsonText(labels.tool)), ("cost", JsonFloat(spent.cost)),
        ("calls", JsonInt(spent.calls)), ("by_kind", byKind), ("estimated", JsonBool(spent.estimated)),
        ("duration_ms", labels.durationMs.map { ms: Int64 => (JsonInt(ms) as JsonValue).getOrThrow() } ?? JsonNull())])
}

public func persistAiTurnCost(db: Db, spent: AiCostSnapshot, labels: AiTurnLabels): Bool {
    if ((getVariable("AI_TURN_COST_PERSIST") ?? "").trimAscii() == "0") {
        return false
    }
    let row = buildAiTurnCostRow(spent, labels) ?? return false
    try {
        db.query("insert into ai_turn_costs (turn_id, scope, channel, chat_key, intent, tool, cost, calls, by_kind, estimated, " +
            "duration_ms) select r.turn_id, r.scope, r.channel, r.chat_key, r.intent, r.tool, round(r.cost::numeric, 6), r.calls, " +
            "r.by_kind, r.estimated, r.duration_ms from jsonb_to_record($1::jsonb) as r(turn_id text, scope text, channel text, " +
            "chat_key text, intent text, tool text, cost float8, calls int, by_kind jsonb, estimated boolean, duration_ms int)",
            [row.toString()])
        true
    } catch (e: Exception) {
        println("[COST] could not persist ${labels.scope} row: ${e.message}")
        false
    }
}
