package carmax_server.ai

import std.collection.*
import std.convert.*
import std.env.*
import std.sync.*
import std.time.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.integrations.*
import carmax_server.util.*

const GEMINI_API = "https://generativelanguage.googleapis.com/v1beta/models"
const DEFAULT_GEMINI_MODEL = "gemini-3.6-flash"
const DEFAULT_CHAT_MODEL = "gpt-5.6-luna"
const DEFAULT_LANYI_BASE_URL = "https://lanyiapi.com/v1"
const DEFAULT_OPENAI_BASE_URL = "https://api.openai.com/v1"
const DEFAULT_GEMINI_CHAT_BASE_URL = "https://generativelanguage.googleapis.com/v1beta/openai"
const DEFAULT_BUDGET_MILLIS = 20_000
const MAX_LOG_ENTRIES = 160
const MAX_LOG_TEXT = 16_000
const MAX_LOG_SOURCES = 12
const MAX_LOG_QUERIES = 8
const MAX_QUERY_TEXT = 300
const MAX_TITLE_TEXT = 200
const MAX_URI_TEXT = 2048
const MAX_ERROR_TEXT = 500
const MAX_ERROR_DETAIL = 400
const MASK_VISIBLE = 6
const PLACEHOLDER_KEY = "PASTE_YOUR_"
let MIN_CALL_TIMEOUT = Duration.second
public const DEADLINE_EXCEEDED = "deadline_exceeded"

public enum Part {
    | Text(String) | Inline(String, String)
}

public class GenRequest {
    public var model = ""
    public var systemInstruction = ""
    public var parts = ArrayList<Part>()
    public var temperature: ?Float64 = None
    public var topP: ?Float64 = None
    public var maxOutputTokens: ?Int64 = None
    public var responseMimeType = ""
    public var responseSchema: ?JsonValue = None
    public var thinkingBudget: ?Int64 = None
    public var googleSearch = false
    public var deadline = MonoTime.now() + Duration.millisecond * DEFAULT_BUDGET_MILLIS
    public var meta = JsonObject()

    public init() {}

    public init(prompt: String) {
        parts.add(Text(prompt))
    }
}

public class GenResponse {
    public var text = ""
    public var finishReason = "STOP"
    public var blockReason = ""
    public var searchQueries = ArrayList<String>()
    public var sources = ArrayList<(String, String)>()
    public var promptTokens = 0
    public var outputTokens = 0
    public var thinkingTokens = 0
    public var cachedTokens = 0
    public var costUsd: ?Float64 = None
    var logEntry: ?JsonObject = None

    public prop grounded: Bool {
        get() { !searchQueries.isEmpty() || !sources.isEmpty() }
    }
}

public class AiError <: Exception {
    public let status: Int64
    public let code: String

    public init(status: Int64, message: String, code!: String = "") {
        super(message)
        this.status = status
        this.code = code
    }
}

public type Transport = (String, String, Array<(String, String)>, Duration) -> WebReply

public interface GenAI {
    func generate(request: GenRequest): GenResponse
}

public func httpsTransport(url: String, body: String, headers: Array<(String, String)>, timeout: Duration): WebReply {
    post(url, "application/json", body, headers: headers, timeout: timeout)
}

public struct QwenBackend {
    QwenBackend(public let baseUrl: String, public let keyVar: String, public let model: String,
        public let audioModel: String, public let visionModel: String) {}
}

let AUDIO_FORMATS = HashMap<String, String>([("audio/ogg", "ogg"), ("audio/mpeg", "mp3"), ("audio/mp3", "mp3"),
    ("audio/wav", "wav"), ("audio/x-wav", "wav"), ("audio/flac", "flac"), ("audio/webm", "webm"), ("audio/mp4", "mp4")])

public let QWEN_BACKENDS = HashMap<String, QwenBackend>([
    ("openrouter", QwenBackend("https://openrouter.ai/api/v1", "OPENROUTER_API_KEY", "qwen/qwen3.8-flash",
        "google/gemini-3.8-flash", "google/gemini-3.5-flash-lite")),
    ("dashscope", QwenBackend("https://dashscope-intl.aliyuncs.com/compatible-mode/v1", "DASHSCOPE_API_KEY",
        "qwen3.8-flash", "qwen3.8-omni-flash", ""))])

public func genaiProvider(): String {
    let provider = (getVariable("GENAI_PROVIDER") ?? "").trimAscii().toAsciiLower()
    if (provider == "") { "gemini" } else { provider }
}

public func genaiApiKey(): ?String {
    let provider = genaiProvider()
    if (provider == "gemini") {
        return getVariable("GEMINI_API_KEY")
    }
    QWEN_BACKENDS.get(provider).flatMap { backend: QwenBackend => getVariable(backend.keyVar) }
}

public func geminiModelName(): String {
    match (QWEN_BACKENDS.get(genaiProvider())) {
        case Some(backend) => nonEmpty(getVariable("QWEN_MODEL")) ?? backend.model
        case None => nonEmpty(getVariable("GEMINI_MODEL")) ?? DEFAULT_GEMINI_MODEL
    }
}

public func geminiBudget(): Duration {
    let millis = Int64.tryParse(getVariable("GEMINI_FALLBACK_BUDGET_MS") ?? "") ?? DEFAULT_BUDGET_MILLIS
    Duration.millisecond * (if (millis > 0) { millis } else { DEFAULT_BUDGET_MILLIS })
}

public func geminiConfigured(): Bool {
    match (genaiApiKey()) {
        case Some(key) => key.trimAscii() != "" && !key.startsWith(PLACEHOLDER_KEY)
        case None => false
    }
}

public func maskIdentifier(value: String): String {
    let runes = value.trimAscii().toRuneArray()
    if (runes.isEmpty()) {
        return "(none)"
    }
    if (runes.size <= MASK_VISIBLE) {
        return "*" * runes.size
    }
    "${"*" * (runes.size - MASK_VISIBLE)}${String(runes[runes.size - MASK_VISIBLE..])}"
}

public func chatProvider(requested!: String = (getVariable("CHAT_PROVIDER") ?? "").trimAscii().toAsciiLower()):
    (String, QwenBackend) {
    let model = nonEmpty(getVariable("AI_CHAT_MODEL")) ?? DEFAULT_CHAT_MODEL
    if (requested == "gemini") {
        let base = nonEmpty(getVariable("GEMINI_CHAT_BASE_URL")).map { url: String => url.trimAscii().trimEnd("/") } ?? DEFAULT_GEMINI_CHAT_BASE_URL
        let geminiModel = nonEmpty(getVariable("GEMINI_CHAT_MODEL")) ?? nonEmpty(getVariable("GEMINI_MODEL")) ?? DEFAULT_GEMINI_MODEL
        return ("gemini", QwenBackend(base, "GEMINI_API_KEY", geminiModel, "", ""))
    }
    if (let Some(qwen) <- QWEN_BACKENDS.get(requested)) {
        let qwenModel = nonEmpty(getVariable("QWEN_CHAT_MODEL")) ?? nonEmpty(getVariable("QWEN_MODEL")) ?? qwen.model
        return (requested, QwenBackend(qwen.baseUrl, qwen.keyVar, qwenModel, "", ""))
    }
    if (nonEmpty(getVariable("LANYI_API_KEY")).isSome() && requested != "openai") {
        let base = openAICompatibleBase(getVariable("LANYI_BASE_URL")) ?? DEFAULT_LANYI_BASE_URL
        return ("lanyi", QwenBackend(base, "LANYI_API_KEY", model, "", ""))
    }
    ("openai", QwenBackend(openAICompatibleBase(getVariable("OPENAI_CHAT_BASE_URL")) ?? DEFAULT_OPENAI_BASE_URL,
        "OPENAI_API_KEY", model, "", ""))
}

public func chatClient(transport!: Transport = httpsTransport): ?GenAI {
    let (provider, backend) = chatProvider()
    let key = nonEmpty(getVariable(backend.keyVar)) ?? return None
    QwenClient(provider, backend, key.trimAscii(), transport)
}

func openAICompatibleBase(value: ?String): ?String {
    let base = (nonEmpty(value) ?? return None).trimAscii().trimEnd("/")
    if (base.toAsciiLower().endsWith("/v1")) { base } else { "${base}/v1" }
}

public func genaiClient(transport!: Transport = httpsTransport): GenAI {
    let provider = genaiProvider()
    let key = genaiApiKey() ?? ""
    match (QWEN_BACKENDS.get(provider)) {
        case Some(backend) => QwenClient(provider, backend, key, transport)
        case None where provider == "gemini" => GeminiClient(key, transport)
        case None => throw AiError(0, "qwenGenAI: unknown provider \"${provider}\"")
    }
}

public class GeminiClient <: GenAI {
    public GeminiClient(let apiKey: String, let transport: Transport) {}

    public func generate(request: GenRequest): GenResponse {
        let model = if (request.model == "") { geminiModelName() } else { request.model }
        let reply = send(transport, "${GEMINI_API}/${model}:generateContent", geminiBody(request, model: model),
            [("x-goog-api-key", apiKey)], request.deadline)
        if (!reply.ok) {
            throw AiError(Int64(reply.status), "gemini ${reply.status}: ${errorDetail(reply.body)}")
        }
        let response = fromGemini(JsonValue.fromStr(reply.body).asObject())
        let tokens = estimateTokenCost(model, response.promptTokens, response.outputTokens + response.thinkingTokens,
            cachedTokens: response.cachedTokens)
        let searches = Float64(response.searchQueries.size) * GROUNDING_QUERY_USD
        response.costUsd = if (tokens.isNone() && searches == 0.0) { None } else { Some((tokens ?? 0.0) + searches) }
        recordAiCost(if (request.googleSearch) { "web_search" } else { "chat" }, response.costUsd, estimated: true)
        response
    }
}

public class QwenClient <: GenAI {
    public QwenClient(let provider: String, let backend: QwenBackend, let apiKey: String, let transport: Transport) {}

    public func generate(request: GenRequest): GenResponse {
        let body = chatBody(request, provider, backend)
        let reply = send(transport, "${backend.baseUrl}/chat/completions", body, [("Authorization", "Bearer ${apiKey}")],
            request.deadline)
        if (!reply.ok) {
            throw AiError(Int64(reply.status), "${provider} ${reply.status}: ${errorDetail(reply.body)}")
        }
        let json = if (jsonTruthy(body.get("stream"))) { streamedCompletion(reply.body) } else { JsonValue.fromStr(reply.body).asObject() }
        if (let Some(error: JsonObject) <- json.get("error")) {
            let status = Int64.tryParse(jsonScalar(error.get("code"))) ?? 502
            let message = jsonText(error, "message")
            throw AiError(if (status == 0) { 502 } else { status },
                "${provider}: ${if (message == "") { error.toString() } else { message }}")
        }
        let response = fromChatCompletion(json)
        recordAiCost(if (request.googleSearch) { "web_search" } else { "chat" }, response.costUsd, estimated: true)
        response
    }
}

public class CallLog {
    let lock = Mutex()
    let entries = ArrayList<JsonObject>()
    var truncated = false

    public func push(entry: JsonObject): Unit {
        synchronized(lock) {
            if (entries.size >= MAX_LOG_ENTRIES) {
                truncated = true
            } else {
                entries.add(entry)
            }
        }
    }

    public func record(meta: JsonObject): Unit {
        let entry = jsonCopy(meta)
        entry.put("at", JsonString(DateTime.now().toString()))
        push(entry)
    }

    public func toJson(): JsonObject {
        synchronized(lock) {
            let log = JsonObject()
            log.put("entries", JsonArray(entries |> map { entry: JsonObject => (entry as JsonValue).getOrThrow() } |> collectArrayList))
            log.put("truncated", JsonBool(truncated))
            log
        }
    }
}

public class LoggedGenAI <: GenAI {
    public LoggedGenAI(let inner: GenAI, public let log: CallLog) {}

    public func generate(request: GenRequest): GenResponse {
        let started = MonoTime.now()
        let entry = jsonCopy(request.meta)
        entry.put("at", JsonString(DateTime.now().toString()))
        entry.put("model", JsonString(clip(if (request.model == "") { geminiModelName() } else { request.model }, 80)))
        entry.put("webSearch", JsonBool(request.googleSearch))
        entry.put("temperature", request.temperature.map { t: Float64 => (JsonFloat(t) as JsonValue).getOrThrow() } ?? JsonNull())
        entry.put("prompt", JsonString(clip(promptText(request), MAX_LOG_TEXT)))
        try {
            let response = inner.generate(request)
            entry.put("durationMs", JsonInt((MonoTime.now() - started).toMilliseconds()))
            entry.put("response", JsonString(clip(response.text, MAX_LOG_TEXT)))
            entry.put("finishReason", JsonString(response.finishReason))
            entry.put("searchQueries", JsonArray(response.searchQueries.toArray()[..min(MAX_LOG_QUERIES, response.searchQueries.size)] |>
                map { query: String => (JsonString(clip(query, MAX_QUERY_TEXT)) as JsonValue).getOrThrow() } |> collectArrayList))
            entry.put("sources", JsonArray(response.sources.toArray()[..min(MAX_LOG_SOURCES, response.sources.size)] |>
                map { source: (String, String) =>
                    let item = JsonObject()
                    item.put("title", JsonString(clip(source[0], MAX_TITLE_TEXT)))
                    item.put("uri", JsonString(clip(source[1], MAX_URI_TEXT)))
                    (item as JsonValue).getOrThrow()
                } |> collectArrayList))
            entry.put("grounded", JsonBool(response.grounded))
            let tokens = JsonObject()
            tokens.put("prompt", JsonInt(response.promptTokens))
            tokens.put("output", JsonInt(response.outputTokens))
            tokens.put("thinking", JsonInt(response.thinkingTokens))
            entry.put("tokens", tokens)
            log.push(entry)
            response.logEntry = entry
            response
        } catch (e: Exception) {
            entry.put("durationMs", JsonInt((MonoTime.now() - started).toMilliseconds()))
            let deadlinePassed = MonoTime.now() >= request.deadline
            entry.put("error", JsonString(clip(if (deadlinePassed) { "deadline_exceeded" } else { e.message }, MAX_ERROR_TEXT)))
            log.push(entry)
            throw e
        }
    }
}

public func noteOutcome(response: GenResponse, outcome: JsonValue): Unit {
    response.logEntry?.put("outcome", outcome)
}

func send(transport: Transport, url: String, body: JsonObject, headers: Array<(String, String)>, deadline: MonoTime): WebReply {
    let left = deadline - MonoTime.now()
    if (left <= Duration.Zero) {
        throw AiError(0, "deadline_exceeded", code: DEADLINE_EXCEEDED)
    }
    transport(url, body.toString(), headers, max(left, MIN_CALL_TIMEOUT))
}

let THINKING_LEVELS = ["minimal", "low", "medium", "high"]

public func geminiThinkingLevel(value: ?String): ?String {
    let level = (value ?? "low").trimAscii().toAsciiLower()
    let chosen = if (level == "") { "low" } else { level }
    if (THINKING_LEVELS.contains(chosen)) { chosen } else { None }
}

func geminiBody(request: GenRequest, model!: String = ""): JsonObject {
    let content = JsonObject()
    content.put("role", JsonString("user"))
    content.put("parts", JsonArray(request.parts |> map { part: Part => (geminiPart(part) as JsonValue).getOrThrow() } |> collectArrayList))
    let body = JsonObject()
    body.put("contents", JsonArray([content]))
    if (request.systemInstruction.trimAscii() != "") {
        body.put("systemInstruction", jsonObjectOf([("parts", JsonArray([jsonObjectOf([("text", JsonString(request.systemInstruction))])]))]))
    }
    let config = JsonObject()
    request.temperature.map { t: Float64 => config.put("temperature", JsonFloat(t)) }
    request.topP.map { p: Float64 => config.put("topP", JsonFloat(p)) }
    request.maxOutputTokens.map { n: Int64 => config.put("maxOutputTokens", JsonInt(n)) }
    if (request.responseMimeType != "") {
        config.put("responseMimeType", JsonString(request.responseMimeType))
    }
    request.responseSchema.map { schema: JsonValue => config.put("responseSchema", schema) }
    match (request.thinkingBudget) {
        case Some(budget) => config.put("thinkingConfig", jsonObjectOf([("thinkingBudget", JsonInt(budget))]))
        case None =>
            if (model.startsWith("gemini-3")) {
                if (let Some(level) <- geminiThinkingLevel(getVariable("GEMINI_THINKING_LEVEL"))) {
                    config.put("thinkingConfig", jsonObjectOf([("thinkingLevel", JsonString(level))]))
                }
            }
    }
    body.put("generationConfig", config)
    if (request.googleSearch) {
        body.put("tools", JsonArray([jsonObjectOf([("googleSearch", JsonObject())])]))
    }
    body
}

func geminiPart(part: Part): JsonObject {
    match (part) {
        case Text(text) => jsonObjectOf([("text", JsonString(text))])
        case Inline(mimeType, data) => jsonObjectOf([("inlineData", jsonObjectOf([("mimeType", JsonString(mimeType)), ("data", JsonString(data))]))])
    }
}

func fromGemini(json: JsonObject): GenResponse {
    let response = GenResponse()
    let candidates = jsonObjects(json.get("candidates"))
    if (let Some(candidate) <- (candidates |> first)) {
        let content = (candidate.get("content") ?? JsonNull()) as JsonObject
        let texts = ArrayList<String>()
        for (part in jsonObjects(content?.get("parts") ?? None) where !jsonTruthy(part.get("thought"))) {
            if (let Some(text: JsonString) <- part.get("text")) {
                texts.add(text.getValue())
            }
        }
        response.text = String.join(texts.toArray(), delimiter: "")
        response.finishReason = jsonText(candidate, "finishReason") |> orStop
        if (let Some(grounding: JsonObject) <- candidate.get("groundingMetadata")) {
            for (query in grounding.get("webSearchQueries").flatMap { v: JsonValue => v as JsonArray }?.getItems() ?? ArrayList<JsonValue>()) {
                response.searchQueries.add(jsonScalar(Some(query)))
            }
            for (chunk in jsonObjects(grounding.get("groundingChunks"))) {
                if (let Some(web: JsonObject) <- chunk.get("web")) {
                    let uri = jsonText(web, "uri")
                    if (uri != "") {
                        response.sources.add((jsonText(web, "title") |> orElseText(jsonText(web, "domain")), uri))
                    }
                }
            }
        }
    }
    if (let Some(feedback: JsonObject) <- json.get("promptFeedback")) {
        response.blockReason = jsonText(feedback, "blockReason")
    }
    if (let Some(usage: JsonObject) <- json.get("usageMetadata")) {
        response.promptTokens = intOf(usage.get("promptTokenCount"))
        response.outputTokens = intOf(usage.get("candidatesTokenCount"))
        response.thinkingTokens = intOf(usage.get("thoughtsTokenCount"))
        response.cachedTokens = intOf(usage.get("cachedContentTokenCount"))
    }
    response
}

func chatBody(request: GenRequest, provider: String, backend: QwenBackend): JsonObject {
    let messages = ArrayList<JsonValue>()
    if (request.systemInstruction.trimAscii() != "") {
        messages.add(jsonObjectOf([("role", JsonString("system")), ("content", JsonString(request.systemInstruction.trimAscii()))]))
    }
    let hasImage = request.parts |> any { part: Part => match (part) { case Inline(mime, _) => mime.toAsciiLower().startsWith("image/"); case _ => false } }
    let hasAudio = request.parts |> any { part: Part => match (part) { case Inline(mime, _) => mime.toAsciiLower().startsWith("audio/"); case _ => false } }
    let content: JsonValue = if (request.parts |> all { part: Part => match (part) { case Text(_) => true; case _ => false } }) {
        JsonString(String.join(request.parts |> map { part: Part => match (part) { case Text(text) => text; case _ => "" } } |> collectArray, delimiter: "\n"))
    } else {
        JsonArray(request.parts |> map { part: Part => (chatPart(part, provider) as JsonValue).getOrThrow() } |> collectArrayList)
    }
    messages.add(jsonObjectOf([("role", JsonString("user")), ("content", content)]))
    let visionModel = match (nonEmpty(getVariable("QWEN_VISION_MODEL"))) {
        case Some(configured) => Some(configured)
        case None => nonEmpty(Some(backend.visionModel))
    }
    let model = match (visionModel) {
        case _ where hasAudio => nonEmpty(getVariable("QWEN_AUDIO_MODEL")) ?? backend.audioModel
        case Some(vision) where hasImage => vision
        case _ => if (request.model == "") { backend.model } else { request.model }
    }
    let body = JsonObject()
    body.put("model", JsonString(model))
    body.put("messages", JsonArray(messages))
    request.temperature.map { t: Float64 => body.put("temperature", JsonFloat(t)) }
    request.topP.map { p: Float64 => body.put("top_p", JsonFloat(p)) }
    request.maxOutputTokens.map { n: Int64 => body.put("max_tokens", JsonInt(n)) }
    match (request.responseSchema) {
        case Some(schema) => body.put("response_format", jsonObjectOf([("type", JsonString("json_schema")),
            ("json_schema", jsonObjectOf([("name", JsonString("response")), ("strict", JsonBool(false)), ("schema", toJsonSchema(schema))]))]))
        case None where request.responseMimeType == "application/json" =>
            body.put("response_format", jsonObjectOf([("type", JsonString("json_object"))]))
        case None => ()
    }
    let thinking = (request.thinkingBudget ?? 0) > 0
    if (provider == "openrouter") {
        body.put("reasoning", if (!thinking && model.startsWith("google/")) {
            jsonObjectOf([("effort", JsonString("minimal"))])
        } else {
            jsonObjectOf([("enabled", JsonBool(thinking))])
        })
    } else if (provider == "dashscope") {
        body.put("enable_thinking", JsonBool(thinking))
    }
    if (request.googleSearch && getVariable("QWEN_WEB_SEARCH") != Some("0")) {
        if (provider == "openrouter") {
            body.put("tools", JsonArray([openRouterWebSearchTool()]))
        } else if (provider == "dashscope") {
            body.put("enable_search", JsonBool(true))
        }
    }
    if (provider == "dashscope" && hasAudio) {
        body.put("stream", JsonBool(true))
        body.put("stream_options", jsonObjectOf([("include_usage", JsonBool(true))]))
    }
    body
}

func streamedCompletion(raw: String): JsonObject {
    let content = StringBuilder()
    var finish: JsonValue = JsonNull()
    var usage: JsonValue = JsonNull()
    for (line in raw.split("\n")) {
        let data = if (line.startsWith("data:")) { line[5..].trimAscii() } else { "" }
        if (data == "" || data == "[DONE]") {
            continue
        }
        let chunk = JsonValue.fromStr(data).asObject()
        if (let Some(choice) <- (jsonObjects(chunk.get("choices")) |> first)) {
            if (let Some(delta: JsonObject) <- choice.get("delta")) {
                content.append(jsonText(delta, "content"))
            }
            if (let Some(reason: JsonString) <- choice.get("finish_reason")) {
                finish = reason
            }
        }
        if (let Some(found: JsonObject) <- chunk.get("usage")) {
            usage = found
        }
    }
    let choice = jsonObjectOf([("message", jsonObjectOf([("content", JsonString(content.toString()))])), ("finish_reason", finish)])
    jsonObjectOf([("choices", JsonArray([choice])), ("usage", usage)])
}

func openRouterWebSearchTool(): JsonObject {
    let engine = (nonEmpty(getVariable("QWEN_WEB_SEARCH_ENGINE")) ?? "exa").trimAscii().toAsciiLower()
    let mode = (getVariable("QWEN_WEB_SEARCH_MODE") ?? "").trimAscii().toAsciiLower()
    let parameters = jsonObjectOf([("engine", JsonString(engine))])
    if (mode != "") {
        parameters.put("mode", JsonString(mode))
    }
    parameters.put("max_results", JsonInt(3))
    parameters.put("max_total_results", JsonInt(3))
    parameters.put("search_context_size", JsonString("low"))
    jsonObjectOf([("type", JsonString("openrouter:web_search")), ("parameters", parameters)])
}

func chatPart(part: Part, provider: String): JsonObject {
    match (part) {
        case Text(text) => jsonObjectOf([("type", JsonString("text")), ("text", JsonString(text))])
        case Inline(mimeType, data) where mimeType.toAsciiLower().startsWith("image/") =>
            jsonObjectOf([("type", JsonString("image_url")), ("image_url", jsonObjectOf([("url", JsonString("data:${mimeType.toAsciiLower()};base64,${data}"))]))])
        case Inline(mimeType, data) where mimeType.toAsciiLower().startsWith("audio/") =>
            let mime = mimeType.toAsciiLower()
            let format = AUDIO_FORMATS.get(mime) ?? mime["audio/".size..]
            let encoded = if (provider == "dashscope") { "data:;base64,${data}" } else { data }
            jsonObjectOf([("type", JsonString("input_audio")), ("input_audio", jsonObjectOf([("data", JsonString(encoded)),
                ("format", JsonString(format))]))])
        case Inline(mimeType, _) => throw AiError(0, "qwenGenAI: unsupported inline mimeType \"${mimeType}\"")
    }
}

public func toJsonSchema(schema: JsonValue): JsonValue {
    match (schema) {
        case list: JsonArray => JsonArray(list.getItems() |> map { item: JsonValue => toJsonSchema(item) } |> collectArrayList)
        case object: JsonObject =>
            let out = JsonObject()
            for ((key, value) in object.getFields() where key != "propertyOrdering" && key != "nullable") {
                match ((key, value)) {
                    case ("type", text: JsonString) => out.put("type", JsonString(text.getValue().toAsciiLower()))
                    case ("properties", properties: JsonObject) =>
                        let converted = JsonObject()
                        for ((name, child) in properties.getFields()) {
                            converted.put(name, toJsonSchema(child))
                        }
                        out.put("properties", converted)
                    case _ => out.put(key, toJsonSchema(value))
                }
            }
            if (jsonTruthy(object.get("nullable"))) {
                if (let Some(kind) <- out.get("type")) {
                    out.put("type", JsonArray([kind, JsonString("null")]))
                }
            }
            out
        case _ => schema
    }
}

public func fromChatCompletion(json: JsonObject): GenResponse {
    let response = GenResponse()
    let choice = (jsonObjects(json.get("choices")) |> first) ?? JsonObject()
    let message = match (choice.get("message")) {
        case Some(found: JsonObject) => found
        case _ => JsonObject()
    }
    response.text = match (message.get("content")) {
        case Some(text: JsonString) => text.getValue()
        case Some(list: JsonArray) => String.join(list.getItems() |> map { part: JsonValue =>
            match (part) {
                case text: JsonString => text.getValue()
                case object: JsonObject => jsonText(object, "text")
                case _ => ""
            }
        } |> collectArray, delimiter: "\n")
        case _ => ""
    }
    let reason = jsonText(choice, "finish_reason")
    response.finishReason = match (reason) {
        case "stop" | "tool_calls" | "" => "STOP"
        case "length" => "MAX_TOKENS"
        case "content_filter" => "SAFETY"
        case other => other.toAsciiUpper()
    }
    let seen = HashSet<String>()
    for (annotation in jsonObjects(message.get("annotations"))) {
        if (let Some(cite: JsonObject) <- annotation.get("url_citation")) {
            let url = jsonText(cite, "url")
            if (url != "" && seen.add(url)) {
                response.sources.add((jsonText(cite, "title") |> orElseText(hostOf(url)), url))
            }
        }
    }
    if (let Some(usage: JsonObject) <- json.get("usage")) {
        response.promptTokens = intOf(usage.get("prompt_tokens"))
        response.outputTokens = intOf(usage.get("completion_tokens"))
        response.thinkingTokens = match (usage.get("completion_tokens_details")) {
            case Some(details: JsonObject) => intOf(details.get("reasoning_tokens"))
            case _ => 0
        }
        response.costUsd = match (usage.get("cost")) {
            case Some(cost: JsonFloat) => cost.getValue()
            case Some(cost: JsonInt) => Float64(cost.getValue())
            case _ => None
        }
    }
    response
}

func promptText(request: GenRequest): String {
    String.join(request.parts |> map { part: Part => match (part) { case Text(text) => text; case Inline(mime, _) => "[${mime}]" } } |> collectArray, delimiter: "\n")
}

func errorDetail(body: String): String {
    let collapsed = StringBuilder()
    var space = false
    for (r in body.toRuneArray()) {
        if (r.isWhiteSpace()) {
            space = true
        } else {
            if (space && collapsed.size > 0) {
                collapsed.append(r' ')
            }
            space = false
            collapsed.append(r)
        }
    }
    clip(collapsed.toString(), MAX_ERROR_DETAIL)
}

func clip(text: String, limit: Int64): String {
    let runes = text.toRuneArray()
    if (runes.size <= limit) { text } else { "${String(runes[..limit])}…" }
}

func nonEmpty(value: ?String): ?String {
    match (value) {
        case Some(text) where text.trimAscii() != "" => text
        case _ => None
    }
}

func intOf(value: ?JsonValue): Int64 {
    match (value) {
        case Some(number: JsonInt) => number.getValue()
        case _ => 0
    }
}

func orStop(value: String): String {
    if (value == "") { "STOP" } else { value }
}

func orElseText(fallback: String): (String) -> String {
    { value: String => if (value == "") { fallback } else { value } }
}

func hostOf(url: String): String {
    let rest = if (url.contains("://")) { url[(url.indexOf("://") ?? 0) + 3..] } else { url }
    let end = min(rest.indexOf("/") ?? rest.size, rest.indexOf("?") ?? rest.size)
    rest[..end]
}
