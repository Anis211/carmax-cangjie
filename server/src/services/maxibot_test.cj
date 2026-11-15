package carmax_server.services

import std.collection.*
import std.env.*
import std.fs.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.http.*
import carmax_server.integrations.*
import carmax_server.storage.*
import carmax_server.util.*

const MAXIBOT_TEST_DATABASE = "postgresql://carmax:carmax@localhost:5432/carmax_cj_test"

func ingress(json: String): Bool {
    validIngress(JsonValue.fromStr(json).asObject())
}

func storedMessage(role: String, text: String): JsonObject {
    jsonOf([("role", JsonString(role)), ("text", JsonString(text))])
}

@Test
class MaxibotTest {
    @TestCase
    func acceptsOnlyAWellFormedWebsiteTurn(): Unit {
        @Expect(ingress("{\"source\": \"chat\", \"chatId\": \"123456\", \"userMessages\": [\"привет\"], \"userImages\": []}"), true)
        @Expect(ingress("{\"source\": \"chat\", \"chatId\": 123456, \"userMessages\": [], \"userImages\": [\"x\"], " +
            "\"conversationChannel\": \"web\"}"), true)
        @Expect(ingress("{\"source\": \"telegram\", \"chatId\": \"123456\", \"userMessages\": [\"привет\"], \"userImages\": []}"),
            false)
        @Expect(ingress("{\"source\": \"chat\", \"chatId\": \"0123\", \"userMessages\": [\"a\"], \"userImages\": []}"), false)
        @Expect(ingress("{\"source\": \"chat\", \"chatId\": \"1\", \"userMessages\": [], \"userImages\": []}"), false)
        @Expect(ingress("{\"source\": \"chat\", \"chatId\": \"1\", \"userMessages\": [\"a\"], \"userImages\": [], \"admin\": true}"),
            false)
        @Expect(ingress("{\"source\": \"chat\", \"chatId\": \"1\", \"userMessages\": [\"a\"], \"userImages\": [], " +
            "\"conversationChannel\": \"sms\"}"), false)
        @Expect(ingress("{\"source\": \"chat\", \"chatId\": \"1\", \"userMessages\": [\"a\"], " +
            "\"userImages\": [\"1\", \"2\", \"3\", \"4\", \"5\"]}"), false)
    }

    @TestCase
    func keepsTheNewestHistoryWithinTheCharacterBudgetAndAFloor(): Unit {
        let stored = ArrayList<JsonObject>()
        for (i in 0..30) {
            stored.add(storedMessage(if (i % 2 == 0) { "user" } else { "assistant" }, "m${i}"))
        }
        let window = promptHistory(stored)
        @Expect(window.size, 24)
        @Expect(jsonText(window[23], "content"), "m29")
        @Expect(jsonText(window[0], "content"), "m6")
        let long = ArrayList<JsonObject>()
        for (i in 0..6) {
            long.add(storedMessage("user", "ж" * 5000))
        }
        @Expect(promptHistory(long).size, 4)
    }

    @TestCase
    func stripsSystemMetaTags(): Unit {
        @Expect(stripSystemMetaTags("Готово\n [SYSTEM_META: order_id=\"A1\"]\n\n\n\nЕщё"), "Готово\n\nЕщё")
    }

    @TestCase
    func describesTheShopClock(): Unit {
        let morning = describeBusinessNow(now: DateTime.of(year: 2026, month: 11, dayOfMonth: 15, hour: 5, minute: 30,
            timeZone: TimeZone.UTC))
        @Expect(morning.date, "2026-11-15")
        @Expect(morning.time, "10:30")
        @Expect(morning.offset, "UTC+05:00")
        @Expect(morning.weekday, "Sunday")
        @Expect(morning.tomorrow, "2026-11-16")
        @Expect(morning.earliestToday, Some("11:00"))
        let evening = describeBusinessNow(now: DateTime.of(year: 2026, month: 11, dayOfMonth: 15, hour: 14, minute: 30,
            timeZone: TimeZone.UTC))
        @Expect(evening.earliestToday, None<String>)
    }

    @TestCase
    func answersAndRemembersTheConversation(): Unit {
        let db = Db(getVariable("TEST_DATABASE_URL") ?? MAXIBOT_TEST_DATABASE)
        db.exec("set client_min_messages = warning; drop schema public cascade; create schema public; " +
            String.fromUtf8(File.readFrom("db/schema.sql")))
        let seen = ArrayList<JsonObject>()
        let transport = { _: String, body: String, _: Array<(String, String)>, _: Duration =>
            seen.add(JsonValue.fromStr(body).asObject())
            WebReply(200, "{\"choices\": [{\"message\": {\"role\": \"assistant\", \"content\": " +
                "\"Мы на ул. Петрова 23 [SYSTEM_META: x=1]\"}, \"finish_reason\": \"stop\"}]}")
        }
        let target = ChatTarget("openai", "https://api.example/v1", "gpt-4.1", "sk-test")
        let maxibot = Maxibot(db, Auth(db, "", None), agent: { => ChatAgent(target, None, transport) })
        @Expect(maxibot.answer(MaxibotTurn("424242", ["где вы находитесь?"], 0)), "Мы на ул. Петрова 23")
        maxibot.answer(MaxibotTurn("424242", ["спасибо"], 0))
        let second = jsonObjects(seen[1].get("messages"))
        @Expect(second.size, 4)
        @Expect(jsonText(second[1], "content"), "где вы находитесь?")
        @Expect(jsonText(second[2], "role"), "assistant")
        @Expect(jsonText(second[0], "content").contains("ул. Петрова 28"), true)
        @Expect(db.json("select count(*)::text from chat_messages", []).toString(), "4")
        db.close()
    }
}
