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
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

@Test
class LiveTurnTest {
    @TestCase
    func tracksTheStageUntilTheTurnEnds(): Unit {
        let turns = LiveTurns()
        turns.begin("424271")
        @Expect(turns.read("424271").map { t: JsonObject => jsonText(t, "stage") }, Some(""))
        @Expect(turns.record("424271", "reading_your_mind"), false)
        @Expect(turns.record("424271", "vendor_lookup"), true)
        @Expect(turns.read("424271").map { t: JsonObject => jsonText(t, "stage") }, Some("vendor_lookup"))
        turns.end("424271")
        @Expect(turns.read("424271").isNone(), true)
    }

    @TestCase
    func reportsProgressAndServesTheHistory(): Unit {
        let db = Db(getVariable("TEST_DATABASE_URL") ?? MAXIBOT_TEST_DATABASE)
        db.exec("set client_min_messages = warning; drop schema public cascade; create schema public; " +
            String.fromUtf8(File.readFrom("db/schema.sql")))
        db.exec("begin; ${String.fromUtf8(File.readFrom("db/seed.sql"))} commit;")
        let transport = { _: String, body: String, _: Array<(String, String)>, _: Duration =>
            let content = if (body.contains("\"tools\"")) {
                "\"\", \"tool_calls\": [{\"id\": \"call_1\", \"type\": \"function\", \"function\": {\"name\": \"scrape_website\", " +
                    "\"arguments\": \"{\\\"partName1\\\": \\\"nothing\\\", \\\"vin\\\": \\\"nothing\\\"}\"}}]"
            } else {
                "\"Готово\""
            }
            WebReply(200, "{\"choices\": [{\"message\": {\"role\": \"assistant\", \"content\": ${content}}, " +
                "\"finish_reason\": \"stop\"}]}")
        }
        let target = ChatTarget("openai", "https://api.example/v1", "gpt-4.1", "sk-test")
        let maxibot = Maxibot(db, Auth(db, "", None), agent: { => ChatAgent(target, None, transport) },
            partOffers: { job: PartSearchJob =>
                let result = OfferCheckResult()
                result.compatibility.status = "verified"
                result.original = OriginalPart(job.partName, "TOYOTA", "", "OEM1")
                result.offers.add(pricedOffer("Фильтр TRW", "TRW", "T1", 3000))
                result
            })
        let chat = "1000000001"
        maxibot.answer(MaxibotTurn(chat, ["масляный фильтр"], [], userId: 1))
        let stages = ArrayList<String>()
        let turn = MaxibotTurn(chat, ["нет"], [], userId: 1)
        turn.progress = { stage: String => stages.add(stage) }
        let searched = maxibot.answer(turn)
        @Expect(searched.text.contains("1 вариант"), true)
        @Expect(stages.toArray(), ["understanding_request", "checking_vehicle", "offers_assembly", "preparing_response"])
        let router = Router()
        maxibot.register(router)
        maxibot.answer(MaxibotTurn("424270", ["привет"], []))
        let quiet = JsonValue.fromStr(router.handle("POST", CHAT_MESSAGES_PATH, "{\"chatId\": \"424270\"}").body).asObject()
        let messages = jsonObjects(quiet.get("chat"))
        @Expect(messages.size, 2)
        @Expect(jsonText(messages[0], "text"), "привет")
        @Expect(jsonText(messages[1].get("metadata").getOrThrow().asObject(), "role"), "assistant")
        @Expect(messages.toArray() |> all { m: JsonObject => !jsonText(m, "text").contains("SYSTEM_META") }, true)
        @Expect(quiet.get("liveTurn").isNone(), true)
        liveTurns.begin("424270")
        liveTurns.record("424270", "catalog_search")
        let busy = JsonValue.fromStr(router.handle("POST", CHAT_MESSAGES_PATH, "{\"chatId\": \"424270\"}").body).asObject()
        @Expect(jsonText(busy.get("liveTurn").getOrThrow().asObject(), "stage"), "catalog_search")
        liveTurns.end("424270")
        @Expect(router.handle("POST", CHAT_MESSAGES_PATH, "{\"chatId\": \"5000000000\"}").status, 401)
        db.close()
    }
}
