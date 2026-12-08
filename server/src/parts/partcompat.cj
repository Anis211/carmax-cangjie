package carmax_server.parts

import std.collection.*
import std.convert.*
import std.env.*
import std.math.*
import std.time.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.storage.*
import carmax_server.util.*

const DEFAULT_MIN_PERCENT = 70
const DEFAULT_ANALOG_MIN_PERCENT = 60
const MAX_ANALOGS_SCORED = 20
const MAX_PERCENT = 100
let DEFAULT_COMPAT_TIMEOUT = Duration.second * 20
let SCORING_RULES = """
Score 0-100, where the number is your confidence that this exact part fits
this exact vehicle:
  90-100  certain fit -- the part is catalogued for this make/model/year/engine
  70-89   very likely -- consistent with the vehicle, no contradicting detail
  40-69   uncertain -- plausible, but a detail that matters (generation,
          facelift, engine variant, market, side, ABS/non-ABS, body style)
          could not be confirmed
  0-39    likely wrong -- something specific contradicts this vehicle
Be strict about: left vs right, front vs rear, inner vs outer, engine and
transmission variants, production date and facelift boundaries, regional/market
versions, ABS vs non-ABS, connector type, number of teeth or splines.
Do NOT inflate a score because the part name sounds right. If you cannot
confirm the vehicle-specific details, that is what 40-69 is for.
"""

public class CompatScore {
    public var percent: ?Int64 = None
    public var verdict = "unknown"
    public var source = ""
    public var reason = ""
    public var concern = ""
    public var applied = false
    public var skipped = ""

    public static func skip(why: String): CompatScore {
        let score = CompatScore()
        score.skipped = why
        score
    }

    public static func decided(percent: Int64, verdict: String, source: String, reason: String): CompatScore {
        let score = CompatScore()
        score.percent = percent
        score.verdict = verdict
        score.source = source
        score.reason = reason
        score.applied = true
        score
    }

    public func toJson(): JsonObject {
        let json = JsonObject()
        json.put("percent", percent.map { p: Int64 => (JsonInt(p) as JsonValue).getOrThrow() } ?? JsonNull())
        for ((key, value) in [("verdict", verdict), ("source", source), ("reason", reason), ("concern", concern), ("skipped", skipped)]) {
            json.put(key, JsonString(value))
        }
        json.put("applied", JsonBool(applied))
        json
    }

    public static func fromJson(json: JsonObject): CompatScore {
        let score = CompatScore()
        score.percent = match (json.get("percent")) {
            case Some(value: JsonInt) => value.getValue()
            case _ => None
        }
        score.verdict = jsonText(json, "verdict")
        score.source = jsonText(json, "source")
        score.reason = jsonText(json, "reason")
        score.concern = jsonText(json, "concern")
        score.skipped = jsonText(json, "skipped")
        score.applied = jsonTruthy(json.get("applied"))
        score
    }
}

public class AnalogScores {
    public var offers = ArrayList<VendorOffer>()
    public var applied = false
    public var droppedCount = 0
    public var scoredCount = 0
    public var unverifiedCount = 0
    public var batches = 1
    public var scores = HashMap<Int64, (Int64, String)>()
    public var source = ""
    public var skipped = ""
}

class Opinion {
    Opinion(let percent: Int64, let reason: String, let concern: String) {}
}

public func compatMode(): String {
    let mode = (getVariable("GEMINI_COMPAT_MODE") ?? "on").toAsciiLower()
    if (mode == "off" || mode == "advisory" || mode == "on") { mode } else { "on" }
}

public func minCompatPercent(): Int64 {
    percentFromEnv("GEMINI_COMPAT_MIN_PERCENT", DEFAULT_MIN_PERCENT)
}

public func minAnalogCompatPercent(): Int64 {
    percentFromEnv("GEMINI_ANALOG_COMPAT_MIN_PERCENT", DEFAULT_ANALOG_MIN_PERCENT)
}

public func buildPartCompatibilityPrompt(context: CarContext, partName: String, oemCode: String, brand: String): String {
    """
You assess whether a specific auto part fits a specific vehicle.
VEHICLE:
${englishVehicleBlock(context)}
PART THE SUPPLIER CATALOG RETURNED:
Name: ${partName |> orDefault("unknown")}
OEM / article: ${oemCode |> orDefault("unknown")}
Brand: ${brand |> orDefault("original")}
${SCORING_RULES}
Return STRICT JSON only, no markdown and no code fences:
{"percent": 0, "reason": "", "concern": ""}
"reason"  one short sentence for the score.
"concern" the single vehicle detail that most limits your confidence, or "".
"""
}

public func buildPartApplicationsPrompt(partName: String, oemCode: String, context: CarContext): String {
    """
You identify which vehicles a given original part number belongs to.
PART NUMBER: ${oemCode |> orDefault("unknown")}
Described by the supplier as: ${partName |> orDefault("unknown")}
STEP 1. State which manufacturer issues this number and list the vehicle
models and production ranges it is catalogued for. If you do not actually know
this number, say so — an empty list is a correct answer.
STEP 2. Only then, decide whether this vehicle is among them:
${englishVehicleBlock(context)}
Do not adjust step 1 to justify step 2.
Return STRICT JSON only, no markdown and no code fences:
{"manufacturer": "", "applications": ["model (years)"], "vehicleIsListed": true, "percent": 0, "reason": ""}
"vehicleIsListed" true only if the vehicle above appears in your step 1 list.
"percent" 0-100 confidence that the part fits the vehicle above.
If you do not know the number: applications [], vehicleIsListed false, percent 0,
and say "unknown number" in reason.
"""
}

public func buildAnalogCompatibilityPrompt(context: CarContext, partName: String, originalOemCode: String,
    offers: Array<VendorOffer>): String {
    var index = 0
    let lines = ArrayList<String>()
    for (offer in offers) {
        lines.add("${index}) ${analogLabel(offer)}")
        index++
    }
    """
You assess which aftermarket analogs fit a specific vehicle.
VEHICLE:
${englishVehicleBlock(context)}
THE PART BEING REPLACED:
Name: ${partName |> orDefault("unknown")}
Original OEM number: ${originalOemCode |> orDefault("unknown")}
Each candidate below is offered by a supplier as an analog of that OEM number.
A supplier cross-reference is not proof of fit: cross lists routinely span
several generations, markets and body styles of the same model.
${SCORING_RULES}
CANDIDATES:
${String.join(lines.toArray(), delimiter: "\n")}
Return STRICT JSON only, no markdown and no code fences. One entry per
candidate, using its 0-based index:
{"results": [{"index": 0, "percent": 0, "reason": ""}]}
"""
}

public func scorePartCompatibility(db: Db, context: CarContext, partName: String, oemCode: String, guid: String,
    client: GenAI, checkFitment: (?ClientCar) -> FitmentVerdict, checkWeb: (FitmentVerdict, MonoTime) -> WebFitment,
    brand!: String = "", deadline!: MonoTime = MonoTime.now() + DEFAULT_COMPAT_TIMEOUT, cache!: Bool = true,
    modelOpinion!: Bool = true): CompatScore {
    let key = "gemini:fitment:${context.cacheKey()}:${normalizeArticle(oemCode)}"
    let vehicleKnown = context.cacheKey().replace("|", "") != ""
    if (cache && vehicleKnown && normalizeArticle(oemCode) != "") {
        if (let Some(hit) <- readAiCache(db, key)) {
            if (jsonTruthy(hit.get("applied"))) {
                return CompatScore.fromJson(hit)
            }
        }
    }
    let result = scoreUncached(context, partName, oemCode, guid, client, checkFitment, checkWeb, brand, deadline, modelOpinion)
    if (cache && result.applied && vehicleKnown && normalizeArticle(oemCode) != "") {
        writeAiCache(db, key, result.toJson())
    }
    result
}

public func scoreAnalogsCompatibility(context: CarContext, partName: String, originalOemCode: String,
    offers: Array<VendorOffer>, client: GenAI, deadline!: MonoTime = MonoTime.now() + DEFAULT_COMPAT_TIMEOUT,
    scoreCache!: ?AnalogScoreCache = None): AnalogScores {
    if (offers.size <= MAX_ANALOGS_SCORED) {
        return scoreAnalogBatch(context, partName, originalOemCode, offers, client, deadline, scoreCache)
    }
    let advisory = compatMode() == "advisory"
    let total = AnalogScores()
    total.batches = (offers.size + MAX_ANALOGS_SCORED - 1) / MAX_ANALOGS_SCORED
    let kept = HashSet<Int64>()
    var start = 0
    while (start < offers.size) {
        if (MonoTime.now() >= deadline) {
            for (i in start..offers.size) {
                kept.add(i)
            }
            if (total.skipped == "") {
                total.skipped = "deadline"
            }
            break
        }
        let batch = offers[start..min(start + MAX_ANALOGS_SCORED, offers.size)]
        let result = scoreAnalogBatch(context, partName, originalOemCode, batch, client, deadline, scoreCache)
        for (offer in result.offers) {
            for (i in 0..batch.size where refEq(batch[i], offer)) {
                kept.add(start + i)
            }
        }
        total.droppedCount += result.droppedCount
        total.scoredCount += result.scoredCount
        if (result.applied || (advisory && result.scoredCount > 0)) {
            total.applied = total.applied || result.applied
            if (total.source == "") {
                total.source = result.source
            }
        } else if (total.skipped == "") {
            total.skipped = result.skipped
        }
        for ((local, score) in result.scores) {
            total.scores[start + local] = score
        }
        start += MAX_ANALOGS_SCORED
    }
    for (i in 0..offers.size where kept.contains(i)) {
        total.offers.add(offers[i])
    }
    total.unverifiedCount = offers.size - total.scoredCount
    total
}

func scoreUncached(context: CarContext, partName: String, oemCode: String, guid: String, client: GenAI,
    checkFitment: (?ClientCar) -> FitmentVerdict, checkWeb: (FitmentVerdict, MonoTime) -> WebFitment, brand: String,
    deadline: MonoTime, modelOpinion: Bool): CompatScore {
    if (compatMode() == "off") {
        return CompatScore.skip("mode_off")
    }
    if (context.make == "" || context.model == "") {
        return CompatScore.skip("no_car_context")
    }
    if (partName.trimAscii() == "" && oemCode.trimAscii() == "") {
        return CompatScore.skip("no_part")
    }
    let label = "${context.make} ${context.model} ${context.year.map { y: Int64 => y.toString() } ?? ""}".trimAscii()
    let clientCar = clientCarFromContext(context)
    if (clientCar.isSome() && guid.trimAscii() != "") {
        let gate = verifyOriginalPartFitment(oemCode, "open", { => checkFitment(clientCar) }, checkWeb,
            shouldAskWeb: rosskoRejectedFitment)
        let fitment = gate.rossko
        match (gate.decision) {
            case "rossko_confirmed" =>
                return CompatScore.decided(MAX_PERCENT, "confirmed", "rossko_cartypes", "Rossko lists this part as applicable to this vehicle.")
            case "web_override_rossko" =>
                return CompatScore.decided(MAX_PERCENT, "confirmed", "gemini_web_fitment",
                    gate.web.reason |> orDefault("Web sources list this original part for this vehicle."))
            case "both_reject" =>
                return CompatScore.decided(0, "rejected", "rossko_cartypes_and_web", gate.web.reason |>
                    orDefault("Neither Rossko's applicability table nor web sources list this part for ${label} (${fitment.reason})."))
            case _ where rosskoRejectedFitment(fitment) =>
                return CompatScore.decided(0, "rejected", "rossko_cartypes",
                    "Rossko's applicability table does not list this part for ${label} (${fitment.reason}).")
            case _ => println("[GeminiCompat] Rossko CarTypes could not decide (${fitment.reason}) — falling back to model opinion")
        }
    }
    if (!modelOpinion) {
        return CompatScore.skip("model_opinion_not_requested")
    }
    if (!geminiConfigured()) {
        return CompatScore.skip("not_configured")
    }
    let fitAsk = spawn { askForScore(buildPartCompatibilityPrompt(context, partName, oemCode, brand), deadline, client, "fit-check", oemCode) }
    let applications = askForScore(buildPartApplicationsPrompt(partName, oemCode, context), deadline, client, "applications", oemCode)
    let fit = fitAsk.get()
    let opinions = [fit, applications] |> filter { o: ?Opinion => o.isSome() } |> map { o: ?Opinion => o.getOrThrow() } |> collectArray
    if (opinions.isEmpty()) {
        return CompatScore.skip("no_usable_opinion")
    }
    if (opinions.size == 1) {
        return CompatScore.decided(opinions[0].percent, "inconclusive", "gemini_single_opinion", opinions[0].reason)
    }
    let first = fit.getOrThrow()
    let second = applications.getOrThrow()
    let threshold = minCompatPercent()
    let below = opinions |> filter { o: Opinion => o.percent < threshold } |> count
    let average = roundHalfUp(Float64(first.percent + second.percent) / 2.0)
    if (below != 0 && below != opinions.size) {
        return CompatScore.decided(average, "inconclusive", "gemini_disagreement",
            "Framings disagree: ${first.percent}% vs ${second.percent}%.")
    }
    let agreed = CompatScore.decided(average, if (below == opinions.size) { "likely_incompatible" } else { "likely_compatible" },
        "gemini_agreement", first.reason |> orDefault(second.reason))
    agreed.concern = first.concern
    agreed
}

func askForScore(prompt: String, deadline: MonoTime, client: GenAI, label: String, oemCode: String): ?Opinion {
    let request = GenRequest(prompt)
    request.temperature = 0.0
    request.deadline = deadline
    request.meta.put("stage", JsonString("oem_compat"))
    request.meta.put("oem", JsonString(oemCode))
    request.meta.put("label", JsonString(label))
    let response = try { client.generate(request) } catch (_: Exception) { return None }
    let parsed = try { extractJson(response.text) } catch (_: AiError) { return None }
    let percent = clampPercent(parsed.get("percent"))
    let outcome = JsonObject()
    outcome.put("percent", percent.map { p: Int64 => (JsonInt(p) as JsonValue).getOrThrow() } ?? JsonNull())
    outcome.put("reason", JsonString(jsonText(parsed, "reason").trimAscii()))
    noteOutcome(response, outcome)
    percent.map { value: Int64 => Opinion(value, jsonText(parsed, "reason").trimAscii(), jsonText(parsed, "concern").trimAscii()) }
}

func scoreAnalogBatch(context: CarContext, partName: String, originalOemCode: String, offers: Array<VendorOffer>,
    client: GenAI, deadline: MonoTime, scoreCache: ?AnalogScoreCache): AnalogScores {
    let unchanged = { why: String =>
        let result = AnalogScores()
        result.offers = ArrayList<VendorOffer>(offers)
        result.skipped = why
        result
    }
    let mode = compatMode()
    if (mode == "off") {
        return unchanged("mode_off")
    }
    if (!geminiConfigured()) {
        return unchanged("not_configured")
    }
    if (context.make == "" || context.model == "") {
        return unchanged("no_car_context")
    }
    if (offers.isEmpty()) {
        return unchanged("no_candidates")
    }
    if (let Some(jevScores) <- jevScoreAnalogs(context, partName, originalOemCode, offers)) {
        return applyAnalogScores(offers, jevScores, "jev", mode)
    }
    let known = scoreCache.map { cache: AnalogScoreCache => cache.read(offers) } ?? HashMap<Int64, (Int64, String)>()
    let askIndexes = (0..offers.size) |> filter { i: Int64 => !known.contains(i) } |> collectArray
    if (!known.isEmpty() && askIndexes.isEmpty()) {
        return applyAnalogScores(offers, known, "cache", mode)
    }
    let failOpen = { why: String => if (known.isEmpty()) { unchanged(why) } else { applyAnalogScores(offers, known, "cache", mode) } }
    let askOffers = askIndexes |> map { i: Int64 => offers[i] } |> collectArray
    let request = GenRequest(buildAnalogCompatibilityPrompt(context, partName, originalOemCode, askOffers))
    request.temperature = 0.0
    request.deadline = deadline
    request.meta.put("stage", JsonString("analog_compat"))
    request.meta.put("oem", JsonString(originalOemCode))
    let response = try { client.generate(request) } catch (_: Exception) { return failOpen("call_failed") }
    let parsed = try { extractJson(response.text) } catch (_: AiError) { return failOpen("unparseable") }
    let rows = match (parsed.get("results")) {
        case Some(list: JsonArray) => jsonObjects(list)
        case _ => return failOpen("no_results")
    }
    let fresh = HashMap<Int64, (Int64, String)>()
    for (row in rows) {
        let local = match (row.get("index")) {
            case Some(value: JsonInt) => value.getValue()
            case _ => continue
        }
        if (local < 0 || local >= askOffers.size) {
            continue
        }
        if (let Some(percent) <- clampPercent(row.get("percent"))) {
            fresh[askIndexes[local]] = (percent, jsonText(row, "reason").trimAscii())
        }
    }
    if (let Some(cache) <- scoreCache) {
        cache.write(fresh |> map { entry: (Int64, (Int64, String)) => (offers[entry[0]], entry[1]) } |> collectArray)
    }
    let scores = HashMap<Int64, (Int64, String)>(known)
    scores.add(all: fresh)
    applyAnalogScores(offers, scores, if (known.isEmpty()) { "gemini" } else { "gemini+cache" }, mode)
}

func applyAnalogScores(offers: Array<VendorOffer>, scores: HashMap<Int64, (Int64, String)>, source: String, mode: String): AnalogScores {
    let dropBelow = min(minAnalogCompatPercent(), CONFIDENT_REJECT_PERCENT)
    let result = AnalogScores()
    result.scores = scores
    result.scoredCount = scores.size
    result.source = source
    for (i in 0..offers.size) {
        match (scores.get(i)) {
            case Some((percent, _)) where percent < dropBelow && mode != "advisory" && !isCatalogConfirmedOffer(offers[i]) =>
                result.droppedCount++
            case _ => result.offers.add(offers[i])
        }
    }
    let grounded = offers |> filter { offer: VendorOffer => jsonTruthy((offer.compatibility as JsonObject)?.get("tier") ?? None) } |> count
    if (result.offers.isEmpty() && grounded == offers.size) {
        result.offers = ArrayList<VendorOffer>(offers)
        result.droppedCount = 0
        result.skipped = "all_rejected_on_confirmed_set"
        return result
    }
    result.applied = mode != "advisory"
    result
}

public class AnalogScoreCache {
    let prefix: ?String
    let db: Db

    public init(context: CarContext, oemCode: String, db: Db, vin!: String = "") {
        this.db = db
        let oem = normalizeArticle(oemCode)
        let validVin = normalizeVin(vin)
        let vehicle = validVin ?? context.cacheKey()
        let oneCar = validVin.isSome() || (context.make.trimAscii() != "" && context.model.trimAscii() != "" && context.year.isSome())
        prefix = if (oneCar && oem != "") { "analog-compat:v2:${vehicle}:${oem}" } else { None<String> }
    }

    func keyFor(offer: VendorOffer): ?String {
        let base = prefix ?? return None
        let brand = normalizeArticle(offer.brand)
        let article = normalizeArticle(offer.article)
        if (brand == "" || article == "") { None } else { "${base}:${brand}:${article}" }
    }

    public func read(offers: Array<VendorOffer>): HashMap<Int64, (Int64, String)> {
        let found = HashMap<Int64, (Int64, String)>()
        let keys = offers |> map { offer: VendorOffer => keyFor(offer) } |> collectArray
        let present = JsonArray(keys |> filterMap { key: ?String => key.map { k: String => (JsonString(k) as JsonValue).getOrThrow() } } |> collectArrayList)
        if (present.size() == 0) {
            return found
        }
        let stored = try {
            db.json("select coalesce(jsonb_object_agg(key, value), '{}')::text from ai_cache " +
                "where key in (select jsonb_array_elements_text($1::jsonb)) and expires_at > now()", [present.toString()]).asObject()
        } catch (e: PgError) {
            println("[AnalogScoreCache] read failed: ${e.message}")
            return found
        }
        for (i in 0..keys.size) {
            let entry = keys[i].flatMap { key: String => stored.get(key) }.flatMap { value: JsonValue => value as JsonObject } ?? continue
            match (entry.get("percent")) {
                case Some(percent: JsonInt) => found[i] = (percent.getValue(), jsonText(entry, "reason"))
                case _ => ()
            }
        }
        found
    }

    public func write(entries: Array<(VendorOffer, (Int64, String))>): Unit {
        for ((offer, (percent, reason)) in entries where percent >= CONFIDENT_REJECT_PERCENT) {
            if (let Some(key) <- keyFor(offer)) {
                writeAiCache(db, key, jsonObjectOf([("percent", JsonInt(percent)), ("reason", JsonString(reason))]),
                    ttlVariable: "ANALOG_VERDICT_CACHE_TTL_SECONDS")
            }
        }
    }
}

func analogLabel(offer: VendorOffer): String {
    let parts = [offer.brand, offer.article, offer.name] |> filter { part: String => part != "" } |> collectArray
    if (parts.isEmpty()) { "(unnamed)" } else { String.join(parts, delimiter: " | ") }
}

func englishVehicleBlock(context: CarContext): String {
    let lines = ArrayList<String>([
        "Make:   ${context.make |> orDefault("unknown")}",
        "Model:  ${context.model |> orDefault("unknown")}",
        "Year:   ${context.year.map { y: Int64 => y.toString() } ?? "unknown"}",
        "Engine: ${context.engine |> orDefault("unknown")}"])
    if (!context.specs.isEmpty()) {
        lines.add("Other:  ${String.join(context.specs, delimiter: "; ")}")
    }
    String.join(lines.toArray(), delimiter: "\n")
}

func percentFromEnv(name: String, fallback: Int64): Int64 {
    match (Int64.tryParse(getVariable(name) ?? "")) {
        case Some(value) where value >= 0 && value <= MAX_PERCENT => value
        case _ => fallback
    }
}

func clampPercent(value: ?JsonValue): ?Int64 {
    let number = match (value) {
        case Some(found: JsonInt) => Float64(found.getValue())
        case Some(found: JsonFloat) => found.getValue()
        case Some(found: JsonString) => Float64.tryParse(found.getValue().trimAscii()) ?? return None
        case _ => return None
    }
    if (number.isNaN() || number.isInf()) {
        return None
    }
    max(0, min(MAX_PERCENT, roundHalfUp(number)))
}

func roundHalfUp(value: Float64): Int64 {
    Int64(floor(value + 0.5))
}
