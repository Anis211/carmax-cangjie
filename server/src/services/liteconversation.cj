package carmax_server.services

import std.collection.*
import std.env.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.parts.*
import carmax_server.util.*

const MAX_LITE_HISTORY = 6
const MAX_LITE_HISTORY_CHARS = 600
const MAX_LITE_REPLY_CHARS = 1200
const MAX_LITE_INPUT_CHARS = 2000
const LITE_MAX_TOKENS = 400
const LITE_TEMPERATURE = 0.3

public class LiteReply {
    LiteReply(public let handoff: Bool, public let reply: String) {}
}

public func liteConversationEnabled(): Bool {
    lower(getVariable("MAXI_LITE_CONVERSATION") ?? "on") != "off"
}

public func buildLiteSystemPrompt(clock: BusinessClock): String {
    """
Ты — Макси, помощник магазина автозапчастей и автосервиса Carmax в Астане. Отвечай кратко, дружелюбно, на языке клиента.

Где мы (адреса пиши дословно, полностью):
- ${PARTS_SHOP_NAME}: ${PARTS_SHOP_ADDRESS}
- ${REPAIR_SHOP_NAME}: ${REPAIR_SHOP_ADDRESS}
${SHOPS_ARE_ACROSS_THE_ROAD}
Часы работы: ежедневно ${clock.openTime}–${clock.closeTime}.

Ты умеешь сам: поздороваться, поблагодарить, ответить, где мы находимся, объяснить, что ты подбираешь запчасти по названию (можно списком, можно разговорными словами) и записываешь в сервис, предложить написать, какие детали нужны.

Ты НЕ знаешь цен, наличия, сроков, статусов заказов и свободного времени в сервисе и никогда их не придумываешь. Не придумывай телефоны, ссылки и другие адреса.

Верни СТРОГО JSON без markdown: {"reply":"","handoff":false}
- "handoff": true, если клиент хочет: найти или купить конкретную деталь, узнать цену или наличие, оформить или изменить заказ, узнать статус заказа или ремонта, записаться в сервис, или пишет про свою машину/VIN, или прислал что-то, на что нужен поиск. Тогда "reply" пустой.
- Иначе "handoff": false и "reply" — твой ответ клиенту (1–3 предложения).
"""
}

public func liteHistory(stored: ArrayList<JsonObject>): ArrayList<JsonObject> {
    let lines = ArrayList<JsonObject>()
    for (message in stored) {
        let role = jsonText(message, "role")
        let content = clipRunes(stripSystemMetaTags(jsonText(message, "text")).trimAscii(), MAX_LITE_HISTORY_CHARS)
        if ((role == "user" || role == "assistant") && content != "") {
            lines.add(jsonObjectOf([("role", JsonString(role)), ("content", JsonString(content))]))
        }
    }
    ArrayList<JsonObject>(lines.toArray()[max(0, lines.size - MAX_LITE_HISTORY)..])
}

public func parseLiteReply(content: String): ?LiteReply {
    let parsed = try { extractJson(content) } catch (_: AiError) { return None }
    if (jsonTruthy(parsed.get("handoff"))) {
        return LiteReply(true, "")
    }
    let reply = clipRunes(jsonText(parsed, "reply").trimAscii(), MAX_LITE_REPLY_CHARS)
    if (reply == "") { None } else { LiteReply(false, reply) }
}

public func runLiteConversation(client: ChatAgent, stored: ArrayList<JsonObject>, userText: String, clock: BusinessClock):
    ?LiteReply {
    let text = userText.trimAscii()
    if (text == "") {
        return None
    }
    let messages = ArrayList<JsonObject>([jsonObjectOf([("role", JsonString("system")),
        ("content", JsonString(buildLiteSystemPrompt(clock)))])])
    messages.add(all: liteHistory(stored))
    messages.add(jsonObjectOf([("role", JsonString("user")), ("content", JsonString(clipRunes(text, MAX_LITE_INPUT_CHARS)))]))
    try {
        let completion = client.chat(messages, jsonObjectOf([("max_tokens", JsonInt(LITE_MAX_TOKENS)), (BUDGET_CLASS, JsonString(ROUTING_CALL)),
            ("temperature", JsonFloat(LITE_TEMPERATURE))]))
        parseLiteReply(jsonText(firstMessage(completion), "content"))
    } catch (e: Exception) {
        println("[LiteConversation] call failed (${e.message})")
        None
    }
}
