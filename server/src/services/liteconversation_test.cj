package carmax_server.services

import std.collection.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.integrations.*
import carmax_server.util.*

func liteAgent(content: String, bodies: ArrayList<String>, fails!: Bool = false): ChatAgent {
    let transport = { _: String, body: String, _: Array<(String, String)>, _: Duration =>
        bodies.add(body)
        if (fails) {
            WebReply(503, "{}")
        } else {
            WebReply(200, jsonObjectOf([("choices", JsonArray([jsonObjectOf([("message", jsonObjectOf([("role", JsonString("assistant")),
                ("content", JsonString(content))])), ("finish_reason", JsonString("stop"))])]))]).toString())
        }
    }
    ChatAgent(ChatTarget("openai", "https://api.example/v1", "gpt-4.1", "sk-test"), None, transport)
}

func storedLine(role: String, text: String): JsonObject {
    jsonObjectOf([("role", JsonString(role)), ("text", JsonString(text))])
}

@Test
class LiteConversationTest {
    @TestCase
    func statesTheAddressesAndHoursAndStaysSmall(): Unit {
        let prompt = buildLiteSystemPrompt(describeBusinessNow())
        @Expect(prompt.contains(PARTS_SHOP_ADDRESS), true)
        @Expect(prompt.contains(REPAIR_SHOP_ADDRESS), true)
        @Expect(prompt.contains("ежедневно ${describeBusinessNow().openTime}–"), true)
        @Expect(prompt.toRuneArray().size < 2500, true)
    }

    @TestCase
    func seesOnlyTheLastSixLinesWithoutTags(): Unit {
        let stored = ArrayList<JsonObject>()
        for (i in 0..9) {
            stored.add(storedLine(if (i % 2 == 1) { "assistant" } else { "user" }, "строка ${i} [SYSTEM_META: search_vin=\"X\"]"))
        }
        let window = liteHistory(stored)
        @Expect(window.size, 6)
        @Expect(jsonText(window[0], "content"), "строка 3")
        @Expect(window |> all { line: JsonObject => !jsonText(line, "content").contains("SYSTEM_META") }, true)
    }

    @TestCase
    func readsItsAnswer(): Unit {
        @Expect(parseLiteReply("{\"reply\":\"Здравствуйте!\",\"handoff\":false}").map { r: LiteReply => r.reply }, Some("Здравствуйте!"))
        let handoff = parseLiteReply("```json\n{\"reply\":\"ищу\",\"handoff\":true}\n```").getOrThrow()
        @Expect("${handoff.handoff}|${handoff.reply}", "true|")
        @Expect(parseLiteReply("Здравствуйте").isNone(), true)
        @Expect(parseLiteReply("{\"reply\":\"  \",\"handoff\":false}").isNone(), true)
    }

    @TestCase
    func makesOneCallWithoutTools(): Unit {
        let bodies = ArrayList<String>()
        let answered = runLiteConversation(liteAgent("{\"reply\":\"Мы на ул. Петрова 23\",\"handoff\":false}", bodies),
            ArrayList<JsonObject>([storedLine("user", "привет"), storedLine("assistant", "Здравствуйте!")]), "где вы?",
            describeBusinessNow()).getOrThrow()
        @Expect("${answered.handoff}|${answered.reply}", "false|Мы на ул. Петрова 23")
        @Expect(bodies.size, 1)
        let request = JsonValue.fromStr(bodies[0]).asObject()
        let messages = jsonObjects(request.get("messages"))
        @Expect(jsonText(messages[0], "role"), "system")
        @Expect(jsonText(messages[messages.size - 1], "content"), "где вы?")
        @Expect(request.get("tools").isNone(), true)
        @Expect(runLiteConversation(liteAgent("", ArrayList<String>(), fails: true), ArrayList<JsonObject>(), "привет",
            describeBusinessNow()).isNone(), true)
    }
}
