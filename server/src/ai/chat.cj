package carmax_server.ai

import std.collection.*
import std.convert.*
import std.env.*
import std.math.*
import std.random.*
import std.sync.*
import std.time.*
import stdx.encoding.json.*
import carmax_server.util.*

const CHAT_REQUESTS_PER_MINUTE = 60.0
const CHAT_RETRIES = 6
const BACKOFF_FACTOR = 2.0
const JITTER_LOW = 0.8
const JITTER_SPAN = 0.4
const DEFAULT_CALL_TIMEOUT_MILLIS = 90_000
const REASONING_GUARD_TOKENS = 1000
const GEMINI_SKIP_SIGNATURE = "skip_thought_signature_validator"
const RESPONSES_OUTPUT = "_responses_output"
const CALL_BUDGET = "call_budget_ms"
const API_MODE = "api_mode"
const TRANSPORT_ERROR = "transport"
let BACKOFF_BASE = Duration.millisecond * 500
let BACKOFF_MAX = Duration.second * 8
let PERMANENT_QUOTA_CODES = ["insufficient_quota", "credit_balance_exhausted", "billing_hard_limit_reached"]
let INTERNAL_OPTIONS = [CALL_BUDGET, API_MODE]

public struct ChatTarget {
    public ChatTarget(public let provider: String, public let baseUrl: String, public let model: String,
        public let apiKey: String) {}
}

class TokenBucket {
    let lock = Mutex()
    var tokens: Float64
    var refilled = MonoTime.now()

    TokenBucket(let perSecond: Float64, let capacity: Float64) {
        tokens = capacity
    }

    func take(): Unit {
        let wait = synchronized(lock) {
            let now = MonoTime.now()
            tokens = min(capacity, tokens + Float64((now - refilled).toMilliseconds()) / 1000.0 * perSecond)
            refilled = now
            tokens -= 1.0
            if (tokens >= 0.0) { Duration.Zero } else { Duration.millisecond * Int64(ceil(-tokens / perSecond * 1000.0)) }
        }
        if (wait > Duration.Zero) {
            sleep(wait)
        }
    }
}

let chatBucket = TokenBucket(CHAT_REQUESTS_PER_MINUTE / 60.0, CHAT_REQUESTS_PER_MINUTE)

public class ChatAgent {
    public ChatAgent(let primary: ChatTarget, let fallback: ?ChatTarget, let transport: Transport,
        let backoffBase!: Duration = BACKOFF_BASE) {}

    public func chat(messages: ArrayList<JsonObject>, options: JsonObject): JsonObject {
        let budget = budgetOf(options)
        let fallbackTarget = match (fallback) {
            case Some(target) => target
            case None => return withBackoff(deadlineOf(budget), isRetryable) { => complete(primary, messages, options, budget) }
        }
        try {
            withBackoff(deadlineOf(budget), { e: AiError => e.status != 429 && isRetryable(e) }) {
                => complete(primary, messages, options, budget)
            }
        } catch (e: AiError) {
            if (!isFailoverWorthy(e)) {
                throw e
            }
            println("[llm.failover] ${primary.provider} -> ${fallbackTarget.provider} ${fallbackTarget.model}: ${e.message}")
            let retargeted = jsonCopy(options)
            retargeted.put("model", JsonString(fallbackTarget.model))
            withBackoff(deadlineOf(budget), isRetryable) { => complete(fallbackTarget, messages, retargeted, budget) }
        }
    }

    func withBackoff(deadline: ?MonoTime, retryable: (AiError) -> Bool, call: () -> JsonObject): JsonObject {
        withRetries(CHAT_RETRIES, backoffBase, deadline, retryable, call)
    }

    func complete(target: ChatTarget, messages: ArrayList<JsonObject>, options: JsonObject, budget: ?Duration): JsonObject {
        let prepared = withThinkingGuard(jsonCopy(options))
        let model = nonEmpty(Some(jsonText(prepared, "model"))) ?? target.model
        prepared.put("model", JsonString(model))
        let callTimeout = Duration.millisecond * (Int64.tryParse(getVariable("USER_QUESTION_CHAT_TIMEOUT_MS") ?? "") ??
            DEFAULT_CALL_TIMEOUT_MILLIS)
        let deadline = MonoTime.now() + shorter(callTimeout, budget ?? callTimeout)
        let responses = usesResponsesApi(prepared)
        let (path, body) = if (responses) {
            ("responses", toResponsesParams(messages, prepared))
        } else {
            ("chat/completions", toChatBody(messages, prepared))
        }
        let reply = try {
            send(transport, "${target.baseUrl}/${path}", body, [("Authorization", "Bearer ${target.apiKey}")], deadline)
        } catch (e: AiError) {
            throw e
        } catch (e: Exception) {
            throw AiError(0, "${target.provider}: ${e.message}", code: TRANSPORT_ERROR)
        }
        if (!reply.ok) {
            throw AiError(Int64(reply.status), "${target.provider} ${reply.status}: ${errorDetail(reply.body)}",
                code: providerErrorCode(reply.body))
        }
        let json = JsonValue.fromStr(reply.body).asObject()
        if (responses) { fromResponses(json) } else { json }
    }
}

func withRetries<T>(retries: Int64, base: Duration, deadline: ?MonoTime, retryable: (AiError) -> Bool, call: () -> T): T {
    var attempt = 0
    while (true) {
        try {
            chatBucket.take()
            return call()
        } catch (e: AiError) {
            if (attempt >= retries || isPermanentQuotaError(e) || !retryable(e)) {
                throw e
            }
            let jitter = JITTER_LOW + Random().nextFloat64() * JITTER_SPAN
            let delay = shorter(base * (BACKOFF_FACTOR ** Float64(attempt) * jitter), BACKOFF_MAX)
            if (let Some(end) <- deadline) {
                if (MonoTime.now() + delay >= end) {
                    throw e
                }
            }
            sleep(delay)
            attempt++
        }
    }
    throw AiError(0, "unreachable")
}

public func isPermanentQuotaError(error: AiError): Bool {
    PERMANENT_QUOTA_CODES.contains(error.code)
}

public func chatAgent(transport!: Transport = httpsTransport): ?ChatAgent {
    let primary = chatTarget(chatProvider()) ?? return None
    ChatAgent(primary, chatFallback(primary), transport)
}

public func catalogMatchModel(): String {
    let (provider, backend) = chatProvider()
    if (provider == "gemini") {
        return nonEmpty(getVariable("CATALOG_MATCH_GEMINI_MODEL")) ?? backend.model
    }
    if (QWEN_BACKENDS.contains(provider)) {
        return nonEmpty(getVariable("CATALOG_MATCH_QWEN_MODEL")) ?? backend.model
    }
    nonEmpty(getVariable("CATALOG_MATCH_MODEL")) ?? nonEmpty(getVariable("AI_CHAT_MODEL")) ?? backend.model
}

func chatTarget(choice: (String, QwenBackend)): ?ChatTarget {
    let (provider, backend) = choice
    let key = nonEmpty(getVariable(backend.keyVar)) ?? return None
    ChatTarget(provider, backend.baseUrl, backend.model, key.trimAscii())
}

func chatFallback(primary: ChatTarget): ?ChatTarget {
    let requested = (nonEmpty(getVariable("CHAT_FALLBACK_PROVIDER")) ?? return None).trimAscii().toAsciiLower()
    let model = nonEmpty(getVariable("CHAT_FALLBACK_MODEL")).map { m: String => m.trimAscii() }
    if (requested == primary.provider && (model ?? primary.model) == primary.model) {
        return None
    }
    let target = chatTarget(chatProvider(requested: requested)) ?? return None
    if (target.provider != requested) {
        return None
    }
    ChatTarget(target.provider, target.baseUrl, model ?? target.model, target.apiKey)
}

func budgetOf(options: JsonObject): ?Duration {
    match (options.get(CALL_BUDGET)) {
        case Some(millis: JsonInt) where millis.getValue() > 0 => Duration.millisecond * millis.getValue()
        case _ => None
    }
}

func deadlineOf(budget: ?Duration): ?MonoTime {
    budget.map { left: Duration => MonoTime.now() + left }
}

public func isRetryable(error: AiError): Bool {
    error.status == 429 || error.status == 408 || (error.status >= 500 && error.status <= 599) ||
        error.code == TRANSPORT_ERROR
}

public func isFailoverWorthy(error: AiError): Bool {
    error.code == DEADLINE_EXCEEDED || isRetryable(error)
}

func providerErrorCode(body: String): String {
    try {
        match (JsonValue.fromStr(body).asObject().get("error")) {
            case Some(error: JsonObject) => nonEmpty(Some(jsonScalar(error.get("code")))) ?? jsonScalar(error.get("type"))
            case _ => ""
        }
    } catch (_: Exception) {
        ""
    }
}

public func usesResponsesApi(options: JsonObject): Bool {
    match (jsonText(options, API_MODE)) {
        case "responses" => true
        case "chat-completions" => false
        case _ =>
            let model = jsonText(options, "model").toAsciiLower()
            model == "gpt-5" || model.startsWith("gpt-5-") || model.startsWith("gpt-5.")
    }
}

func matchesFamily(model: String, prefix: String): Bool {
    let lower = model.toAsciiLower()
    if (!lower.startsWith(prefix)) {
        return false
    }
    let rest = lower[prefix.size..]
    rest.size > 0 && rest[0] >= b'3' && rest[0] <= b'9'
}

func isGeminiThinking(model: String): Bool {
    matchesFamily(model, "gemini-")
}

public func withThinkingGuard(options: JsonObject): JsonObject {
    let model = jsonText(options, "model")
    let qwen = model.toAsciiLower().startsWith("qwen3") || model.toAsciiLower().startsWith("qwen/qwen3")
    let openRouterGemini = matchesFamily(model, "google/gemini-")
    if (!qwen && !openRouterGemini && !isGeminiThinking(model)) {
        return options
    }
    if (["reasoning_effort", "reasoning", "enable_thinking"] |> any { key: String => options.get(key).isSome() }) {
        return options
    }
    if (openRouterGemini) {
        options.put("reasoning", jsonObjectOf([("effort", JsonString("minimal"))]))
    } else if (qwen && model.contains("/")) {
        options.put("reasoning", jsonObjectOf([("enabled", JsonBool(false))]))
    } else if (qwen) {
        options.put("enable_thinking", JsonBool(false))
    } else {
        let budget = ["max_tokens", "max_completion_tokens", "max_output_tokens"] |>
            map { key: String => options.get(key) } |> filter { v: ?JsonValue => v.isSome() } |> first
        if (let Some(Some(limit: JsonInt)) <- budget) {
            if (limit.getValue() < REASONING_GUARD_TOKENS) {
                options.put("reasoning_effort", JsonString("minimal"))
            }
        }
    }
    options
}

func toChatBody(messages: ArrayList<JsonObject>, options: JsonObject): JsonObject {
    let body = withoutInternal(options)
    let gemini = isGeminiThinking(jsonText(options, "model"))
    let sent = ArrayList<JsonValue>()
    for (message in messages) {
        let copy = jsonWithout(message, [RESPONSES_OUTPUT])
        if (gemini) {
            signFirstToolCall(copy)
        }
        sent.add(copy)
    }
    body.put("messages", JsonArray(sent))
    body
}

func signFirstToolCall(message: JsonObject): Unit {
    let calls = jsonObjects(message.get("tool_calls"))
    if (jsonText(message, "role") != "assistant" || calls.isEmpty()) {
        return
    }
    let signed = calls |> any { call: JsonObject => text(call, ["extra_content", "google", "thought_signature"]) != "" }
    if (!signed) {
        let first = jsonCopy(calls[0])
        first.put("extra_content", jsonObjectOf([("google", jsonObjectOf([("thought_signature",
            JsonString(GEMINI_SKIP_SIGNATURE))]))]))
        calls[0] = first
        message.put("tool_calls", JsonArray(calls |> map { call: JsonObject => (call as JsonValue).getOrThrow() } |>
            collectArrayList))
    }
}

func text(object: JsonObject, path: Array<String>): String {
    var current: JsonValue = object
    for (key in path) {
        current = match (current) {
            case found: JsonObject => found.get(key) ?? return ""
            case _ => return ""
        }
    }
    match (current) {
        case found: JsonString => found.getValue()
        case _ => ""
    }
}

func withoutInternal(options: JsonObject): JsonObject {
    jsonWithout(options, INTERNAL_OPTIONS)
}

func jsonWithout(source: JsonObject, keys: Array<String>): JsonObject {
    let copy = JsonObject()
    for ((key, value) in source.getFields()) {
        if (!keys.contains(key)) {
            copy.put(key, value)
        }
    }
    copy
}

func shorter(left: Duration, right: Duration): Duration {
    if (left < right) { left } else { right }
}

public func toResponsesParams(messages: ArrayList<JsonObject>, options: JsonObject): JsonObject {
    let params = JsonObject()
    let model = jsonText(options, "model")
    params.put("model", JsonString(model))
    params.put("input", JsonArray(toResponsesInput(messages)))
    if (let Some(tools: JsonArray) <- options.get("tools")) {
        params.put("tools", JsonArray(tools.getItems() |> map { tool: JsonValue => responsesTool(tool) } |> collectArrayList))
    }
    if (let Some(choice) <- options.get("tool_choice")) {
        params.put("tool_choice", match (choice) {
            case named: JsonObject where text(named, ["function", "name"]) != "" =>
                jsonObjectOf([("type", JsonString("function")), ("name", JsonString(text(named, ["function", "name"])))])
            case other => other
        })
    }
    if (!model.toAsciiLower().startsWith("gpt-5.6-luna")) {
        for (key in ["temperature", "top_p"]) {
            options.get(key).map { value: JsonValue => params.put(key, value) }
        }
    }
    let limit = ["max_output_tokens", "max_completion_tokens", "max_tokens"] |> map { key: String => options.get(key) } |>
        filter { v: ?JsonValue => v.isSome() } |> first
    if (let Some(Some(tokens)) <- limit) {
        params.put("max_output_tokens", tokens)
    }
    for (key in ["parallel_tool_calls", "metadata", "store"]) {
        options.get(key).map { value: JsonValue => params.put(key, value) }
    }
    match ((options.get("reasoning"), options.get("reasoning_effort"))) {
        case (Some(reasoning), _) => params.put("reasoning", reasoning)
        case (None, Some(effort)) => params.put("reasoning", jsonObjectOf([("effort", effort)]))
        case _ => ()
    }
    match ((options.get("response_format"), options.get("text"))) {
        case (Some(format: JsonObject), _) => params.put("text", jsonObjectOf([("format", responsesFormat(format))]))
        case (None, Some(textOptions)) => params.put("text", textOptions)
        case _ => ()
    }
    params
}

func responsesTool(tool: JsonValue): JsonValue {
    match (tool) {
        case object: JsonObject where jsonText(object, "type") == "function" =>
            match (object.get("function")) {
                case Some(function: JsonObject) => jsonObjectOf([("type", JsonString("function")),
                    ("name", function.get("name") ?? JsonNull()), ("description", function.get("description") ?? JsonNull()),
                    ("parameters", function.get("parameters") ?? JsonNull()),
                    ("strict", function.get("strict") ?? JsonBool(false))])
                case _ => tool
            }
        case _ => tool
    }
}

func responsesFormat(format: JsonObject): JsonValue {
    if (jsonText(format, "type") != "json_schema") {
        return format
    }
    let schema = match (format.get("json_schema")) {
        case Some(found: JsonObject) => found
        case _ => JsonObject()
    }
    let converted = jsonObjectOf([("type", JsonString("json_schema"))])
    for (key in ["name", "description", "schema", "strict"]) {
        schema.get(key).map { value: JsonValue => converted.put(key, value) }
    }
    converted
}

func responsesContent(content: JsonValue): JsonValue {
    match (content) {
        case parts: JsonArray => JsonArray(parts.getItems() |> map { part: JsonValue =>
            match (part) {
                case object: JsonObject where jsonText(object, "type") == "text" =>
                    jsonObjectOf([("type", JsonString("input_text")), ("text", JsonString(jsonText(object, "text")))])
                case object: JsonObject where jsonText(object, "type") == "image_url" =>
                    let url = match (object.get("image_url")) {
                        case Some(found: JsonObject) => found.get("url") ?? JsonNull()
                        case Some(other) => other
                        case None => JsonNull()
                    }
                    let detail = text(object, ["image_url", "detail"])
                    jsonObjectOf([("type", JsonString("input_image")), ("image_url", url),
                        ("detail", JsonString(if (detail == "") { "auto" } else { detail }))])
                case other => other
            }
        } |> collectArrayList)
        case other => other
    }
}

public func toResponsesInput(messages: ArrayList<JsonObject>): ArrayList<JsonValue> {
    let input = ArrayList<JsonValue>()
    for (message in messages) {
        let role = jsonText(message, "role")
        if (let Some(native: JsonArray) <- message.get(RESPONSES_OUTPUT)) {
            input.add(all: native.getItems())
        } else if (role == "tool") {
            let output = match (message.get("content")) {
                case Some(found: JsonString) => found.getValue()
                case Some(other) => other.toString()
                case None => ""
            }
            input.add(jsonObjectOf([("type", JsonString("function_call_output")),
                ("call_id", message.get("tool_call_id") ?? JsonNull()), ("output", JsonString(output))]))
        } else if (role == "assistant" && !jsonObjects(message.get("tool_calls")).isEmpty()) {
            if (jsonTruthy(message.get("content"))) {
                input.add(jsonObjectOf([("role", JsonString("assistant")),
                    ("content", responsesContent(message.get("content").getOrThrow()))]))
            }
            for (call in jsonObjects(message.get("tool_calls"))) {
                let arguments = text(call, ["function", "arguments"])
                input.add(jsonObjectOf([("type", JsonString("function_call")), ("call_id", call.get("id") ?? JsonNull()),
                    ("name", JsonString(text(call, ["function", "name"]))),
                    ("arguments", JsonString(if (arguments == "") { "{}" } else { arguments }))]))
            }
        } else if (role != "") {
            match (message.get("content")) {
                case Some(content) where !(content is JsonNull) =>
                    input.add(jsonObjectOf([("role", JsonString(role)), ("content", responsesContent(content))]))
                case _ => ()
            }
        }
    }
    input
}

public func fromResponses(response: JsonObject): JsonObject {
    let output = match (response.get("output")) {
        case Some(items: JsonArray) => items
        case _ => JsonArray()
    }
    let items = jsonObjects(output)
    let calls = ArrayList<JsonValue>()
    let texts = ArrayList<String>()
    for (item in items) {
        if (jsonText(item, "type") == "function_call") {
            let arguments = jsonText(item, "arguments")
            calls.add(jsonObjectOf([("id", JsonString(nonEmpty(Some(jsonText(item, "call_id"))) ?? jsonText(item, "id"))),
                ("type", JsonString("function")), ("function", jsonObjectOf([("name", item.get("name") ?? JsonNull()),
                ("arguments", JsonString(if (arguments == "") { "{}" } else { arguments }))]))]))
        } else if (jsonText(item, "type") == "message") {
            for (part in jsonObjects(item.get("content"))) {
                let said = nonEmpty(Some(jsonText(part, "text"))) ?? jsonText(part, "refusal")
                if (said != "") {
                    texts.add(said)
                }
            }
        }
    }
    let joined = String.join(texts.toArray(), delimiter: "\n")
    let content = nonEmpty(Some(joined)) ?? jsonText(response, "output_text")
    let message = jsonObjectOf([("role", JsonString("assistant")),
        ("content", if (content == "") { JsonNull() } else { JsonString(content) }), (RESPONSES_OUTPUT, output)])
    if (!calls.isEmpty()) {
        message.put("tool_calls", JsonArray(calls))
    }
    let completion = jsonObjectOf([("id", response.get("id") ?? JsonNull()), ("object", JsonString("chat.completion")),
        ("model", response.get("model") ?? JsonNull()),
        ("choices", JsonArray([jsonObjectOf([("index", JsonInt(0)), ("message", message),
            ("finish_reason", JsonString(if (calls.isEmpty()) { "stop" } else { "tool_calls" }))])]))])
    if (let Some(usage: JsonObject) <- response.get("usage")) {
        let converted = jsonCopy(usage)
        converted.put("prompt_tokens", usage.get("input_tokens") ?? JsonInt(0))
        converted.put("completion_tokens", usage.get("output_tokens") ?? JsonInt(0))
        completion.put("usage", converted)
    }
    completion
}

public func firstMessage(completion: JsonObject): JsonObject {
    (jsonObjects(completion.get("choices")) |> first).flatMap { choice: JsonObject =>
        match (choice.get("message")) {
            case Some(message: JsonObject) => Some(message)
            case _ => None<JsonObject>
        }
    } ?? jsonObjectOf([("role", JsonString("assistant")), ("content", JsonNull())])
}
