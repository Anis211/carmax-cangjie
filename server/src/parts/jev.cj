package carmax_server.parts

import std.collection.*
import std.convert.*
import std.env.*
import std.math.*
import std.sort.*
import std.sync.*
import std.time.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.util.*
import carmax_server.vendors.*

public const JEV_SCHEMA_VERSION = "1"
const DEFAULT_JEV_URL = "https://api.typesafe.ai/v1/systemone"
const DEFAULT_JEV_MODEL = "jev-latest"
const DEFAULT_JEV_TIMEOUT_MILLIS = 1200
const DEFAULT_JEV_TASK_TIMEOUT_MILLIS = 2500
const DEFAULT_NOUL_MARGIN = 0.25
const MAX_NOUL_MARGIN = 0.5
const MAX_JEV_REQUEST_BYTES = 12_000
const JEV_RETRY_FLOOR_MILLIS = 250
const DEFAULT_JEV_CACHE_SECONDS = 15 * 60
const MAX_STATE_TEXT = 2000
const MIN_TURN_SLACK_MILLIS = 5000
const JEV_FAILURE_RATE = 0.5
const JEV_MIN_SAMPLES = 6
let JEV_COOLDOWN = Duration.minute
let TRANSIENT_STATUSES: Array<UInt16> = [429, 503, 529]
let DISABLING_STATUSES: Array<UInt16> = [401, 403, 422]

public let NARROWABLE_CUSTOMER_TOOLS = ["scrape_website", "find_and_send_pictures", "check_customer_status", "review_cart"]
let CUSTOMER_CRITERIA = [
    ("scrape_website", "Find a part, its price, whether it is in stock, its OEM number, or its analogs"),
    ("find_and_send_pictures", "See photos of a part or of an offer already shown"),
    ("check_customer_status", "Check the status of an order or a booking they already have"),
    ("review_cart", "See what is currently in their cart")]
const CUSTOMER_UNCERTAIN = "Anything else, including ordering, buying, adding to or removing from a cart, checking out, " +
    "booking a repair, giving a phone number or a code, or ordinary conversation"
const CUSTOMER_INSTRUCTIONS = "Choose the single action this message asks for. Choose uncertain when no single action is " +
    "clear, when more than one is asked for, or when the message commits to a purchase, a cart change, or a booking. " +
    "Never infer consent to buy or to book from this text alone."

public struct JevGate {
    public JevGate(public let confidence: Float64, public let probability: Float64, public let margin: Float64) {}
}

public let CUSTOMER_READ_ONLY_GATE = JevGate(0.75, 0.7, 0.2)

public class JevResult {
    public JevResult(public let ok: Bool, public let reason: String, public let answers: JsonObject,
        public let model: String, public let millis: Int64) {}
}

public class JevDecision {
    public var toolName: ?String = None
    public var shadowToolName: ?String = None
    public var reason = "disabled"
    public var confidence = 0.0
    public var probability = 0.0
    public var margin = 0.0
}

class JevState {
    let lock = Mutex()
    var disabledReason: ?String = None
    let cache = HashMap<String, (MonoTime, JsonObject)>()
}

let jevState = JevState()
let jevBreakers = HashMap<String, CircuitBreaker>([
    ("routing", jevBreaker("routing")), ("task", jevBreaker("task"))])

func resetJevState(): Unit {
    synchronized(jevState.lock) {
        jevState.disabledReason = None
        jevState.cache.clear()
    }
    for (lane in ["routing", "task"]) {
        jevBreakers[lane] = jevBreaker(lane)
    }
}

func jevBreaker(lane: String): CircuitBreaker {
    CircuitBreaker("jev-${lane}", cooldown: JEV_COOLDOWN, failureThreshold: JEV_FAILURE_RATE, minSamples: JEV_MIN_SAMPLES)
}

public func jevMode(): String {
    let raw = (getVariable("JEV_MODE") ?? "off").trimAscii().toAsciiLower()
    if (raw == "shadow" || raw == "on") { raw } else { "off" }
}

func listed(variable: String, scope: String): ?Bool {
    let raw = (getVariable(variable) ?? "").trimAscii().toAsciiLower()
    if (raw == "") {
        return None
    }
    raw.split(",") |> map { entry: String => entry.trimAscii() } |> any { entry: String => entry == scope.trimAscii().toAsciiLower() }
}

public func jevTaskEnabled(scope: String): Bool {
    listed("JEV_TASKS", scope) ?? true
}

public func jevTaskShadowed(scope: String): Bool {
    listed("JEV_SHADOW_TASKS", scope) ?? false
}

func millisVariable(variable: String, fallback: Int64): Duration {
    match (Int64.tryParse((getVariable(variable) ?? "").trimAscii())) {
        case Some(millis) where millis > 0 => Duration.millisecond * millis
        case _ => Duration.millisecond * fallback
    }
}

public func jevMinNoulMargin(): Float64 {
    match (Float64.tryParse((getVariable("JEV_MIN_NOUL_MARGIN") ?? "").trimAscii())) {
        case Some(margin) where margin >= 0.0 && margin < MAX_NOUL_MARGIN => margin
        case _ => DEFAULT_NOUL_MARGIN
    }
}

func jevModel(): String {
    nonBlank(getVariable("JEV_MODEL")) ?? DEFAULT_JEV_MODEL
}

func nonBlank(value: ?String): ?String {
    value.map { text: String => text.trimAscii() }.flatMap { text: String => if (text == "") { None<String> } else { text } }
}

func miss(reason: String, started: MonoTime): JevResult {
    JevResult(false, reason, JsonObject(), "", (MonoTime.now() - started).toMilliseconds())
}

public func askJev(state: JsonObject, questions: JsonObject, timeout!: Duration = millisVariable("JEV_TIMEOUT_MS",
    DEFAULT_JEV_TIMEOUT_MILLIS), lane!: String = "routing", transport!: Transport = httpsTransport): JevResult {
    let started = MonoTime.now()
    if (jevMode() == "off" || synchronized(jevState.lock) { jevState.disabledReason }.isSome()) {
        return miss("disabled", started)
    }
    let apiKey = nonBlank(getVariable("TYPESAFE_API_KEY")) ?? return miss("disabled", started)
    if (questions.size() == 0) {
        return miss("invalid_request", started)
    }
    let body = jsonObjectOf([("model", JsonString(jevModel())), ("state", state), ("questions", questions)]).toString()
    if (body.size > MAX_JEV_REQUEST_BYTES) {
        return miss("state_too_large", started)
    }
    let url = nonBlank(getVariable("TYPESAFE_BASE_URL")) ?? DEFAULT_JEV_URL
    let attempt = { left: Duration =>
        let reply = try {
            transport(url, body, [("Authorization", "Bearer ${apiKey}")], left)
        } catch (e: Exception) {
            return miss(if (e.message.toAsciiLower().contains("timeout")) { "timeout" } else { "network" }, started)
        }
        if (DISABLING_STATUSES.contains(reply.status)) {
            synchronized(jevState.lock) { jevState.disabledReason = "http_${reply.status}" }
            println("[JEV] disabled for this process after HTTP ${reply.status} -- check TYPESAFE_API_KEY and question schemas")
            return miss("auth", started)
        }
        if (TRANSIENT_STATUSES.contains(reply.status)) {
            return miss("transient", started)
        }
        if (!reply.ok) {
            return miss("http", started)
        }
        parseJevReply(reply.body, started)
    }
    let breaker = jevBreakers.get(lane) ?? jevBreakers["routing"]
    try {
        breaker.exec<JevResult> {
            var result = attempt(timeout)
            let left = timeout - (MonoTime.now() - started)
            if (result.reason == "transient" && left > Duration.millisecond * JEV_RETRY_FLOOR_MILLIS) {
                result = attempt(left)
            }
            if (result.reason == "transient") {
                result = miss("network", started)
            }
            if (!result.ok) {
                throw JevMiss(result)
            }
            result
        }
    } catch (e: JevMiss) {
        e.result
    } catch (_: VendorError) {
        miss("breaker", started)
    }
}

class JevMiss <: Exception {
    JevMiss(let result: JevResult) {
        super(result.reason)
    }
}

func parseJevReply(body: String, started: MonoTime): JevResult {
    let payload = try {
        JsonValue.fromStr(body).asObject()
    } catch (_: Exception) {
        return miss("invalid_response", started)
    }
    let model = match (payload.get("model")) {
        case Some(found: JsonString) => found.getValue()
        case _ => return miss("invalid_response", started)
    }
    let answers = match (payload.get("answers")) {
        case Some(found: JsonObject) => found
        case _ => return miss("invalid_response", started)
    }
    for ((_, answer) in answers.getFields()) {
        if (!validAnswer(answer)) {
            return miss("invalid_response", started)
        }
    }
    JevResult(true, "answered", answers, model, (MonoTime.now() - started).toMilliseconds())
}

func number(answer: JsonObject, key: String): ?Float64 {
    match (answer.get(key)) {
        case Some(found: JsonInt) => Float64(found.getValue())
        case Some(found: JsonFloat) => found.getValue()
        case _ => None
    }
}

func unit(answer: JsonObject, key: String): Bool {
    number(answer, key).map { value: Float64 => value >= 0.0 && value <= 1.0 } ?? false
}

func validAnswer(value: JsonValue): Bool {
    let answer = match (value) {
        case found: JsonObject => found
        case _ => return false
    }
    match (jsonText(answer, "type")) {
        case "noul" => unit(answer, "noul")
        case "choice" => answer.get("choice").map { c: JsonValue => c is JsonString } == Some(true) &&
            unit(answer, "confidence") && match (answer.get("probabilities")) {
                case Some(found: JsonObject) => found.getFields().values() |> all { p: JsonValue => p is JsonInt || p is JsonFloat }
                case _ => false
            }
        case "score" => number(answer, "score").isSome() && unit(answer, "confidence")
        case _ => false
    }
}

public func noulValue(answer: ?JsonObject): ?Float64 {
    let found = answer ?? return None
    if (jsonText(found, "type") != "noul") { None } else { number(found, "noul") }
}

public func confidentNoul(answer: ?JsonObject, minMargin!: Float64 = jevMinNoulMargin()): ?Float64 {
    noulValue(answer).flatMap { p: Float64 => if (abs(p - 0.5) >= minMargin) { p } else { None<Float64> } }
}

func canonical(value: JsonValue): String {
    match (value) {
        case object: JsonObject =>
            let keys = object.getFields().keys() |> collectArray
            keys.sort()
            "{" + String.join(keys |> map { key: String => "${JsonString(key)}:${canonical(object.get(key).getOrThrow())}" } |>
                collectArray, delimiter: ",") + "}"
        case list: JsonArray => "[" + String.join(list.getItems() |> map { item: JsonValue => canonical(item) } |>
            collectArray, delimiter: ",") + "]"
        case other => other.toString()
    }
}

public func jevCacheKey(state: JsonObject, questions: JsonObject): String {
    "jev:${JEV_SCHEMA_VERSION}:${jevModel()}:${canonical(jsonObjectOf([("questions", questions), ("state", state)]))}"
}

func readJevCache(key: String): ?JsonObject {
    synchronized(jevState.lock) {
        match (jevState.cache.get(key)) {
            case Some((expires, answers)) where expires > MonoTime.now() => answers
            case _ => None
        }
    }
}

func writeJevCache(key: String, answers: JsonObject): Unit {
    let ttl = Duration.second * (Int64.tryParse(getVariable("JEV_CACHE_TTL_SECONDS") ?? "").flatMap { s: Int64 =>
        if (s > 0) { s } else { None<Int64> } } ?? DEFAULT_JEV_CACHE_SECONDS)
    synchronized(jevState.lock) {
        let now = MonoTime.now()
        jevState.cache.removeIf { _: String, entry: (MonoTime, JsonObject) => entry[0] <= now }
        jevState.cache[key] = (now + ttl, answers)
    }
}

func cachedOrAsk(state: JsonObject, questions: JsonObject, cacheable: Bool, ask: () -> JevResult): (JevResult, Bool) {
    let key = jevCacheKey(state, questions)
    if (cacheable) {
        if (let Some(answers) <- readJevCache(key)) {
            return (JevResult(true, "answered", answers, "cache", 0), true)
        }
    }
    let result = ask()
    if (cacheable && result.ok) {
        writeJevCache(key, result.answers)
    }
    (result, false)
}

public func summarizeAnswers(answers: JsonObject): String {
    var yes = 0
    var no = 0
    var unsure = 0
    let choices = ArrayList<String>()
    for ((_, value) in answers.getFields()) {
        let answer = (value as JsonObject) ?? JsonObject()
        if (jsonText(answer, "type") == "choice") {
            choices.add("${jsonText(answer, "choice")}@${fixed(number(answer, "confidence") ?? 0.0)}")
            continue
        }
        match (confidentNoul(answer)) {
            case None => unsure++
            case Some(p) where p >= 0.5 => yes++
            case Some(_) => no++
        }
    }
    let parts = ArrayList<String>()
    if (yes + no + unsure > 0) {
        parts.add("yes=${yes},no=${no},unsure=${unsure}")
    }
    if (!choices.isEmpty()) {
        parts.add(String.join(choices.toArray()[..min(choices.size, 6)], delimiter: ","))
    }
    if (parts.isEmpty()) { "none" } else { String.join(parts.toArray(), delimiter: ";") }
}

func fixed(value: Float64): String {
    let hundredths = Int64(value * 100.0 + 0.5)
    "${hundredths / 100}.${if (hundredths % 100 < 10) { "0" } else { "" }}${hundredths % 100}"
}

public func runJevQuestions(scope: String, state: JsonObject, questions: JsonObject, cacheable!: Bool = false,
    onShadow!: ?((?JsonObject) -> Unit) = None, transport!: Transport = httpsTransport): ?JsonObject {
    let mode = jevMode()
    if (mode == "off" || !jevTaskEnabled(scope) || questions.size() == 0) {
        return None
    }
    let shadow = mode == "shadow" || jevTaskShadowed(scope)
    let work = { =>
        let (result, cached) = cachedOrAsk(state, questions, cacheable) {
            => askJev(state, questions, timeout: millisVariable("JEV_TASK_TIMEOUT_MS", DEFAULT_JEV_TASK_TIMEOUT_MILLIS),
                lane: "task", transport: transport)
        }
        println("[JEV][${scope}] schema=${JEV_SCHEMA_VERSION} question=${questions.size()}q cached=${if (cached) { 1 } else { 0 }} " +
            "ms=${result.millis} " + if (result.ok) {
                "model=${result.model} answers=${summarizeAnswers(result.answers)} outcome=${if (shadow) { "shadow" } else { "answered" }}"
            } else {
                "outcome=fallback cause=${result.reason}"
            })
        if (result.ok) { Some(result.answers) } else { None<JsonObject> }
    }
    if (shadow) {
        spawn {
            let answers = work()
            onShadow.map { observe: (?JsonObject) -> Unit => observe(answers) }
        }
        return None
    }
    work()
}

public func gateChoice(answer: ?JsonObject, allowed: Array<String>, gate: JevGate): JevDecision {
    let decision = JevDecision()
    let found = answer ?? JsonObject()
    decision.confidence = number(found, "confidence") ?? 0.0
    if (jsonText(found, "type") != "choice") {
        decision.reason = "not_a_choice"
        return decision
    }
    let choice = jsonText(found, "choice")
    if (choice == "uncertain") {
        decision.reason = "uncertain"
        return decision
    }
    if (!allowed.contains(choice)) {
        decision.reason = "not_allowlisted"
        return decision
    }
    let probabilities = match (found.get("probabilities")) {
        case Some(map: JsonObject) => map
        case _ => JsonObject()
    }
    let sorted = probabilities.getFields().keys() |> map { key: String => number(probabilities, key) ?? 0.0 } |> collectArray
    sorted.sortDescending()
    decision.probability = number(probabilities, choice) ?? 0.0
    decision.margin = if (sorted.size >= 2) { sorted[0] - sorted[1] } else if (sorted.size == 1) { sorted[0] } else { 0.0 }
    decision.reason = if (decision.confidence < gate.confidence) {
        "low_confidence"
    } else if (decision.probability < gate.probability) {
        "low_probability"
    } else if (decision.margin < gate.margin) {
        "low_margin"
    } else {
        decision.toolName = choice
        "gated"
    }
    decision
}

public func customerDecisionQuestion(text: String, hasImages: Bool, hasSavedOffers: Bool, hasActiveQueue: Bool):
    (JsonObject, JsonObject) {
    let criteria = jsonObjectOf([("uncertain", JsonString(CUSTOMER_UNCERTAIN))])
    for ((name, description) in CUSTOMER_CRITERIA) {
        criteria.put(name, JsonString(description))
    }
    let runes = text.toRuneArray()
    let state = jsonObjectOf([("text", JsonString(String(runes[..min(runes.size, MAX_STATE_TEXT)]))),
        ("channel", JsonString("customer")), ("hasImages", JsonBool(hasImages)), ("hasSavedOffers", JsonBool(hasSavedOffers)),
        ("hasActiveQueue", JsonBool(hasActiveQueue))])
    let questions = jsonObjectOf([("customer_intent", jsonObjectOf([("type", JsonString("choice")),
        ("instructions", JsonString(CUSTOMER_INSTRUCTIONS)), ("criteria", criteria)]))])
    (state, questions)
}

public func decideCustomerTool(text: String, hasImages!: Bool = false, hasSavedOffers!: Bool = false,
    hasActiveQueue!: Bool = false, slack!: ?Duration = None, transport!: Transport = httpsTransport): JevDecision {
    let decision = JevDecision()
    if (let Some(left) <- slack) {
        if (left < Duration.millisecond * MIN_TURN_SLACK_MILLIS) {
            decision.reason = "turn_slack_low"
            return decision
        }
    }
    let mode = jevMode()
    if (mode == "off") {
        decision.reason = "mode_off"
        return decision
    }
    let (state, questions) = customerDecisionQuestion(text, hasImages, hasSavedOffers, hasActiveQueue)
    let (result, cached) = cachedOrAsk(state, questions, !hasImages && !hasSavedOffers && !hasActiveQueue) {
        => askJev(state, questions, transport: transport)
    }
    if (!result.ok) {
        println("[JEV][customer] schema=${JEV_SCHEMA_VERSION} question=customer_intent cached=0 ms=${result.millis} " +
            "outcome=fallback cause=${result.reason}")
        decision.reason = result.reason
        return decision
    }
    let answer = match (result.answers.get("customer_intent")) {
        case Some(found: JsonObject) => Some(found)
        case _ => None<JsonObject>
    }
    let gated = gateChoice(answer, NARROWABLE_CUSTOMER_TOOLS, CUSTOMER_READ_ONLY_GATE)
    println("[JEV][customer] schema=${JEV_SCHEMA_VERSION} question=customer_intent cached=${if (cached) { 1 } else { 0 }} " +
        "ms=${result.millis} model=${result.model} decision=${gated.toolName ?? "none"} conf=${fixed(gated.confidence)} " +
        "p=${fixed(gated.probability)} margin=${fixed(gated.margin)} outcome=${gated.reason}")
    if (mode == "shadow") {
        gated.shadowToolName = gated.toolName
        gated.toolName = None
        gated.reason = "shadow"
    }
    gated
}

public let ADMIN_READ_ONLY_GATE = JevGate(0.8, 0.7, 0.2)
public let ADMIN_DIRECT_GATE = JevGate(0.9, 0.85, 0.3)
const MIN_ADMIN_CRITERIA = 3
let ADMIN_CRITERIA = [("show_bookings_and_part_orders", "See today's bookings, the schedule, or the list of part orders"),
    ("show_booking_detail", "See the details of one specific booking the admin identifies"),
    ("manage_repair_works", "Open the current visit's repair-work list to browse it, naming no particular work and no change")]
let ADMIN_UNCERTAIN = "Anything else, including any request to add, change, delete, price, pay for, start, or end anything"
let ADMIN_INSTRUCTIONS = "Choose the read-only view the admin is asking for. Choose uncertain if the message asks to change " +
    "anything at all, or if no single view is clearly being requested."
let DATE_HINT_WORDS = ["сегодня", "завтра", "вчера", "понедельник", "вторник", "сред", "четверг", "пятниц", "суббот",
    "воскресен", "январ", "феврал", "март", "апрел", "июн", "июл", "август", "сентябр", "октябр", "ноябр", "декабр", "today",
    "tomorrow", "yesterday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]

public func adminToolsFor(hasActiveSession: Bool): Array<String> {
    ADMIN_CRITERIA |> filter { c: (String, String) => c[0] != "manage_repair_works" || hasActiveSession } |>
        map { c: (String, String) => c[0] } |> collectArray
}

public func decideAdminTool(text: String, hasActiveSession: Bool, transport!: Transport = httpsTransport): JevDecision {
    let decision = JevDecision()
    let mode = jevMode()
    if (mode == "off") {
        decision.reason = "mode_off"
        return decision
    }
    let allowed = adminToolsFor(hasActiveSession)
    if (allowed.size + 1 < MIN_ADMIN_CRITERIA) {
        decision.reason = "no_question"
        return decision
    }
    let criteria = jsonObjectOf([("uncertain", JsonString(ADMIN_UNCERTAIN))])
    for ((name, description) in ADMIN_CRITERIA where allowed.contains(name)) {
        criteria.put(name, JsonString(description))
    }
    let runes = text.toRuneArray()
    let state = jsonObjectOf([("text", JsonString(String(runes[..min(runes.size, MAX_STATE_TEXT)]))),
        ("channel", JsonString("admin")), ("hasActiveSession", JsonBool(hasActiveSession))])
    let questions = jsonObjectOf([("admin_tool", jsonObjectOf([("type", JsonString("choice")),
        ("instructions", JsonString(ADMIN_INSTRUCTIONS)), ("criteria", criteria)]))])
    let result = askJev(state, questions, transport: transport)
    if (!result.ok) {
        println("[JEV][admin] schema=${JEV_SCHEMA_VERSION} question=admin_tool cached=0 ms=${result.millis} " +
            "outcome=fallback cause=${result.reason}")
        decision.reason = result.reason
        return decision
    }
    let answer = match (result.answers.get("admin_tool")) {
        case Some(found: JsonObject) => Some(found)
        case _ => None<JsonObject>
    }
    let gated = gateChoice(answer, allowed, ADMIN_READ_ONLY_GATE)
    println("[JEV][admin] schema=${JEV_SCHEMA_VERSION} question=admin_tool cached=0 ms=${result.millis} model=${result.model} " +
        "decision=${gated.toolName ?? "none"} conf=${fixed(gated.confidence)} p=${fixed(gated.probability)} " +
        "margin=${fixed(gated.margin)} outcome=${gated.reason}")
    if (mode == "shadow") {
        gated.shadowToolName = gated.toolName
        gated.toolName = None
        gated.reason = "shadow"
    }
    gated
}

public func hasDateHint(text: String): Bool {
    let lower = text.toLower()
    let runes = lower.toRuneArray()
    var digitsBeforeSeparator = false
    for (i in 0..runes.size) {
        let c = runes[i]
        if (c.isAsciiNumber()) {
            digitsBeforeSeparator = true
        } else if ((c == r'-' || c == r'.' || c == r'/') && digitsBeforeSeparator && i + 1 < runes.size &&
            runes[i + 1].isAsciiNumber()) {
            return true
        } else {
            digitsBeforeSeparator = false
        }
    }
    DATE_HINT_WORDS |> any { word: String => lower.contains(word) }
}

public func adminDirectDispatch(decision: JevDecision, text: String, hasActiveSession: Bool): ?(String, JsonObject) {
    let toolName = decision.toolName ?? return None
    if (decision.confidence < ADMIN_DIRECT_GATE.confidence || decision.probability < ADMIN_DIRECT_GATE.probability ||
        decision.margin < ADMIN_DIRECT_GATE.margin) {
        return None
    }
    match (toolName) {
        case "manage_repair_works" where hasActiveSession => (toolName, JsonObject())
        case "show_bookings_and_part_orders" where !hasDateHint(text) =>
            (toolName, jsonObjectOf([("date", JsonNull())]))
        case _ => None
    }
}

const MAX_JEV_BATCH = 30
const JEV_PART_TEXT = 120
const JEV_NAME_TEXT = 90
const JEV_PARENT_TEXT = 60
const GROUP_RANK_MIN_PROBABILITY = 0.7
const GROUP_RANK_LIMIT = 8
const MAX_UNIT_ROWS = 20
const JEV_CONSTRAINT_TEXT = 10
const UNIT_PICK_MIN_YES = 0.75
const UNIT_PICK_RULE = "Is this catalog row the part described by `request` itself? Answer no for a " +
    "different part of the same system, or for a component, fastener, seal, " +
    "spring or accessory of that part. A row with no side fits either side. " +
    "Customers use loose names: a silent block (сайлентблок) is a bushing (втулка), " +
    "and a strut (стойка амортизатора) is the shock absorber (амортизатор) itself."
const JEV_CODE_TEXT = 40
const JEV_YEAR_TEXT = 8
const OBVIOUS_PART_CONFIDENCE = 0.9
const PART_SET_CONFIDENCE = 0.9
const NO_COMPANIONS_MAX_YES = 0.1
const IDENTITY_MIN_KEEP = 0.5

func clipText(value: String, limit: Int64): String {
    let runes = value.trimAscii().toRuneArray()
    String(runes[..min(runes.size, limit)]).trimAscii()
}

func jevCar(context: ?CarContext): ?JsonObject {
    let car = context ?? return None
    if (car.make.trimAscii() == "" || car.model.trimAscii() == "") {
        return None
    }
    let described = jsonObjectOf([("make", JsonString(clipText(car.make, JEV_CODE_TEXT))),
        ("model", JsonString(clipText(car.model, JEV_CODE_TEXT)))])
    car.year.map { year: Int64 => described.put("year", JsonString(clipText(year.toString(), JEV_YEAR_TEXT))) }
    if (car.engine.trimAscii() != "") {
        described.put("engine", JsonString(clipText(car.engine, JEV_CODE_TEXT)))
    }
    described
}

func noulQuestion(instructions: String): JsonObject {
    jsonObjectOf([("type", JsonString("noul")), ("instructions", JsonString(instructions))])
}

func answerOf(answers: JsonObject, id: String): ?JsonObject {
    answers.get(id).flatMap { value: JsonValue => value as JsonObject }
}

func confidentChoice(answer: ?JsonObject, minConfidence: Float64): ?String {
    let found = answer ?? return None
    if (jsonText(found, "type") != "choice" || (number(found, "confidence") ?? 0.0) < minConfidence) {
        return None
    }
    jsonText(found, "choice")
}

public class JevShadow {
    let lock = Mutex()
    var jev: ??String = None
    var reference: ?String = None

    public JevShadow(let scope: String) {}

    public func observe(value: ?String): Unit {
        synchronized(lock) {
            jev = Some(value)
            report()
        }
    }

    public func settle(value: String): Unit {
        synchronized(lock) {
            reference = value
            report()
        }
    }

    func report(): Unit {
        if (let Some(said) <- jev) {
            if (let Some(truth) <- reference) {
                let verdict = match (said) {
                    case None => "abstain"
                    case Some(value) where value == truth => "agree"
                    case _ => "DISAGREE"
                }
                println("[JEV][${scope}][shadow] jev=${said ?? "-"} ref=${truth} ${verdict}")
            }
        }
    }
}

public func jevScoreAnalogs(context: ?CarContext, partName: String, originalOemCode: String, offers: Array<VendorOffer>,
    transport!: Transport = httpsTransport): ?HashMap<Int64, (Int64, String)> {
    let car = jevCar(context) ?? return None
    if (offers.isEmpty() || offers.size > MAX_JEV_BATCH) {
        return None
    }
    let oem = clipText(originalOemCode, JEV_CODE_TEXT)
    let questions = JsonObject()
    for (i in 0..offers.size) {
        questions.put("a${i}", noulQuestion("Is \"${clipText(offers[i].brand, JEV_CODE_TEXT)} " +
            "${clipText(offers[i].article, JEV_CODE_TEXT)}\" (${clipText(offers[i].name, JEV_NAME_TEXT)}) a correct " +
            "replacement for OEM ${oem} on this exact vehicle? Answer no if it belongs to a different generation, " +
            "platform or body of the same model."))
    }
    let state = jsonObjectOf([("car", car), ("part", JsonString(clipText(partName, JEV_PART_TEXT))), ("oem", JsonString(oem))])
    let answers = runJevQuestions("analog-compat", state, questions, cacheable: true, transport: transport) ?? return None
    let scores = HashMap<Int64, (Int64, String)>()
    for (i in 0..offers.size) {
        if (let Some(p) <- confidentNoul(answerOf(answers, "a${i}"))) {
            scores[i] = (if (p >= 0.5) { 100 } else { 0 }, "jev p=${fixed(p)}")
        }
    }
    if (scores.isEmpty()) { None } else { scores }
}

public func jevAnalogIdentity(referenceName: String, names: Array<String>, scope!: String = "analog-identity",
    transport!: Transport = httpsTransport): ?Array<Int64> {
    let reference = clipText(referenceName, JEV_PART_TEXT)
    if (reference == "" || names.isEmpty() || names.size > MAX_JEV_BATCH) {
        return None
    }
    let questions = JsonObject()
    for (i in 0..names.size) {
        questions.put("i${i}", noulQuestion("Is \"${clipText(names[i], JEV_NAME_TEXT)}\" the same kind of part as " +
            "`reference`? Ignore brand, car model, side and size. Answer no if it is a component, bushing, mount, boot, " +
            "spring or accessory OF that part rather than the part itself. A strut (\"стойка амортизатора\") and a " +
            "shock absorber (\"амортизатор\") are the same part."))
    }
    let answers = runJevQuestions(scope, jsonObjectOf([("reference", JsonString(reference))]), questions, cacheable: true,
        transport: transport) ?? return None
    (0..names.size) |> filter { i: Int64 =>
        confidentNoul(answerOf(answers, "i${i}")).map { p: Float64 => p >= IDENTITY_MIN_KEEP } ?? true
    } |> collectArray
}

public func jevRankGroups(partQuery: String, candidates: Array<(CatalogGroup, String)>, transport!: Transport = httpsTransport):
    ?Array<String> {
    let query = clipText(partQuery, JEV_PART_TEXT)
    let list = candidates |> filter { c: (CatalogGroup, String) => c[0].isLink } |> collectArray
    let batch = list[..min(list.size, MAX_JEV_BATCH)]
    if (query == "" || batch.isEmpty()) {
        return None
    }
    let questions = JsonObject()
    for (i in 0..batch.size) {
        let (group, parentName) = batch[i]
        let under = if (parentName == "") { "" } else { " (under \"${clipText(parentName, JEV_PARENT_TEXT)}\")" }
        questions.put("g${i}", noulQuestion("Would \"${query}\" be listed in the catalog section \"${clipText(group.name, JEV_NAME_TEXT)}\"${under}?"))
    }
    let state = jsonObjectOf([("query", JsonString(query)),
        ("groups", JsonArray(batch |> map { c: (CatalogGroup, String) => (JsonString(clipText(c[0].name, JEV_NAME_TEXT)) as JsonValue).getOrThrow() } |> collectArrayList))])
    let answers = runJevQuestions("group-rank", state, questions, cacheable: true, transport: transport) ?? return None
    let ranked = ArrayList<(String, Float64)>()
    for (i in 0..batch.size) {
        if (let Some(p) <- noulValue(answerOf(answers, "g${i}"))) {
            if (p >= GROUP_RANK_MIN_PROBABILITY) {
                ranked.add((batch[i][0].id, p))
            }
        }
    }
    sort(ranked, by: { a: (String, Float64), b: (String, Float64) => b[1].compare(a[1]) }, stable: true)
    if (ranked.isEmpty()) {
        return None
    }
    ranked.toArray()[..min(ranked.size, GROUP_RANK_LIMIT)] |> map { r: (String, Float64) => r[0] } |> collectArray
}

public func jevPickUnitParts(intent: SearchIntent, parts: Array<JsonObject>, transport!: Transport = httpsTransport): ?Array<JsonObject> {
    let request = clipText(intent.originalQuery, JEV_PART_TEXT)
    let rows = parts |> filter { part: JsonObject =>
        partDisplayName(part).trimAscii() != "" && jsonScalar(part.get("partNumber")).trimAscii() != ""
    } |> collectArray
    if (request == "" || rows.isEmpty() || rows.size > MAX_UNIT_ROWS) {
        return None
    }
    let state = jsonObjectOf([("request", JsonString(request))])
    for ((key, value) in [("axle", intent.constraints.vehicleAxle), ("side", intent.constraints.vehicleSide),
        ("position", intent.constraints.componentPosition)] where value != "") {
        state.put(key, JsonString(clipText(value, JEV_CONSTRAINT_TEXT)))
    }
    let questions = JsonObject()
    for (i in 0..rows.size) {
        questions.put("r${i}", noulQuestion("Catalog row \"${clipText(partDisplayName(rows[i]), JEV_NAME_TEXT)}\"${rowPlacement(rows[i])}. ${UNIT_PICK_RULE}"))
    }
    let answers = runJevQuestions("unit-part", state, questions, cacheable: true, transport: transport) ?? return None
    let picks = ArrayList<(JsonObject, Float64)>()
    for (i in 0..rows.size) {
        if (let Some(p) <- confidentNoul(answerOf(answers, "r${i}"))) {
            if (p >= UNIT_PICK_MIN_YES) {
                picks.add((rows[i], p))
            }
        }
    }
    if (picks.isEmpty()) {
        return None
    }
    sort(picks, by: { a: (JsonObject, Float64), b: (JsonObject, Float64) => b[1].compare(a[1]) }, stable: true)
    picks.toArray()[..min(picks.size, MAX_PART_CANDIDATES)] |> map { pick: (JsonObject, Float64) => pick[0] } |> collectArray
}

func rowPlacement(part: JsonObject): String {
    let signals = detectDirectionalSignals(partDisplayName(part), part.get("features") ?? JsonNull())
    let bits = ArrayList<String>()
    for ((present, label) in [(signals.front, "front axle"), (signals.rear, "rear axle"), (signals.left, "left side"),
        (signals.right, "right side")] where present) {
        bits.add(label)
    }
    if (bits.isEmpty()) { "" } else { " (${String.join(bits.toArray(), delimiter: ", ")})" }
}

public func jevObviousPartName(partName: String, transport!: Transport = httpsTransport): Bool {
    let name = clipText(partName, JEV_PART_TEXT)
    if (name == "") {
        return false
    }
    let questions = jsonObjectOf([("is_part", noulQuestion("Is \"${name}\" a standard, commonly stocked automotive part? " +
        "Answer no for anything vague, nonsensical, or not a car part."))])
    let answers = runJevQuestions("part-name", jsonObjectOf([("name", JsonString(name))]), questions, cacheable: true,
        transport: transport) ?? return false
    (noulValue(answerOf(answers, "is_part")) ?? 0.0) >= OBVIOUS_PART_CONFIDENCE
}

func partSetKind(answers: ?JsonObject): ?Int64 {
    match (confidentChoice(answers.flatMap { a: JsonObject => answerOf(a, "kind") }, PART_SET_CONFIDENCE)) {
        case Some("single") => 1
        case Some("axle_pair") => 2
        case _ => None
    }
}

func partSetLabel(count: ?Int64): ?String {
    count.map { n: Int64 => if (n == 1) { "single" } else { "set-of-${n}" } }
}

public func jevPartSetCount(partName: String, context: ?CarContext, shadow: JevShadow,
    transport!: Transport = httpsTransport): ?Int64 {
    let name = clipText(partName, JEV_PART_TEXT)
    if (name == "") {
        return None
    }
    let state = jsonObjectOf([("part", JsonString(name))])
    jevCar(context).map { car: JsonObject => state.put("car", car) }
    let criteria = jsonObjectOf([("single", JsonString("One unit: one per car, or replaced one at a time")),
        ("axle_pair", JsonString("Two: replaced as a left/right pair on one axle")),
        ("per_cylinder", JsonString("One per engine cylinder, replaced together")),
        ("uncertain", JsonString("Not sure, or it depends on the car"))])
    let questions = jsonObjectOf([("kind", jsonObjectOf([("type", JsonString("choice")), ("instructions",
        JsonString("When this part is replaced on a passenger car, how many purchase units of it are normally bought at " +
            "once? A part already sold as an axle kit (brake pads) is one unit.")), ("criteria", criteria)]))])
    partSetKind(runJevQuestions("part-set", state, questions, cacheable: true,
        onShadow: { answers: ?JsonObject => shadow.observe(partSetLabel(partSetKind(answers))) }, transport: transport))
}

func noCompanions(answers: ?JsonObject): Bool {
    answers.flatMap { a: JsonObject => confidentNoul(answerOf(a, "needs")) }.map { p: Float64 => p <= NO_COMPANIONS_MAX_YES } ??
        false
}

public func jevNoCompanionsNeeded(partName: String, shadow: JevShadow, transport!: Transport = httpsTransport): Bool {
    let name = clipText(partName, JEV_PART_TEXT)
    if (name == "") {
        return false
    }
    let questions = jsonObjectOf([("needs", noulQuestion("When this part is installed on a car, must any separately " +
        "sold one-time-use parts (a retaining ring, a hub nut, stretch bolts, a top mount) be replaced together with it " +
        "because the old ones cannot be reused? Answer yes if that is common for this part on any car."))])
    noCompanions(runJevQuestions("companions", jsonObjectOf([("part", JsonString(name))]), questions, cacheable: true,
        onShadow: { answers: ?JsonObject => shadow.observe(if (noCompanions(answers)) { "none" } else { None<String> }) },
        transport: transport))
}

const PICK_NAME_CONFIDENCE = 0.75

public func jevPickPartName(names: Array<String>, transport!: Transport = httpsTransport): ?String {
    let unique = ArrayList<String>()
    for (name in names) {
        let clipped = clipText(name, JEV_PART_TEXT)
        if (clipped != "" && !unique.contains(clipped)) {
            unique.add(clipped)
        }
    }
    if (unique.size < 2) {
        return None
    }
    let criteria = jsonObjectOf([("uncertain", JsonString("None is clearly better than the others"))])
    for (i in 0..unique.size) {
        criteria.put("n${i}", JsonString(unique[i]))
    }
    let questions = jsonObjectOf([("best_name", jsonObjectOf([("type", JsonString("choice")), ("instructions",
        JsonString("Which of these names for the same part is most likely to match an auto-parts catalog section? " +
            "Prefer the one whose main noun is the component itself rather than a packaging word such as kit or set.")),
        ("criteria", criteria)]))])
    let answers = runJevQuestions("part-name-pick", jsonObjectOf([("names", JsonArray(unique |> map { n: String =>
        (JsonString(n) as JsonValue).getOrThrow() } |> collectArrayList))]), questions, cacheable: true, transport: transport) ??
        return None
    let choice = confidentChoice(answerOf(answers, "best_name"), PICK_NAME_CONFIDENCE) ?? return None
    if (!choice.startsWith("n")) {
        return None
    }
    let index = Int64.tryParse(choice[1..]) ?? return None
    if (index >= 0 && index < unique.size) { unique[index] } else { None }
}

const READ_REPLY_CONFIDENCE = 0.9
const MAX_ASKED_TEXT = 400
const MAX_REPLY_TEXT = 300
const MAX_OPTION_TEXT = 160

public func jevReadReply(question: String, reply: String, options: Array<(String, String)>,
    transport!: Transport = httpsTransport): ?String {
    let asked = clipText(question, MAX_ASKED_TEXT)
    let said = clipText(reply, MAX_REPLY_TEXT)
    let ids = options |> map { option: (String, String) => option[0] } |> collectArray
    if (asked == "" || said == "" || ids.size < 2 || ids.contains("other")) {
        return None
    }
    let criteria = jsonObjectOf([("other", JsonString("Neither: a question back, a new request, or unclear"))])
    for ((id, label) in options) {
        criteria.put(id, JsonString(clipText(label, MAX_OPTION_TEXT)))
    }
    let questions = jsonObjectOf([("answer", jsonObjectOf([("type", JsonString("choice")),
        ("instructions", JsonString("The shop asked `question` and the customer replied `reply`. Which answer does the reply give?")),
        ("criteria", criteria)]))])
    let answers = runJevQuestions("pending-reply", jsonObjectOf([("question", JsonString(asked)), ("reply", JsonString(said))]),
        questions, cacheable: true, transport: transport) ?? return None
    let choice = confidentChoice(answerOf(answers, "answer"), READ_REPLY_CONFIDENCE) ?? return None
    if (ids.contains(choice)) { choice } else { None }
}

public func jevYesNoReply(question: String, reply: String, transport!: Transport = httpsTransport): ?String {
    jevReadReply(question, reply, [("accepted", "Yes -- the customer agrees"), ("declined", "No -- the customer declines")],
        transport: transport)
}

const MAX_PICK_CARS = 8
const MAX_PICK_WORDS = 600
const PICK_CAR_CONFIDENCE = 0.9

public func jevPickSavedCar(cars: Array<JsonObject>, texts: Array<String>, transport!: Transport = httpsTransport): ?Int64 {
    let listed = cars[..min(cars.size, MAX_PICK_CARS)]
    let described = listed |> map { car: JsonObject =>
        jevCar(contextFromSavedCar(car))
    } |> collectArray
    if (listed.size < 2 || (described |> any { car: ?JsonObject => car.isNone() })) {
        return None
    }
    let words = String.join(stripVinTokens(String.join(texts, delimiter: "\n")).split(" ", removeEmpty: true), delimiter: " ")
        .replace("\n", " ")
    let runes = words.toRuneArray()
    let recent = String(runes[max(0, runes.size - MAX_PICK_WORDS)..]).trimAscii()
    if (recent == "") {
        return None
    }
    let criteria = jsonObjectOf([("none", JsonString("The messages do not say which of these cars"))])
    for (i in 0..described.size) {
        let car = described[i].getOrThrow()
        criteria.put("c${i}", JsonString(String.join(["make", "model", "year", "engine"] |> map { key: String => jsonText(car, key) } |>
            filter { part: String => part != "" } |> collectArray, delimiter: " ")))
    }
    let questions = jsonObjectOf([("car", jsonObjectOf([("type", JsonString("choice")), ("instructions",
        JsonString("Which of the customer's cars are these messages about? Choose none unless the customer named or clearly " +
            "described one of them.")), ("criteria", criteria)]))])
    let answers = runJevQuestions("saved-car", jsonObjectOf([("customer", JsonString(recent))]), questions, cacheable: true,
        transport: transport) ?? return None
    let choice = confidentChoice(answerOf(answers, "car"), PICK_CAR_CONFIDENCE) ?? return None
    if (!choice.startsWith("c")) {
        return None
    }
    let index = Int64.tryParse(choice[1..]) ?? return None
    if (index >= 0 && index < listed.size) { index } else { None }
}


