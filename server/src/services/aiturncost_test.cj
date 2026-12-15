package carmax_server.services

import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.util.*

@Test
class AiTurnCostTest {
    @TestCase
    func classifiesWhatATurnWasFor(): Unit {
        @Expect(classifyTurnIntent("checkout_cart", true), "order")
        @Expect(classifyTurnIntent("scrape_website", true), "list")
        @Expect(classifyTurnIntent("", false), "chat")
        @Expect(classifyTurnIntent("scrape_website", false), "search")
        @Expect(classifyTurnIntent("make_reservation", false), "other")
        @Expect(newAiTurnId().size, 32)
        @Expect(newAiTurnId() == newAiTurnId(), false)
    }

    @TestCase
    func storesOneRowPerTurnWithItsKinds(): Unit {
        let db = plannerDb()
        let before = aiCostSnapshot()
        @Expect(buildAiTurnCostRow(aiCostSnapshot().minus(before), AiTurnLabels("turn-1", "user-question")).isNone(), true)
        recordAiCost("turn_test_chat", Some(0.002))
        recordAiCost("turn_test_search", Some(0.014), estimated: true)
        let spent = aiCostSnapshot().minus(before)
        @Expect(spent.estimated, true)
        @Expect(persistAiTurnCost(db, spent, AiTurnLabels("turn-1", "user-question", channel: "telegram",
            chatKey: "x" * 200, intent: "search", tool: "scrape_website", durationMs: Some(1234))), true)
        let row = objectAt(db.json("select to_jsonb(r)::text from ai_turn_costs r where turn_id = 'turn-1'", []))
        @Expect("${jsonText(row, "channel")}|${jsonText(row, "intent")}|${jsonScalar(row.get("calls"))}|" +
            "${jsonTruthy(row.get("estimated"))}|${jsonScalar(row.get("duration_ms"))}|${jsonText(row, "chat_key").size}",
            "telegram|search|2|true|1234|128")
        @Expect(jsonText(row, "cost") == "" && jsonScalar(row.get("cost")).startsWith("0.016"), true)
        @Expect(objectAt(row.get("by_kind")).get("turn_test_search").isSome(), true)
        db.close()
    }
}
