package carmax_server.parts

import std.collection.*
import std.convert.*
import std.env.*
import std.time.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.storage.*
import carmax_server.util.*
import carmax_server.vendors.*

public const DEFAULT_MAX_CANDIDATES = 4
const MAX_CONFIGURED_CANDIDATES = 8
const MAX_SPECS = 12
const MAX_EXPLANATION_LENGTH = 400
const OEM_TEMPERATURE = 0.1
let ENGINE_ATTRIBUTE_KEYS = ["engine", "engine_code", "enginecode", "engine_type", "enginetype", "engine_model",
    "enginemodel", "engine_no", "engine_number", "motor", "displacement", "engine_volume", "engine_capacity"]
let EXTRA_SPEC_KEYS = ["transmission", "drive", "drive_type", "market", "region", "body", "grade", "fuel", "model_year",
    "date", "manufactured"]
let PART_NOT_ON_VEHICLE_FALLBACK = "На вашем автомобиле такая деталь конструкцией не предусмотрена."
let PART_NOT_ON_VEHICLE_INVITE = "Напишите, пожалуйста, как деталь называется у вас или что именно нужно починить — подберу то, что на эту машину ставится."
let OEM_UNVERIFIED_MESSAGE = "Я определил, какая деталь вам нужна, но не смог подтвердить, что найденные варианты подходят именно к вашей машине — по проверке они от другой модели или модификации. Предлагать их не буду."
let OEM_UNVERIFIED_INVITE = "Если у вас есть оригинальный номер детали — пришлите его, найду по нему. Или уточните год выпуска и двигатель, и я попробую ещё раз."

public class CarContext {
    public CarContext(public let source: String, public let make: String, public let model: String,
        public let year: ?Int64, public let engine: String, public let specs: Array<String>) {}

    public var description = ""

    public prop descriptor: String {
        get() { if (description != "") { description } else { buildCarDescriptor(make, model, year, engine, specs) } }
    }

    public func cacheKey(): String {
        "${freeText(make)}|${freeText(model)}|${year.map { y: Int64 => y.toString() } ?? ""}|${freeText(engine)}"
    }
}

public class OemResult {
    public var oem = ""
    public var normalizedOem = ""
    public var grounded = false
    public var confidence = "low"
    public var part = ""
    public var reason = ""
    public var neededInfo = ""
    public var searchSummary = ""
    public var groundingDomains = ArrayList<String>()
    public var carSource = ""
    public var cached = false

    public func toJson(): JsonObject {
        let json = JsonObject()
        for ((key, value) in [("oem", oem), ("normalizedOem", normalizedOem), ("confidence", confidence), ("part", part),
            ("reason", reason), ("neededInfo", neededInfo), ("searchSummary", searchSummary), ("carSource", carSource)]) {
            json.put(key, JsonString(value))
        }
        json.put("grounded", JsonBool(grounded))
        json.put("groundingDomains", JsonArray(groundingDomains |> map { d: String => (JsonString(d) as JsonValue).getOrThrow() } |> collectArrayList))
        json
    }

    public static func fromJson(json: JsonObject): OemResult {
        let result = OemResult()
        result.oem = jsonText(json, "oem")
        result.normalizedOem = jsonText(json, "normalizedOem")
        result.grounded = jsonTruthy(json.get("grounded"))
        result.confidence = jsonText(json, "confidence")
        result.part = jsonText(json, "part")
        result.reason = jsonText(json, "reason")
        result.neededInfo = jsonText(json, "neededInfo")
        result.searchSummary = jsonText(json, "searchSummary")
        result.carSource = jsonText(json, "carSource")
        for (domain in json.get("groundingDomains").flatMap { v: JsonValue => v as JsonArray }?.getItems() ?? ArrayList<JsonValue>()) {
            result.groundingDomains.add(jsonScalar(Some(domain)))
        }
        result
    }
}

public class OemCandidate {
    public OemCandidate(public let oem: String, public let brand: String, public let part: String,
        public let superseded: Bool, public let reason: String, public let grounded: Bool, public let rank: Int64,
        public let source: String) {}

    public prop normalizedOem: String {
        get() { normalizeArticle(oem) }
    }

    public func toJson(): JsonObject {
        let json = JsonObject()
        json.put("oem", JsonString(oem))
        json.put("superseded", JsonBool(superseded))
        json.put("grounded", JsonBool(grounded))
        json.put("reason", if (reason == "") { JsonNull() } else { JsonString(reason) })
        json.put("source", JsonString(source))
        json
    }
}

public class FitmentVerdict {
    public FitmentVerdict(public let matched: Bool, public let reason: String, public let detail!: String = "",
        public let engine!: CarTypesMatch = CarTypesMatch(false, "")) {}
}

public class CarDetailsNeeded <: Exception {
    public init() {
        super("needs_car_details")
    }
}

public func extractJson(text: String): JsonObject {
    let cleaned = text.replace("```json", "").replace("```JSON", "").replace("```", "").trimAscii()
    try {
        return JsonValue.fromStr(cleaned).asObject()
    } catch (_: Exception) {}
    let start = cleaned.indexOf("{") ?? throw AiError(0, "Gemini did not return valid JSON.")
    let end = cleaned.lastIndexOf("}") ?? throw AiError(0, "Gemini did not return valid JSON.")
    if (end <= start) {
        throw AiError(0, "Gemini did not return valid JSON.")
    }
    try {
        JsonValue.fromStr(cleaned[start..end + 1]).asObject()
    } catch (_: Exception) {
        throw AiError(0, "Gemini did not return valid JSON.")
    }
}

public func groundingDomains(response: GenResponse): ArrayList<String> {
    let domains = ArrayList<String>()
    for ((_, uri) in response.sources) {
        let rest = if (uri.contains("://")) { uri[(uri.indexOf("://") ?? 0) + 3..] } else { continue }
        var host = rest[..min(rest.indexOf("/") ?? rest.size, rest.indexOf("?") ?? rest.size)].toAsciiLower()
        if (host.startsWith("www.")) {
            host = host[4..]
        }
        if (host != "" && !domains.contains(host)) {
            domains.add(host)
        }
    }
    domains
}

public func buildCarDescriptor(make: String, model: String, year: ?Int64, engine: String, specs: Array<String>): String {
    let head = [make.trimAscii(), model.trimAscii(), year.map { y: Int64 => y.toString() } ?? "", engine.trimAscii()] |>
        filter { part: String => part != "" } |> collectArray
    let tail = if (specs.isEmpty()) { "" } else { " (${String.join(specs, delimiter: ", ")})" }
    "${String.join(head, delimiter: " ")}${tail}".trimAscii()
}

public func contextFromVinCar(vinCar: JsonObject): ?CarContext {
    let make = jsonText(vinCar, "brand").trimAscii()
    let model = jsonText(vinCar, "name").trimAscii()
    if (make == "" || model == "") {
        return None
    }
    let attributes = jsonObjects(vinCar.get("attributes"))
    let specs = ArrayList<String>()
    for (attribute in attributes) {
        let key = jsonText(attribute, "key").trimAscii().toAsciiLower()
        let value = jsonText(attribute, "value").trimAscii()
        if (value == "" || !(ENGINE_ATTRIBUTE_KEYS.contains(key) || EXTRA_SPEC_KEYS.contains(key))) {
            continue
        }
        let label = jsonText(attribute, "name").trimAscii()
        let line = "${if (label == "") { key } else { label }}: ${value}"
        if (!specs.contains(line)) {
            specs.add(line)
        }
        if (specs.size >= MAX_SPECS) {
            break
        }
    }
    CarContext("vin_decoder", make, model, mapVinCarToClientCar(vinCar)?.year, engineAttribute(attributes), specs.toArray())
}

public func contextFromSavedCar(car: JsonObject): ?CarContext {
    let make = jsonText(car, "make").trimAscii()
    let model = jsonText(car, "model").trimAscii()
    if (make == "" || model == "") {
        return None
    }
    let engine = jsonText(car, "engine").trimAscii()
    let field = { camel: String, snake: String =>
        let value = jsonText(car, camel).trimAscii()
        if (value == "") { jsonText(car, snake).trimAscii() } else { value }
    }
    let specs = [("engine", "engine", "engine"), ("transmission", "transmission", "transmission"), ("drive", "driveType", "drive_type"),
        ("fuel", "fuelType", "fuel_type")] |>
        map { spec: (String, String, String) => if (field(spec[1], spec[2]) == "") { "" } else { "${spec[0]}: ${field(spec[1], spec[2])}" } } |>
        filter { line: String => line != "" } |> collectArray
    let year = match (car.get("year")) {
        case Some(number: JsonInt) => Some(number.getValue())
        case Some(text: JsonString) => Int64.tryParse(text.getValue().trimAscii())
        case _ => None<Int64>
    }
    CarContext("profile", make, model, year, engine, specs)
}

public func resolveCarContext(vinCar: ?JsonObject, savedCars: Array<JsonObject>, vin: String): CarContext {
    if (let Some(car) <- vinCar) {
        if (let Some(context) <- contextFromVinCar(car)) {
            return context
        }
    }
    let wanted = vin.trimAscii().toAsciiUpper()
    let matched = match (savedCars |> filter { car: JsonObject => wanted != "" && jsonText(car, "vin").trimAscii().toAsciiUpper() == wanted } |> first) {
        case Some(car) => Some(car)
        case None where savedCars.size == 1 => Some(savedCars[0])
        case None => None<JsonObject>
    }
    if (let Some(car) <- matched) {
        if (let Some(context) <- contextFromSavedCar(car)) {
            return context
        }
    }
    throw CarDetailsNeeded()
}

public func resolveSearchCarContext(vinCar: ?JsonObject, savedCars: Array<JsonObject>, vin: String, messages: ArrayList<JsonObject>,
    agent: ?ChatAgent, model: String, pickSaved!: (Array<JsonObject>, Array<String>) -> ?Int64 = { cars: Array<JsonObject>,
        texts: Array<String> => jevPickSavedCar(cars, texts) }): CarContext {
    try {
        return resolveCarContext(vinCar, savedCars, vin)
    } catch (_: CarDetailsNeeded) {}
    let pickable = if (savedCars.size == 1) { Array<JsonObject>() } else { savedCars }
    describeSearchCar(pickable, messages, agent, model, pickSaved: pickSaved) ?? throw CarDetailsNeeded()
}

public func clientCarFromContext(context: CarContext): ?ClientCar {
    let year = context.year ?? return None
    if (context.make.trimAscii() == "" || context.model.trimAscii() == "" || !isPlausibleVehicleYear(year)) {
        return None
    }
    ClientCar(context.make.trimAscii(), context.model.trimAscii(), year, engine: context.engine.trimAscii())
}

public func verifyOemFitment(oemCode: String, clientCar: ?ClientCar, guid: String, deadline: MonoTime,
    fetchCard: CardFetch): FitmentVerdict {
    if (oemCode.trimAscii() == "") {
        return FitmentVerdict(false, "missing_oem")
    }
    let car = clientCar ?? return FitmentVerdict(false, "client_car_unavailable")
    if (guid.trimAscii() == "") {
        return FitmentVerdict(false, "missing_guid")
    }
    let card = try { fetchCard(guid, deadline) } catch (e: Exception) {
        return FitmentVerdict(false, "productcard_unavailable", detail: (e as VendorError)?.code ?? e.message)
    }
    let carTypes = match (card.get("carTypes")) {
        case Some(list: JsonArray) => jsonObjects(list)
        case _ => return FitmentVerdict(false, "productcard_malformed")
    }
    let fit = matchCarTypesDetailed(carTypes, car)
    FitmentVerdict(fit.matched, if (fit.matched) { "cartypes_confirmed" } else { "cartypes_${fit.reason}" }, engine: fit)
}

public func buildPartNotOnVehicleMessage(explanation: String): String {
    "${usableExplanation(explanation) |> orDefault(PART_NOT_ON_VEHICLE_FALLBACK)}\n\n${PART_NOT_ON_VEHICLE_INVITE}"
}

public func buildOemUnverifiedMessage(): String {
    "${OEM_UNVERIFIED_MESSAGE}\n\n${OEM_UNVERIFIED_INVITE}"
}

public func buildNeedsPartDetailsMessage(explanation: String): String {
    let asked = usableExplanation(explanation)
    if (asked == "") {
        return ""
    }
    "Чтобы подобрать деталь точно, нужно уточнение: ${asked}\n\nНапишите, пожалуйста, эти данные — и я продолжу поиск."
}

public func recoverOemViaGemini(db: Db, context: CarContext, vin: String, partName: String, client: GenAI,
    extraInfo!: String = "", deadline!: MonoTime = MonoTime.now() + geminiBudget(), cache!: Bool = true): (?OemResult, JsonObject) {
    let diagnostics = JsonObject()
    let started = MonoTime.now()
    let finish = { rejected: ?String =>
        diagnostics.put("rejected", rejected.map { r: String => (JsonString(r) as JsonValue).getOrThrow() } ?? JsonNull())
        diagnostics.put("elapsedMs", JsonInt((MonoTime.now() - started).toMilliseconds()))
    }
    diagnostics.put("cached", JsonBool(false))
    if (!geminiConfigured()) {
        finish("not_configured")
        return (None, diagnostics)
    }
    if (partName.trimAscii() == "" || context.descriptor == "") {
        finish("insufficient_input")
        return (None, diagnostics)
    }
    let cacheKey = "gemini:oem:${context.cacheKey()}:${freeText(partName)}"
    if (cache) {
        if (let Some(hit) <- readAiCache(db, cacheKey)) {
            if (jsonText(hit, "oem") != "") {
                let result = OemResult.fromJson(hit)
                result.cached = true
                diagnostics.put("cached", JsonBool(true))
                finish(None)
                return (result, diagnostics)
            }
        }
    }
    let request = GenRequest(buildOemPrompt(context.descriptor, vin, partName, extraInfo))
    request.temperature = OEM_TEMPERATURE
    request.googleSearch = true
    request.deadline = deadline
    request.meta.put("stage", JsonString("oem_fallback"))
    request.meta.put("part", JsonString(partName))
    println("[GeminiOEM] query: ${buildOemQuery(context.descriptor, maskIdentifier(vin), partName)}")
    let response = try { client.generate(request) } catch (e: Exception) {
        finish(if (MonoTime.now() >= deadline || e.message == "deadline_exceeded") { "deadline_exceeded" } else { "call_failed" })
        return (None, diagnostics)
    }
    let domains = groundingDomains(response)
    diagnostics.put("grounding", groundingJson(response, domains))
    let parsed = try { extractJson(response.text) } catch (_: AiError) {
        finish("unparseable")
        return (None, diagnostics)
    }
    let oem = jsonText(parsed, "oem").trimAscii()
    let notApplicable = match (parsed.get("partNotApplicable")) {
        case Some(flag: JsonBool) => flag.getValue()
        case _ => false
    }
    let outcome = JsonObject()
    outcome.put("oem", JsonString(oem))
    outcome.put("confidence", parsed.get("confidence") ?? JsonNull())
    outcome.put("partNotApplicable", JsonBool(notApplicable))
    noteOutcome(response, outcome)
    if (oem == "") {
        diagnostics.put("neededInfo", JsonString(jsonText(parsed, "neededInfo").trimAscii()))
        if (notApplicable) {
            diagnostics.put("notApplicableReason", JsonString(jsonText(parsed, "notApplicableReason").trimAscii()))
            finish("part_not_applicable")
        } else {
            finish("no_oem_returned")
        }
        return (None, diagnostics)
    }
    if (!looksLikeArticle(oem)) {
        finish("syntax")
        return (None, diagnostics)
    }
    let result = OemResult()
    result.oem = oem
    result.normalizedOem = normalizeArticle(oem)
    result.grounded = response.grounded
    result.confidence = match (jsonText(parsed, "confidence").toAsciiLower()) {
        case level where level == "high" || level == "medium" || level == "low" => level
        case _ => "low"
    }
    result.part = jsonText(parsed, "part").trimAscii() |> orDefault(partName.trimAscii())
    result.reason = jsonText(parsed, "reason").trimAscii()
    result.neededInfo = jsonText(parsed, "neededInfo").trimAscii()
    result.searchSummary = jsonText(parsed, "searchSummary").trimAscii()
    result.groundingDomains = domains
    result.carSource = context.source
    if (cache) {
        writeAiCache(db, cacheKey, result.toJson())
    }
    finish(None)
    (result, diagnostics)
}

public func geminiOemSearchMaxCandidates(): Int64 {
    match (Int64.tryParse(getVariable("GEMINI_OEM_CANDIDATES") ?? "")) {
        case Some(count) where count >= 1 => min(count, MAX_CONFIGURED_CANDIDATES)
        case _ => DEFAULT_MAX_CANDIDATES
    }
}

public func dedupeCandidates(candidates: Array<OemCandidate>, limit: Int64): ArrayList<OemCandidate> {
    let seen = HashSet<String>()
    let kept = ArrayList<OemCandidate>()
    for (candidate in candidates where looksLikeArticle(candidate.oem) && seen.add(candidate.normalizedOem)) {
        kept.add(candidate)
        if (kept.size >= limit) {
            break
        }
    }
    kept
}

public func searchOemCandidates(db: Db, context: CarContext, vin: String, partName: String, client: GenAI,
    extraInfo!: String = "", deadline!: MonoTime = MonoTime.now() + geminiBudget(),
    maxCandidates!: Int64 = geminiOemSearchMaxCandidates()): (ArrayList<OemCandidate>, JsonObject) {
    let diagnostics = JsonObject()
    let started = MonoTime.now()
    diagnostics.put("grounded", JsonBool(false))
    let done = { rejected: ?String, found: ArrayList<OemCandidate> =>
        diagnostics.put("rejected", rejected.map { r: String => (JsonString(r) as JsonValue).getOrThrow() } ?? JsonNull())
        diagnostics.put("elapsedMs", JsonInt((MonoTime.now() - started).toMilliseconds()))
        (found, diagnostics)
    }
    if (!geminiConfigured()) {
        return done("not_configured", ArrayList<OemCandidate>())
    }
    if (partName.trimAscii() == "" || context.descriptor == "") {
        return done("insufficient_input", ArrayList<OemCandidate>())
    }
    let (primaryResult, _) = recoverOemViaGemini(db, context, vin, partName, client, extraInfo: extraInfo, deadline: deadline)
    let primary = primaryResult.map { result: OemResult =>
        OemCandidate(result.oem, "", result.part, false, result.reason, result.grounded, 0, "gemini_primary")
    }
    let onlyPrimary = ArrayList<OemCandidate>(primary.map { candidate: OemCandidate => [candidate] } ?? [])
    if (primary.isSome()) {
        diagnostics.put("primaryFrom", JsonString("recoverOemViaGemini"))
    }
    if (maxCandidates <= 1 || MonoTime.now() >= deadline) {
        return done(None, onlyPrimary)
    }
    let request = GenRequest(buildCandidatePrompt(context.descriptor, vin, partName, extraInfo))
    request.temperature = OEM_TEMPERATURE
    request.googleSearch = true
    request.deadline = deadline
    let response = try { client.generate(request) } catch (e: Exception) {
        return done(if (MonoTime.now() >= deadline || e.message == "deadline_exceeded") { "deadline_exceeded" } else { "call_failed" }, onlyPrimary)
    }
    diagnostics.put("grounded", JsonBool(response.grounded))
    diagnostics.put("groundingQueries", JsonInt(response.searchQueries.size))
    let parsed = try { extractJson(response.text) } catch (_: AiError) { return done("unparseable", onlyPrimary) }
    diagnostics.put("neededInfo", JsonString(jsonText(parsed, "neededInfo").trimAscii()))
    let swept = ArrayList<OemCandidate>(onlyPrimary)
    var rank = 1
    for (candidate in jsonObjects(parsed.get("candidates"))) {
        swept.add(OemCandidate(jsonText(candidate, "oem").trimAscii(), jsonText(candidate, "brand").trimAscii(),
            jsonText(candidate, "part").trimAscii() |> orDefault(partName.trimAscii()), jsonTruthy(candidate.get("superseded")),
            jsonText(candidate, "reason").trimAscii(), response.grounded, rank, "gemini_sweep"))
        rank++
    }
    done(None, dedupeCandidates(swept.toArray(), maxCandidates))
}

func engineAttribute(attributes: ArrayList<JsonObject>): String {
    for (attribute in attributes where ENGINE_ATTRIBUTE_KEYS.contains(jsonText(attribute, "key").trimAscii().toAsciiLower())) {
        let value = jsonText(attribute, "value").trimAscii()
        if (value != "") {
            return value
        }
    }
    for (attribute in attributes) {
        let label = freeText(jsonText(attribute, "name"))
        if (label.contains("двигат") || label.contains("мотор") || label.contains("объем") || label.contains("объём")) {
            let value = jsonText(attribute, "value").trimAscii()
            if (value != "") {
                return value
            }
        }
    }
    ""
}

func usableExplanation(explanation: String): String {
    let collapsed = cleanText(explanation)
    if (collapsed == "" || collapsed.toRuneArray().size > MAX_EXPLANATION_LENGTH) {
        return ""
    }
    if (hasCyrillic(collapsed)) { collapsed } else { "" }
}

func groundingJson(response: GenResponse, domains: ArrayList<String>): JsonObject {
    let grounding = JsonObject()
    grounding.put("grounded", JsonBool(response.grounded))
    grounding.put("chunkCount", JsonInt(response.sources.size))
    grounding.put("queryCount", JsonInt(response.searchQueries.size))
    grounding.put("domains", JsonArray(domains |> map { d: String => (JsonString(d) as JsonValue).getOrThrow() } |> collectArrayList))
    grounding
}

public func buildOemQuery(descriptor: String, vin: String, partName: String): String {
    let identifier = if (vin.trimAscii() == "") { "не указан" } else { vin.trimAscii() }
    "Найди мне OEM номер ${partName.trimAscii()} на машину ${descriptor.trimAscii()} VIN номер ${identifier}"
}

func buildOemPrompt(descriptor: String, vin: String, partName: String, extraInfo: String): String {
    let query = buildOemQuery(descriptor, vin, partName)
    """
You are an expert automotive OEM parts researcher.
You MUST use Google Search before answering. Do NOT determine the OEM number
from memory alone.
REQUEST:
${query}
ADDITIONAL INFORMATION:
${if (extraInfo == "") { "Not provided" } else { extraInfo }}
INSTRUCTIONS:
1. Search the web for this exact vehicle and this exact part. Use several query
   strategies, in Russian and English:
   "${descriptor} ${partName} OEM"
   "${descriptor} ${partName} оригинальный номер"
   "${descriptor} ${partName} артикул"
   "${partName} original part number"
2. Prefer manufacturer parts catalogs, official dealer catalogs, OEM EPC
   catalogs, established automotive catalogs, and major parts distributors.
3. Do NOT choose a number because it appears once. Cross-check it across
   multiple independent sources.
4. Make sure the number is for the EXACT requested component. Be careful with:
   left vs right, front vs rear, inner vs outer, engine and transmission
   variants, production dates, facelift differences, regional versions,
   ABS / non-ABS, connector differences, number of teeth or splines, dimensions.
5. The part name may be Russian or English; understand both.
   датчик коленвала = crankshaft position sensor, ступица = wheel hub,
   граната наружная = outer CV joint, колодки передние = front brake pads,
   подшипник ступицы = wheel bearing.
6. Return exactly ONE OEM number -- the single most likely correct one. Never a
   list.
7. Do NOT invent an OEM number. If the evidence is weak, return an empty "oem"
   and say what is missing in "neededInfo" -- IN RUSSIAN, addressed to the
   customer, naming the detail you need from them. An empty answer is correct
   and useful; a guessed one causes a real customer to be sold the wrong part.
8. Separate "I could not find the number" from "this car does not have this
   part". Cars are asked for components their design never included: a rear
   anti-roll bar the trim does not fit, and therefore no rear stabilizer
   links; drum rear brakes, and therefore no rear discs; a naturally
   aspirated engine, and therefore no turbo. When the requested component is
   genuinely ABSENT from THIS exact vehicle, set "partNotApplicable" to true,
   leave "oem" empty, and write "notApplicableReason" as one or two sentences
   IN RUSSIAN, addressed to the customer, naming what the car has instead
   when you know it.
   Set it true only when you are confident the component is not part of this
   vehicle. Not finding a number is NOT the same thing -- in that case leave
   "partNotApplicable" false and use "neededInfo".
Return STRICT JSON only, no markdown and no code fences:
{
  "oem": "OEM NUMBER",
  "confidence": "high",
  "vehicle": { "make": "", "model": "", "year": "", "engine": "", "engineCode": "", "market": "" },
  "part": "",
  "reason": "",
  "partNotApplicable": false,
  "notApplicableReason": "",
  "neededInfo": "",
  "searchSummary": ""
}
"confidence" must be exactly "high", "medium", or "low".
"partNotApplicable" must be true or false.
Set "neededInfo" to "" when no further information is required.
"""
}

func buildCandidatePrompt(descriptor: String, vin: String, partName: String, extraInfo: String): String {
    """
You are an automotive OEM parts catalog expert.
VEHICLE: ${descriptor}
${if (vin == "") { "VIN: not provided" } else { "VIN: ${vin}" }}
PART REQUESTED: ${partName}
${if (extraInfo == "") { "" } else { "CUSTOMER'S OWN WORDS: ${extraInfo}" }}
Task: list the OEM part numbers that could be the correct part for THIS
vehicle, best first. Use Google Search when it would help.
Rules:
1. Rank by likelihood. The first entry must be your single best answer.
2. Include a superseded or replaced number as its own entry when the
   manufacturer has revised the part -- warehouses often stock the old number
   long after the catalog has moved on. Mark it with "superseded": true.
3. Do NOT list numbers for a different vehicle, a different side, or a
   different variant to pad the list. Be careful with: left vs right, front vs
   rear, inner vs outer, engine and transmission variants, production dates,
   facelift differences, regional versions, ABS / non-ABS, connector
   differences, number of teeth or splines, dimensions.
4. The part name may be Russian or English; understand both.
   датчик коленвала = crankshaft position sensor, ступица = wheel hub,
   граната наружная = outer CV joint, колодки передние = front brake pads,
   подшипник ступицы = wheel bearing.
5. Return AT MOST ${geminiOemSearchMaxCandidates()} entries. Fewer is better
   than padded. An empty list is a valid, useful answer when the evidence is
   weak -- a guessed number causes a real customer to be sold the wrong part.
6. Do NOT invent an OEM number, and do NOT cite a source you did not read.
Return STRICT JSON only, no markdown and no code fences:
{
  "candidates": [
    { "oem": "", "brand": "", "part": "", "superseded": false, "reason": "" }
  ],
  "vehicle": { "make": "", "model": "", "year": "", "engine": "" },
  "neededInfo": ""
}
Set "neededInfo" to "" when no further information is required.
"""
}

let CONVERSATION_CAR_PROMPT = """
You extract vehicle facts a customer has ALREADY STATED in a car-parts chat.

Read the conversation and report only what the customer explicitly said about their own car.

Rules:
- Never guess, infer, or complete a partial fact. "Toyota" alone means make only.
- Never use a car mentioned as an example, comparison, or someone else's.
- If the customer never stated their car, return every field as null.

Return STRICT JSON only, no markdown, no code fences:
{"make": null, "model": null, "year": null, "engine": null}
"""
const TRANSCRIPT_MESSAGES = 16
const TRANSCRIPT_CHARS = 6000
const CAR_EXTRACTION_TOKENS = 200
const JEV_CUSTOMER_TEXTS = 6

public func contextFromConversation(messages: ArrayList<JsonObject>, agent: ChatAgent, model: String): ?CarContext {
    let lines = ArrayList<String>()
    for (message in messages) {
        let role = jsonText(message, "role")
        if ((role == "user" || role == "assistant") && jsonText(message, "content").trimAscii() != "") {
            lines.add("${role}: ${jsonText(message, "content").trimAscii()}")
        }
    }
    var transcript = String.join(lines.toArray()[max(0, lines.size - TRANSCRIPT_MESSAGES)..], delimiter: "\n")
    if (transcript == "") {
        return None
    }
    let runes = transcript.toRuneArray()
    if (runes.size > TRANSCRIPT_CHARS) {
        transcript = String(runes[runes.size - TRANSCRIPT_CHARS..])
    }
    let parsed = try {
        let completion = agent.chat(ArrayList<JsonObject>([jsonObjectOf([("role", JsonString("system")),
            ("content", JsonString(CONVERSATION_CAR_PROMPT.trimAscii()))]), jsonObjectOf([("role", JsonString("user")),
            ("content", JsonString(transcript))])]), jsonObjectOf([("model", JsonString(model)),
            ("max_tokens", JsonInt(CAR_EXTRACTION_TOKENS)), ("temperature", JsonInt(0))]))
        extractJson(jsonText(firstMessage(completion), "content"))
    } catch (_: Exception) {
        return None
    }
    let make = jsonText(parsed, "make").trimAscii()
    let carModel = jsonText(parsed, "model").trimAscii()
    if (make == "" || carModel == "") {
        return None
    }
    let year = match (parsed.get("year")) {
        case Some(number: JsonInt) => Some(number.getValue())
        case Some(text: JsonString) => Int64.tryParse(text.getValue().trimAscii())
        case _ => None<Int64>
    }
    let engine = jsonText(parsed, "engine").trimAscii()
    CarContext("conversation", make, carModel, year, engine, if (engine == "") { [] } else { ["engine: ${engine}"] })
}

func customerTexts(messages: ArrayList<JsonObject>): Array<String> {
    let texts = ArrayList<String>()
    for (message in messages where jsonText(message, "role") == "user") {
        match (message.get("content")) {
            case Some(text: JsonString) => texts.add(text.getValue())
            case Some(parts: JsonArray) => texts.add(String.join(jsonObjects(parts) |> map { part: JsonObject =>
                if (jsonText(part, "type") == "text") { jsonText(part, "text") } else { "" } } |> collectArray, delimiter: " "))
            case _ => ()
        }
    }
    texts.toArray()[max(0, texts.size - JEV_CUSTOMER_TEXTS)..]
}

public func describeSearchCar(savedCars: Array<JsonObject>, messages: ArrayList<JsonObject>, agent: ?ChatAgent, model: String,
    pickSaved!: (Array<JsonObject>, Array<String>) -> ?Int64 = { cars: Array<JsonObject>, texts: Array<String> =>
        jevPickSavedCar(cars, texts) }): ?CarContext {
    if (savedCars.size == 1) {
        if (let Some(context) <- contextFromSavedCar(savedCars[0])) {
            return context
        }
    }
    if (savedCars.size >= 2) {
        if (let Some(index) <- pickSaved(savedCars, customerTexts(messages))) {
            if (let Some(context) <- contextFromSavedCar(savedCars[index])) {
                return context
            }
        }
    }
    contextFromConversation(messages, agent ?? return None, model)
}
