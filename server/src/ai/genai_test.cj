package carmax_server.ai

import std.collection.*
import std.env.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.integrations.*
import carmax_server.util.*

class FakeTransport {
    var url = ""
    var body = JsonObject()
    var headers = Array<(String, String)>()
    var calls = 0

    FakeTransport(let status: UInt16, let reply: String) {}

    func send(): Transport {
        { url: String, body: String, headers: Array<(String, String)>, _: Duration =>
            this.url = url
            this.body = JsonValue.fromStr(body).asObject()
            this.headers = headers
            this.calls++
            WebReply(status, reply)
        }
    }
}

func text(value: ?JsonValue): String {
    value.map { found: JsonValue => found.toString() } ?? ""
}

func withImage(request: GenRequest, mime: String): GenRequest {
    request.parts.add(Inline(mime, "AAAA"))
    request
}

let GEMINI_REPLY = "{\"candidates\": [{\"content\": {\"parts\": [{\"text\": \"thinking...\", \"thought\": true}, {\"text\": \"{\\\"oem\\\": \"}, {\"text\": \"\\\"1\\\"}\"}]}, \"finishReason\": \"STOP\", \"groundingMetadata\": {\"webSearchQueries\": [\"kia rio oem\"], \"groundingChunks\": [{\"web\": {\"uri\": \"https://parts.kia.com/x\", \"title\": \"KIA\"}}]}}], \"usageMetadata\": {\"promptTokenCount\": 10, \"candidatesTokenCount\": 4, \"thoughtsTokenCount\": 2}}"

@Test
class GenAiTest {
    @TestCase
    func callsGeminiWithItsRestShapeAndReadsTheAnswer(): Unit {
        let fake = FakeTransport(200, GEMINI_REPLY)
        let request = GenRequest("найди OEM")
        request.model = "gemini-3.6-flash"
        request.systemInstruction = "Reply with JSON"
        request.temperature = 0.0
        request.googleSearch = true
        request.thinkingBudget = 0
        let response = GeminiClient("key-123", fake.send()).generate(request)
        @Expect(fake.url, "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.6-flash:generateContent")
        @Expect(fake.headers[0][0], "x-goog-api-key")
        @Expect(fake.url.contains("key-123"), false)
        @Expect(text(fake.body.get("tools")), "[{\"googleSearch\":{}}]")
        @Expect(text(fake.body.get("generationConfig")).contains("\"thinkingBudget\":0"), true)
        @Expect(text(fake.body.get("systemInstruction")).contains("Reply with JSON"), true)
        @Expect(response.text, "{\"oem\": \"1\"}")
        @Expect(response.grounded, true)
        @Expect(response.sources[0][1], "https://parts.kia.com/x")
        @Expect(response.thinkingTokens, 2)
        let refused = try {
            GeminiClient("key", FakeTransport(429, "{\"error\": {\"message\": \"quota\"}}").send()).generate(GenRequest("x"))
            0
        } catch (e: AiError) {
            e.status
        }
        @Expect(refused, 429)
    }

    @TestCase
    func routesQwenRequestsLikeCarMax(): Unit {
        let backend = QWEN_BACKENDS["openrouter"]
        let textBody = chatBody(GenRequest("hi"), "openrouter", backend)
        @Expect(jsonText(textBody, "model"), "qwen/qwen3.8-flash")
        @Expect(text(textBody.get("reasoning")), "{\"enabled\":false}")
        let photo = withImage(GenRequest("t"), "image/webp")
        photo.model = "qwen/qwen3.8-flash"
        photo.responseMimeType = "application/json"
        let photoBody = chatBody(photo, "openrouter", backend)
        @Expect(jsonText(photoBody, "model"), "google/gemini-3.5-flash-lite")
        @Expect(text(photoBody.get("reasoning")), "{\"effort\":\"minimal\"}")
        @Expect(text(photoBody.get("response_format")), "{\"type\":\"json_object\"}")
        let voice = withImage(GenRequest("t"), "audio/ogg")
        voice.temperature = 0.0
        let voiceBody = chatBody(voice, "openrouter", backend)
        @Expect(jsonText(voiceBody, "model"), "google/gemini-3.8-flash")
        @Expect(text(voiceBody.get("reasoning")), "{\"effort\":\"minimal\"}")
        @Expect(text(voiceBody.get("messages")).contains("\"format\":\"ogg\""), true)
        let dashscopeVoice = chatBody(withImage(GenRequest("t"), "audio/ogg"), "dashscope", QWEN_BACKENDS["dashscope"])
        @Expect(jsonTruthy(dashscopeVoice.get("stream")), true)
        @Expect(text(dashscopeVoice.get("messages")).contains("data:;base64,AAAA"), true)
        let searching = GenRequest("x")
        searching.googleSearch = true
        @Expect(text(chatBody(searching, "openrouter", backend).get("tools")).contains("\"engine\":\"exa\""), true)
        setVariable("QWEN_WEB_SEARCH_ENGINE", "parallel")
        setVariable("QWEN_WEB_SEARCH_MODE", "fast")
        @Expect(text(openRouterWebSearchTool().get("parameters")).contains("\"mode\":\"fast\""), true)
        removeVariable("QWEN_WEB_SEARCH_ENGINE")
        removeVariable("QWEN_WEB_SEARCH_MODE")
        @Expect(jsonTruthy(chatBody(searching, "dashscope", QWEN_BACKENDS["dashscope"]).get("enable_search")), true)
    }

    @TestCase
    func convertsSchemasAndChatAnswers(): Unit {
        let schema = JsonValue.fromStr("{\"type\": \"OBJECT\", \"propertyOrdering\": [\"a\"], \"properties\": {\"a\": {\"type\": \"STRING\", \"nullable\": true}}}")
        @Expect(toJsonSchema(schema).toString(), JsonValue.fromStr("{\"type\":\"object\",\"properties\":{\"a\":{\"type\":[\"string\",\"null\"]}}}").toString())
        let answer = fromChatCompletion(JsonValue.fromStr("{\"choices\": [{\"message\": {\"content\": \"ok\", \"annotations\": [{\"url_citation\": {\"url\": \"https://exist.ru/a\"}}, {\"url_citation\": {\"url\": \"https://exist.ru/a\"}}]}, \"finish_reason\": \"length\"}], \"usage\": {\"prompt_tokens\": 3, \"completion_tokens\": 2, \"cost\": 0.0012}}").asObject())
        @Expect(answer.finishReason, "MAX_TOKENS")
        @Expect(answer.sources.size, 1)
        @Expect(answer.sources[0][0], "exist.ru")
        @Expect(answer.costUsd, Some(0.0012))
        let streamed = streamedCompletion("data: {\"choices\": [{\"delta\": {\"content\": \"при\"}}]}\ndata: {\"choices\": [{\"delta\": {\"content\": \"вет\"}, \"finish_reason\": \"stop\"}], \"usage\": {\"prompt_tokens\": 1}}\ndata: [DONE]\n")
        @Expect(fromChatCompletion(streamed).text, "привет")
        let failing = FakeTransport(200, "{\"error\": {\"code\": 429, \"message\": \"rate limited\"}}")
        let error = try {
            QwenClient("openrouter", QWEN_BACKENDS["openrouter"], "k", failing.send()).generate(GenRequest("x"))
            ""
        } catch (e: AiError) {
            "${e.status} ${e.message}"
        }
        @Expect(error, "429 openrouter: rate limited")
        @Expect(failing.headers[0][1], "Bearer k")
    }

    @TestCase
    func logsCallsWithTheirOutcomeAndRefusesSpentDeadlines(): Unit {
        let log = CallLog()
        let client = LoggedGenAI(GeminiClient("k", FakeTransport(200, GEMINI_REPLY).send()), log)
        let request = GenRequest("найди аналоги FEBEST")
        request.googleSearch = true
        request.meta.put("stage", JsonString("analog_guard"))
        request.meta.put("brand", JsonString("FEBEST"))
        let response = client.generate(request)
        noteOutcome(response, JsonValue.fromStr("{\"grounded\": true}"))
        let entry = jsonObjects(log.toJson().get("entries"))[0]
        @Expect(jsonText(entry, "stage"), "analog_guard")
        @Expect(jsonText(entry, "brand"), "FEBEST")
        @Expect(jsonTruthy(entry.get("webSearch")), true)
        @Expect(jsonTruthy(entry.get("grounded")), true)
        @Expect(text(entry.get("searchQueries")), "[\"kia rio oem\"]")
        @Expect(text(entry.get("outcome")), "{\"grounded\":true}")
        @Expect(jsonText(entry, "prompt").contains("FEBEST"), true)
        let failing = LoggedGenAI(GeminiClient("k", FakeTransport(500, "boom").send()), log)
        try {
            failing.generate(GenRequest("x"))
        } catch (_: AiError) {}
        @Expect(jsonText(jsonObjects(log.toJson().get("entries"))[1], "error").startsWith("gemini 500"), true)
        for (_ in 0..200) {
            log.record(JsonObject())
        }
        @Expect(jsonObjects(log.toJson().get("entries")).size, 160)
        @Expect(jsonTruthy(log.toJson().get("truncated")), true)
        let unused = FakeTransport(200, GEMINI_REPLY)
        let late = GenRequest("x")
        late.deadline = MonoTime.now()
        @Expect(try { GeminiClient("k", unused.send()).generate(late).text } catch (e: AiError) { e.message }, "deadline_exceeded")
        @Expect(unused.calls, 0)
    }

    @TestCase
    func picksTheProviderFromTheEnvironment(): Unit {
        removeVariable("GENAI_PROVIDER")
        setVariable("GEMINI_API_KEY", "PASTE_YOUR_KEY")
        @Expect(genaiProvider(), "gemini")
        @Expect(geminiConfigured(), false)
        setVariable("GENAI_PROVIDER", " OpenRouter ")
        setVariable("OPENROUTER_API_KEY", "or-key")
        @Expect(geminiConfigured(), true)
        @Expect(geminiModelName(), "qwen/qwen3.8-flash")
        @Expect((genaiClient() as QwenClient).isSome(), true)
        removeVariable("GENAI_PROVIDER")
        removeVariable("OPENROUTER_API_KEY")
        removeVariable("GEMINI_API_KEY")
        @Expect(geminiBudget(), Duration.second * 20)
        @Expect(maskIdentifier("JTNB11HK103456789"), "***********456789")
        @Expect(maskIdentifier(""), "(none)")
    }
}

let CHAT_VARIABLES = ["CHAT_PROVIDER", "AI_CHAT_MODEL", "GEMINI_API_KEY", "GEMINI_MODEL", "GEMINI_CHAT_MODEL", "GEMINI_CHAT_BASE_URL",
    "LANYI_API_KEY", "LANYI_BASE_URL", "OPENAI_API_KEY", "OPENAI_CHAT_BASE_URL", "QWEN_CHAT_MODEL", "QWEN_MODEL"]

func chatWith(variables: Array<(String, String)>): (String, QwenBackend) {
    for (name in CHAT_VARIABLES) {
        removeVariable(name)
    }
    for ((name, value) in variables) {
        setVariable(name, value)
    }
    try {
        chatProvider()
    } finally {
        for (name in CHAT_VARIABLES) {
            removeVariable(name)
        }
    }
}

@Test
class ChatProviderTest {
    @TestCase
    func routesChatToGeminiOnItsOpenAiCompatibleSurface(): Unit {
        let (provider, backend) = chatWith([("CHAT_PROVIDER", "gemini"), ("GEMINI_API_KEY", "k"), ("GEMINI_MODEL", "gemini-3.6-flash")])
        @Expect((provider, backend.keyVar, backend.model) == ("gemini", "GEMINI_API_KEY", "gemini-3.6-flash"), true)
        @Expect(backend.baseUrl.endsWith("/v1beta/openai"), true)
        let proxied = chatWith([("CHAT_PROVIDER", "gemini"), ("GEMINI_API_KEY", "k"),
            ("GEMINI_CHAT_BASE_URL", "https://proxy.example.com/v1beta/openai/")])[1]
        @Expect(proxied.baseUrl, "https://proxy.example.com/v1beta/openai")
    }

    @TestCase
    func picksTheGeminiChatModelAndIgnoresTheOpenAiOne(): Unit {
        @Expect(chatWith([("CHAT_PROVIDER", "gemini"), ("GEMINI_API_KEY", "k"), ("AI_CHAT_MODEL", "gpt-5.6-luna")])[1].model,
            "gemini-3.6-flash")
        @Expect(chatWith([("CHAT_PROVIDER", "gemini"), ("GEMINI_API_KEY", "k"), ("GEMINI_MODEL", "gemini-3.6-flash"),
            ("GEMINI_CHAT_MODEL", "gemini-3.6-pro")])[1].model, "gemini-3.6-pro")
    }

    @TestCase
    func aGeminiKeyAloneNeverTakesOverChat(): Unit {
        @Expect(chatWith([("GEMINI_API_KEY", "k"), ("LANYI_API_KEY", "lan")])[0], "lanyi")
        let (provider, backend) = chatWith([("GEMINI_API_KEY", "k"), ("OPENAI_API_KEY", "oa")])
        @Expect((provider, backend.keyVar, backend.model, backend.baseUrl) ==
            ("openai", "OPENAI_API_KEY", "gpt-5.6-luna", "https://api.openai.com/v1"), true)
    }

    @TestCase
    func anExplicitOpenAiChoiceBeatsALanyiKey(): Unit {
        let (provider, backend) = chatWith([("CHAT_PROVIDER", "openai"), ("LANYI_API_KEY", "lan"), ("OPENAI_API_KEY", "oa")])
        @Expect((provider, backend.keyVar) == ("openai", "OPENAI_API_KEY"), true)
        @Expect(chatWith([("LANYI_API_KEY", "lan"), ("LANYI_BASE_URL", "https://lan.example.com/")])[1].baseUrl, "https://lan.example.com/v1")
    }
}
