package carmax_server.ai

import std.collection.*
import std.math.*
import std.unittest.*
import std.unittest.testmacro.*
import std.time.*
import stdx.encoding.json.*
import carmax_server.integrations.*

func near(a: ?Float64, b: Float64): Bool {
    match (a) {
        case Some(value) => abs(value - b) < 1e-9
        case None => false
    }
}

@Test
class AiCostTest {
    @TestCase
    func pricesGeminiTokensAndSearches(): Unit {
        @Expect(near(estimateTokenCost("gemini-3.5-flash-lite", 1_000_000, 1_000_000), 2.8), true)
        let full = estimateTokenCost("gemini-3.6-flash", 1000, 0).getOrThrow()
        @Expect(near(estimateTokenCost("gemini-3.6-flash", 1000, 0, cachedTokens: 1000), full / 10.0), true)
        @Expect(estimateTokenCost("qwen/qwen3.8-flash", 1000, 0).isNone(), true)
        @Expect(near(usageCost("google/gemini-3.5-flash-lite", JsonValue.fromStr("{\"prompt_tokens\": 1000, \"completion_tokens\": 100}")),
            (1000.0 * 0.3 + 100.0 * 2.5) / 1e6), true)
        @Expect(near(usageCost("qwen/qwen3.8-flash", JsonValue.fromStr("{\"cost\": 0.0042}")), 0.0042), true)
        let reply = "{\"candidates\": [{\"content\": {\"parts\": [{\"text\": \"ok\"}]}, \"groundingMetadata\": {\"webSearchQueries\": " +
            "[\"a\", \"b\"]}}], \"usageMetadata\": {\"promptTokenCount\": 1000, \"candidatesTokenCount\": 100, \"thoughtsTokenCount\": 900}}"
        let client = GeminiClient("key", { _: String, _: String, _: Array<(String, String)>, _: Duration => WebReply(200, reply) })
        let request = GenRequest("x")
        request.model = "gemini-3.6-flash"
        request.googleSearch = true
        let before = aiCostSnapshot()
        let response = client.generate(request)
        @Expect(near(response.costUsd, (1000.0 * 0.75 + 1000.0 * 3.75) / 1e6 + 2.0 * GROUNDING_QUERY_USD), true)
        let spent = aiCostSnapshot().minus(before)
        @Expect(spent.calls, 1)
        @Expect(spent.format("t").startsWith("[COST][t] $0.032500 (incl. estimate) calls=1 web_search=1/$0.03250"), true)
    }

    @TestCase
    func setsALowThinkingLevelOnGemini3Calls(): Unit {
        @Expect(geminiThinkingLevel(None), Some("low"))
        @Expect(geminiThinkingLevel(Some("minimal")), Some("minimal"))
        @Expect(geminiThinkingLevel(Some("default")), None<String>)
        let request = GenRequest("x")
        let body = geminiBody(request, model: "gemini-3.6-flash")
        @Expect(body.get("generationConfig").getOrThrow().toString().contains("\"thinkingLevel\":\"low\""), true)
        @Expect(geminiBody(request, model: "gemini-2.5-flash").get("generationConfig").getOrThrow().toString().contains("thinking"),
            false)
        request.thinkingBudget = 0
        @Expect(geminiBody(request, model: "gemini-3.6-flash").get("generationConfig").getOrThrow().toString().contains("thinkingLevel"),
            false)
    }
}
