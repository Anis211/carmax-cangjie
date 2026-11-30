package carmax_server.ai

import std.collection.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.integrations.*
import carmax_server.util.*

class ScriptedTransport {
    let urls = ArrayList<String>()
    let bodies = ArrayList<JsonObject>()
    var headers = Array<(String, String)>()

    ScriptedTransport(let replies: Array<(UInt16, String)>) {}

    func send(): Transport {
        { url: String, body: String, headers: Array<(String, String)>, _: Duration =>
            this.urls.add(url)
            this.bodies.add(JsonValue.fromStr(body).asObject())
            this.headers = headers
            let (status, reply) = replies[min(urls.size - 1, replies.size - 1)]
            WebReply(status, reply)
        }
    }
}

let OK_CHAT = "{\"choices\": [{\"message\": {\"role\": \"assistant\", \"content\": \"Готово\"}, \"finish_reason\": \"stop\"}]}"
let RESPONSES_REPLY = "{\"id\": \"resp_1\", \"model\": \"gpt-5.6-luna\", \"output\": [" +
    "{\"type\": \"reasoning\", \"id\": \"rs_1\", \"summary\": []}, " +
    "{\"type\": \"function_call\", \"id\": \"fc_1\", \"call_id\": \"call_9\", \"name\": \"search_parts\", \"arguments\": \"{\\\"q\\\":\\\"колодки\\\"}\"}]," +
    " \"usage\": {\"input_tokens\": 12, \"output_tokens\": 5}}"

func agent(fake: ScriptedTransport, fallback!: ?ChatTarget = None): ChatAgent {
    ChatAgent(ChatTarget("openai", "https://api.example/v1", "gpt-5.6-luna", "sk-test"), fallback, fake.send(),
        backoffBase: Duration.millisecond)
}

func message(json: String): JsonObject {
    JsonValue.fromStr(json).asObject()
}

func history(): ArrayList<JsonObject> {
    ArrayList<JsonObject>([
        message("{\"role\": \"system\", \"content\": \"Ты Maxibot\"}"),
        message("{\"role\": \"user\", \"content\": \"Нужны колодки\"}"),
        message("{\"role\": \"assistant\", \"content\": null, \"tool_calls\": [{\"id\": \"call_1\", \"type\": \"function\", " +
            "\"function\": {\"name\": \"search_parts\", \"arguments\": \"{}\"}}]}"),
        message("{\"role\": \"tool\", \"tool_call_id\": \"call_1\", \"content\": \"[]\"}")])
}

let SEARCH_TOOL = "[{\"type\": \"function\", \"function\": {\"name\": \"search_parts\", \"description\": \"Найти\", " +
    "\"parameters\": {\"type\": \"object\"}}}]"

@Test
class ChatAgentTest {
    @TestCase
    func sendsGpt5ThroughTheResponsesApiAndReadsToolCallsBack(): Unit {
        let fake = ScriptedTransport([(200, RESPONSES_REPLY)])
        let options = message("{\"model\": \"gpt-5.6-luna\", \"temperature\": 0, \"max_tokens\": 500, " +
            "\"tool_choice\": {\"type\": \"function\", \"function\": {\"name\": \"search_parts\"}}, \"call_budget_ms\": 30000, " +
            "\"response_format\": {\"type\": \"json_schema\", \"json_schema\": {\"name\": \"r\", \"schema\": {\"type\": \"object\"}}}}")
        options.put("tools", JsonValue.fromStr(SEARCH_TOOL))
        let completion = agent(fake).chat(history(), options)
        @Expect(fake.urls[0], "https://api.example/v1/responses")
        @Expect(fake.headers[0][1], "Bearer sk-test")
        let sent = fake.bodies[0]
        let input = jsonObjects(sent.get("input"))
        @Expect(input.size, 4)
        @Expect(jsonText(input[2], "type"), "function_call")
        @Expect(jsonText(input[2], "call_id"), "call_1")
        @Expect(jsonText(input[3], "type"), "function_call_output")
        @Expect(jsonText(jsonObjects(sent.get("tools"))[0], "name"), "search_parts")
        @Expect(sent.get("tool_choice").getOrThrow().toString(), "{\"type\":\"function\",\"name\":\"search_parts\"}")
        @Expect(sent.get("temperature").isNone(), true)
        @Expect(sent.get("call_budget_ms").isNone(), true)
        @Expect(sent.get("max_output_tokens").getOrThrow().toString(), "500")
        @Expect(sent.get("text").getOrThrow().toString().contains("\"name\":\"r\""), true)
        let reply = firstMessage(completion)
        let call = jsonObjects(reply.get("tool_calls"))[0]
        @Expect(jsonText(call, "id"), "call_9")
        @Expect(jsonText(jsonObjects(completion.get("choices"))[0], "finish_reason"), "tool_calls")
        @Expect(completion.get("usage").getOrThrow().toString().contains("\"prompt_tokens\":12"), true)

        let next = history()
        next.add(reply)
        let replayFake = ScriptedTransport([(200, RESPONSES_REPLY)])
        agent(replayFake).chat(next, message("{\"model\": \"gpt-5.6-luna\"}"))
        let replayed = jsonObjects(replayFake.bodies[0].get("input"))
        @Expect(jsonText(replayed[4], "type"), "reasoning")
        @Expect(jsonText(replayed[5], "call_id"), "call_9")
    }

    @TestCase
    func signsGeminiToolCallsAndGuardsSmallThinkingBudgets(): Unit {
        let fake = ScriptedTransport([(200, OK_CHAT)])
        let options = message("{\"model\": \"gemini-3.6-flash\", \"max_tokens\": 200, \"call_budget_ms\": 30000}")
        let messages = history()
        messages[2].put("_responses_output", JsonArray())
        let completion = agent(fake).chat(messages, options)
        @Expect(fake.urls[0], "https://api.example/v1/chat/completions")
        let sent = fake.bodies[0]
        @Expect(jsonText(sent, "reasoning_effort"), "minimal")
        @Expect(sent.get("call_budget_ms").isNone(), true)
        let assistant = jsonObjects(sent.get("messages"))[2]
        @Expect(assistant.get("_responses_output").isNone(), true)
        @Expect(assistant.toString().contains("skip_thought_signature_validator"), true)
        @Expect(jsonText(firstMessage(completion), "content"), "Готово")
    }

    @TestCase
    func leavesQwenAndBigBudgetsAlone(): Unit {
        @Expect(jsonText(withThinkingGuard(message("{\"model\": \"qwen3-max\"}")), "enable_thinking"), "")
        @Expect(withThinkingGuard(message("{\"model\": \"qwen3-max\"}")).get("enable_thinking").getOrThrow().toString(), "false")
        @Expect(withThinkingGuard(message("{\"model\": \"gemini-3.6-flash\", \"max_tokens\": 4000}")).get("reasoning_effort").isNone(), true)
        @Expect(withThinkingGuard(message("{\"model\": \"gpt-4.1\", \"max_tokens\": 10}")).get("reasoning_effort").isNone(), true)
        @Expect(usesResponsesApi(message("{\"model\": \"gpt-5\"}")), true)
        @Expect(usesResponsesApi(message("{\"model\": \"gpt-50\"}")), false)
        @Expect(usesResponsesApi(message("{\"model\": \"gpt-5.6-luna\", \"api_mode\": \"chat-completions\"}")), false)
    }

    @TestCase
    func retriesOnlyWhatAProviderCanRecoverFrom(): Unit {
        let flaky = ScriptedTransport([(503, "{\"error\": {\"message\": \"busy\"}}"), (200, OK_CHAT)])
        agent(flaky).chat(history(), message("{\"model\": \"gpt-4.1\"}"))
        @Expect(flaky.urls.size, 2)

        let refused = ScriptedTransport([(400, "{\"error\": {\"message\": \"bad tool\"}}")])
        @Expect(rejection { => agent(refused).chat(history(), message("{\"model\": \"gpt-4.1\"}")) }, 400)
        @Expect(refused.urls.size, 1)

        let broke = ScriptedTransport([(429, "{\"error\": {\"code\": \"insufficient_quota\", \"message\": \"no money\"}}")])
        @Expect(rejection { => agent(broke).chat(history(), message("{\"model\": \"gpt-4.1\"}")) }, 429)
        @Expect(broke.urls.size, 1)
    }

    @TestCase
    func failsOverToTheFallbackProviderAndItsModel(): Unit {
        let fake = ScriptedTransport([(503, "{}"), (503, "{}"), (503, "{}"), (503, "{}"), (503, "{}"), (503, "{}"),
            (503, "{}"), (200, OK_CHAT)])
        let fallback = ChatTarget("gemini", "https://gemini.example/openai", "gemini-3.6-flash", "g-key")
        agent(fake, fallback: fallback).chat(history(), message("{\"model\": \"gpt-4.1\"}"))
        @Expect(fake.urls.size, 8)
        @Expect(fake.urls[7], "https://gemini.example/openai/chat/completions")
        @Expect(jsonText(fake.bodies[7], "model"), "gemini-3.6-flash")

        let limited = ScriptedTransport([(429, "{}"), (200, OK_CHAT)])
        agent(limited, fallback: fallback).chat(history(), message("{\"model\": \"gpt-4.1\"}"))
        @Expect(limited.urls[1], "https://gemini.example/openai/chat/completions")
    }
}

func rejection(call: () -> JsonObject): Int64 {
    try {
        call()
        0
    } catch (e: AiError) {
        e.status
    }
}

@Test
class TurnBudgetTest {
    @TestCase
    func spendsTheTurnOnTheReplyLast(): Unit {
        let timeouts = ArrayList<Duration>()
        let transport = { _: String, _: String, _: Array<(String, String)>, timeout: Duration =>
            timeouts.add(timeout)
            WebReply(200, OK_CHAT)
        }
        let client = ChatAgent(ChatTarget("openai", "https://api.example/v1", "gpt-4.1", "sk-test"), None, transport,
            backoffBase: Duration.millisecond)
        client.turnDeadline = MonoTime.now() + Duration.second * 120
        let routed = client.chat(history(), jsonObjectOf([(BUDGET_CLASS, JsonString(ROUTING_CALL))]))
        @Expect(routed.get("choices").isSome(), true)
        @Expect(timeouts[0] <= Duration.second * 40 && timeouts[0] > Duration.second * 30, true)
        client.turnDeadline = MonoTime.now() + Duration.second * 10
        let enrichment = try {
            client.chat(history(), JsonObject())
            ""
        } catch (e: AiError) {
            e.code
        }
        @Expect(enrichment, TURN_BUDGET_EXHAUSTED)
        @Expect(timeouts.size, 1)
        client.chat(history(), jsonObjectOf([(BUDGET_CLASS, JsonString(REPLY_CALL))]))
        @Expect(timeouts.size, 2)
        @Expect(timeouts[1] <= Duration.second * 10, true)
        client.turnDeadline = MonoTime.now() - Duration.second
        let spent = try {
            client.chat(history(), jsonObjectOf([(BUDGET_CLASS, JsonString(REPLY_CALL))]))
            None<AiError>
        } catch (e: AiError) {
            e
        }
        @Expect(spent.map { e: AiError => e.code }, Some(TURN_BUDGET_EXHAUSTED))
        @Expect(spent.map { e: AiError => isBudgetFailure(e) }, Some(true))
        @Expect(timeouts.size, 2)
    }
}
