package carmax_server.parts

import std.collection.*
import std.convert.*
import std.env.*
import std.sort.*
import std.sync.*
import std.time.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.storage.*
import carmax_server.util.*
import carmax_server.vendors.*

const DEFAULT_MAX_ANALOGS = 8
const MAX_BRANDS_PER_SEARCH = 8
const MIN_ARTICLE_PREFIX = 5
let DEFAULT_ANALOG_DEADLINE = Duration.minute
let CONTRADICTION_REASONS = ["cross_list_brand_part_mismatch", "invalid_brand_or_part_number"]

public class GuardVerdict {
    public GuardVerdict(public let outcome: String, public let article!: String = "", public let second!: String = "",
        public let reason!: String = "") {}

    public func toJson(): JsonObject {
        let json = JsonObject()
        json.put("outcome", JsonString(outcome))
        for ((key, value) in [("article", article), ("second", second), ("reason", reason)] where value != "") {
            json.put(key, JsonString(value))
        }
        json
    }

    public static func fromJson(json: JsonObject): GuardVerdict {
        GuardVerdict(jsonText(json, "outcome"), article: jsonText(json, "article"), second: jsonText(json, "second"),
            reason: jsonText(json, "reason"))
    }
}

public class Compatibility {
    public var status = "original_only"
    public var targetOem = ""
    public var targetNsi = ""
    public var imageUrl = ""
    public var kept = ArrayList<AnalogCandidate>()
    public var dropped = ArrayList<AnalogCandidate>()
    public var unverifiedCount = 0
    public var contradictedCount = 0
    public var reason = ""
    public var oemSource = ""
    public var clientCar: ?ClientCar = None
    public var crossLists = HashMap<String, Array<Offer>>()
    public var guard = HashMap<String, GuardVerdict>()

    public prop verifiedCount: Int64 {
        get() { kept.size - unverifiedCount }
    }

    public prop droppedCount: Int64 {
        get() { dropped.size }
    }
}

public type CrossCheck = (String, ArrayList<AnalogCandidate>, MonoTime) -> CrossListResult
public type ReverseCheck = (String, ArrayList<AnalogCandidate>, MonoTime) -> ArrayList<AnalogCandidate>

class BrandAnswer {
    BrandAnswer(let article: String, let grounded: Bool, let skipped!: String = "") {}
}

public func createOriginalOnlyCompatibility(originalOemCode: String, reason: String): Compatibility {
    let compatibility = Compatibility()
    compatibility.targetOem = originalOemCode.trimAscii()
    compatibility.reason = reason |> orDefault("verification_unavailable")
    compatibility
}

public func selectPhase10OfferCandidates(offers: Iterable<VendorOffer>, originalOemCode: String): (String, ArrayList<AnalogCandidate>) {
    let original = normalizeArticle(originalOemCode)
    let analogs = ArrayList<VendorOffer>()
    for (offer in offers where normalizeArticle(offer.article) != original) {
        analogs.add(offer)
    }
    let rossko = analogs.toArray() |> filter { offer: VendorOffer => offer.source == "rossko" } |> collectArray
    let secondary = analogs.toArray() |> filter { offer: VendorOffer => offer.source != "rossko" } |> collectArray
    let seen = HashSet<String>()
    let candidates = ArrayList<AnalogCandidate>()
    for (offer in rossko.concat(secondary)) {
        let candidate = AnalogCandidate(offer.brand.trimAscii(), offer.article.trimAscii(),
            guid: if (offer.guid.trimAscii() == "") { None } else { offer.guid })
        candidate.name = offer.name.trimAscii()
        candidate.images = ArrayList<String>(offer.pictures.toArray() |> filter { p: String => p.trimAscii() != "" } |> collectArray)
        candidate.sourceVendor = if (offer.source != "") { offer.source } else if (!offer.sources.isEmpty()) {
            String.join(offer.sources.toArray(), delimiter: ",")
        } else {
            "unknown"
        }
        if (seen.add("${normalizeArticle(candidate.brandName)}\u{0}${normalizeArticle(candidate.partNumber)}")) {
            candidates.add(candidate)
        }
    }
    let source = if (secondary.isEmpty()) { "rossko" } else if (rossko.isEmpty()) { "secondary_vendors" } else { "all_vendors" }
    (source, candidates)
}

public func crossListTiers(db: Db, nsiPartId: String): Array<(String, CrossSearch)> {
    let aggregators: Array<(String, CrossSearch)> = [
        ("carreta", { code: String, until: MonoTime => carretaOffers(code, deadline: until) }),
        ("exist", { code: String, until: MonoTime => existOffers(code, deadline: until) })]
    if (normalizeArticle(nsiPartId) == "") {
        return aggregators
    }
    [("rossko", { _: String, until: MonoTime => searchRosskoCrossOffers(db, nsiPartId, until) })].concat(aggregators)
}

func pairsTheGuardNeeds(entries: Array<AnalogCandidate>, positionQuery: ?PartQuery, referenceName: String):
    Array<AnalogCandidate> {
    let sided = match (positionQuery) {
        case Some(query) => entries |> filter { e: AnalogCandidate => !rejectsOppositeSide(query, e.name, e.features) } |>
            collectArray
        case None => entries
    }
    let keep = jevAnalogIdentity(referenceName, sided |> map { e: AnalogCandidate => e.name } |> collectArray,
        scope: "guard-identity") ?? return sided
    if (keep.isEmpty()) {
        return sided
    }
    let guarded = keep |> map { i: Int64 => sided[i] } |> collectArray
    if (guarded.size < entries.size) {
        println("[GeminiAnalog] stage 3: ${entries.size - guarded.size} unresolved pair(s) left to the later side/identity " +
            "checks, not the guard")
    }
    guarded
}

public func verifyGeminiAnalogs(db: Db, originalOemCode: String, carContext: ?CarContext, vin: String,
    analogCandidates: ArrayList<AnalogCandidate>, crossCheck: CrossCheck, reverseCheck: ReverseCheck,
    client!: ?GenAI = None, deadline!: ?MonoTime = None, cache!: Bool = true, nsiPartId!: String = "",
    oemSource!: String = "gemini_fallback", guardAllBrands!: Bool = false, guardConfirmed!: Bool = false,
    positionQuery!: ?PartQuery = None, identityReferenceName!: String = ""): Compatibility {
    let oem = originalOemCode.trimAscii()
    let clientCar = carContext.map { context: CarContext => ClientCar(context.make, context.model, context.year ?? 0) }
    let originalOnly = { reason: String =>
        let result = createOriginalOnlyCompatibility(oem, reason)
        result.clientCar = clientCar
        result
    }
    if (oem == "") {
        return originalOnly("gemini_original_oem_missing")
    }
    let descriptor = carContext?.descriptor ?? ""
    let geminiAvailable = geminiConfigured() && descriptor != ""
    let candidates = analogCandidates.toArray() |> filter { c: AnalogCandidate =>
        normalizeArticle(c.brandName) != "" && normalizeArticle(c.partNumber) != ""
    } |> collectArray
    if (candidates.isEmpty()) {
        return originalOnly("gemini_no_analog_candidates")
    }
    let until = deadline ?? MonoTime.now() + DEFAULT_ANALOG_DEADLINE
    let kept = ArrayList<AnalogCandidate>()
    let dropped = ArrayList<AnalogCandidate>()
    var unresolved = ArrayList<AnalogCandidate>(candidates)
    let unavailablePairs = HashSet<String>()
    var crossLists = HashMap<String, Array<Offer>>()
    try {
        let crossList = crossCheck(oem, ArrayList<AnalogCandidate>(candidates), until)
        crossLists = crossList.crossLists
        for (entry in crossList.kept) {
            kept.add(entry.confirmed(entry.confirmedTier ?? "cross_list"))
        }
        let confirmedKeys = HashSet<String>(kept |> map { e: AnalogCandidate => pairKey(e.brandName, e.partNumber) } |> collectArray)
        let droppedByKey = HashMap<String, AnalogCandidate>()
        for (entry in crossList.dropped) {
            droppedByKey[pairKey(entry.brandName, entry.partNumber)] = entry
        }
        unresolved = ArrayList<AnalogCandidate>()
        for (candidate in candidates where !confirmedKeys.contains(pairKey(candidate.brandName, candidate.partNumber))) {
            let entry = droppedByKey.get(pairKey(candidate.brandName, candidate.partNumber))
            match (entry.flatMap { e: AnalogCandidate => e.crossListState } ?? "absent") {
                case "brand_mismatch" =>
                    let refuted = candidate.dropped("cross_list_brand_part_mismatch")
                    refuted.contradictedBy = entry.flatMap { e: AnalogCandidate => e.contradictedBy }
                    refuted.contradictions = entry.map { e: AnalogCandidate => e.contradictions } ?? ArrayList<String>()
                    dropped.add(refuted)
                case "invalid" => dropped.add(candidate.dropped("invalid_brand_or_part_number"))
                case state =>
                    if (state == "unavailable") {
                        unavailablePairs.add(pairKey(candidate.brandName, candidate.partNumber))
                    }
                    let open = candidate.copy()
                    open.contradictions = entry.map { e: AnalogCandidate => e.contradictions } ?? ArrayList<String>()
                    unresolved.add(open)
            }
        }
    } catch (e: Exception) {
        println("[GeminiAnalog] stage 1 cross lists unavailable (${e.message}) — every candidate stays unresolved")
        unresolved = ArrayList<AnalogCandidate>(candidates)
        for (candidate in candidates) {
            unavailablePairs.add(pairKey(candidate.brandName, candidate.partNumber))
        }
    }
    let unavailable = { candidate: AnalogCandidate => unavailablePairs.contains(pairKey(candidate.brandName, candidate.partNumber)) }
    let guardRank = { candidate: AnalogCandidate =>
        (if (unavailable(candidate)) { 2 } else { 0 }) + (if (candidate.contradictions.isEmpty()) { 0 } else { 1 })
    }
    let guardedUnresolved = if (guardAllBrands) {
        unresolved.toArray()
    } else {
        pairsTheGuardNeeds(unresolved.toArray(), positionQuery, identityReferenceName)
    }
    sort(guardedUnresolved, by: { a: AnalogCandidate, b: AnalogCandidate => guardRank(a).compare(guardRank(b)) }, stable: true)
    let pending = unresolved
    let reverseRun = spawn {
        if (pending.isEmpty() || !flagOn("ANALOG_REVERSE_CROSSLIST")) {
            ArrayList<AnalogCandidate>()
        } else {
            try { reverseCheck(oem, pending, until) } catch (_: Exception) { ArrayList<AnalogCandidate>() }
        }
    }
    let verdicts = if (geminiAvailable) {
        let advisory = if (guardConfirmed) { kept.toArray() } else { Array<AnalogCandidate>() }
        guardBrands(db, oem, carContext.getOrThrow(), vin, guardedUnresolved.concat(advisory), client ?? genaiClient(), until, cache,
            guardAllBrands)
    } else {
        HashMap<String, GuardVerdict>()
    }
    let reversed = reverseRun.get()
    let reverseByKey = HashMap<String, AnalogCandidate>()
    for (entry in reversed) {
        reverseByKey[pairKey(entry.brandName, entry.partNumber)] = entry
    }
    for (candidate in unresolved) {
        if (let Some(confirmed) <- reverseByKey.get(pairKey(candidate.brandName, candidate.partNumber))) {
            let tier = confirmed.confirmedTier ?? "cross_list_reverse"
            let reverseConfirmed = confirmed.confirmed(tier)
            reverseConfirmed.confirmedBy = ArrayList<String>([tier])
            kept.add(reverseConfirmed)
            continue
        }
        match (verdicts.get(normalizeArticle(candidate.brandName))) {
            case Some(verdict) where verdict.outcome == "confirmed_grounded" &&
                normalizeArticle(verdict.article) == normalizeArticle(candidate.partNumber) =>
                let grounded = candidate.confirmed("gemini_web_grounded")
                grounded.geminiConfirmed = true
                kept.add(grounded)
            case _ where unavailable(candidate) =>
                let unchecked = candidate.copy()
                unchecked.unverified = true
                unchecked.verificationReason = "catalog_unavailable"
                kept.add(unchecked)
            case _ => dropped.add(candidate.dropped("brand_and_part_number_not_found"))
        }
    }
    let result = Compatibility()
    result.status = "verified"
    result.targetOem = oem
    result.targetNsi = nsiPartId.trimAscii()
    result.clientCar = clientCar
    result.kept = kept
    result.dropped = dropped
    result.unverifiedCount = (kept.toArray() |> filter { e: AnalogCandidate => e.unverified } |> collectArray).size
    result.contradictedCount = dropped.toArray() |> filter { e: AnalogCandidate => CONTRADICTION_REASONS.contains(e.dropReason ?? "") } |> count
    result.oemSource = oemSource
    result.crossLists = crossLists
    result.guard = verdicts
    println("[GeminiAnalog] RESULT kept=${kept.size} dropped=${dropped.size} (${result.contradictedCount} contradicted)")
    result
}

public func analogVerdictVehicleKey(vin: String, context: CarContext): String {
    if (let Some(valid) <- normalizeVin(vin)) {
        return valid
    }
    let key = context.cacheKey()
    if (key.replace("|", "").trimAscii() == "") { "" } else { key }
}

func guardBrands(db: Db, oem: String, context: CarContext, vin: String, entries: Array<AnalogCandidate>, client: GenAI,
    deadline: MonoTime, cache: Bool, allBrands: Bool): HashMap<String, GuardVerdict> {
    let order = ArrayList<String>()
    let names = HashMap<String, String>()
    let articles = HashMap<String, HashSet<String>>()
    for (entry in entries) {
        let key = normalizeArticle(entry.brandName)
        if (!names.contains(key)) {
            order.add(key)
            names[key] = entry.brandName
            articles[key] = HashSet<String>()
        }
        articles[key].add(normalizeArticle(entry.partNumber))
    }
    let brands = if (allBrands) { order.toArray() } else { order.toArray()[..min(order.size, maxAnalogs())] }
    let verdicts = HashMap<String, GuardVerdict>()
    let vehicle = analogVerdictVehicleKey(vin, context)
    let verdictKey: (String) -> String = { key: String =>
        let sorted = articles[key].toArray()
        sort(sorted)
        "gemini:analog-verdict:v2:${vehicle}:${normalizeArticle(oem)}:${key}:${String.join(sorted, delimiter: ",")}"
    }
    let firstAsks = ArrayList<String>()
    let firsts = HashMap<String, BrandAnswer>()
    for (key in brands) {
        if (cache) {
            if (let Some(hit) <- (if (vehicle == "") { None<JsonObject> } else { readAiCache(db, verdictKey(key)) })) {
                if (jsonText(hit, "outcome") == "confirmed_grounded") {
                    verdicts[key] = GuardVerdict.fromJson(hit)
                    continue
                }
            }
            if (let Some(hit) <- readAiCache(db, "gemini:analog:${normalizeArticle(oem)}:${key}")) {
                if (jsonText(hit, "article") != "") {
                    firsts[key] = BrandAnswer(jsonText(hit, "article"), jsonTruthy(hit.get("grounded")))
                    continue
                }
            }
        }
        firstAsks.add(key)
    }
    for ((key, answer) in askBrands(oem, context, vin, firstAsks.toArray(), names, client, deadline, 1)) {
        firsts[key] = answer
        if (cache && answer.article != "") {
            let stored = JsonObject()
            stored.put("brand", JsonString(names[key]))
            stored.put("article", JsonString(answer.article))
            stored.put("grounded", JsonBool(answer.grounded))
            writeAiCache(db, "gemini:analog:${normalizeArticle(oem)}:${key}", stored)
        }
    }
    let secondAsks = ArrayList<String>()
    for ((key, first) in firsts) {
        if (first.skipped != "") {
            verdicts[key] = GuardVerdict("skipped", reason: first.skipped)
        } else if (first.article == "") {
            verdicts[key] = GuardVerdict("no_article")
        } else if (articles[key].contains(normalizeArticle(first.article))) {
            verdicts[key] = GuardVerdict(if (first.grounded) { "confirmed_grounded" } else { "agrees_ungrounded" }, article: first.article)
        } else if (articles[key] |> any { vendor: String => sameArticle(vendor, first.article) }) {
            verdicts[key] = GuardVerdict("agrees_variant", article: first.article)
        } else {
            secondAsks.add(key)
        }
    }
    for ((key, second) in askBrands(oem, context, vin, secondAsks.toArray(), names, client, deadline, 2)) {
        let first = firsts[key].article
        verdicts[key] = if (second.article != "" && sameArticle(second.article, first)) {
            GuardVerdict("vetoed", article: first)
        } else {
            GuardVerdict("unstable", article: first, second: second.article |> orDefault(second.skipped))
        }
    }
    if (cache) {
        for ((key, verdict) in verdicts where vehicle != "" && verdict.outcome == "confirmed_grounded" && firsts.contains(key)) {
            writeAiCache(db, verdictKey(key), verdict.toJson())
        }
    }
    verdicts
}

func askBrands(oem: String, context: CarContext, vin: String, keys: Array<String>, names: HashMap<String, String>,
    client: GenAI, deadline: MonoTime, attempt: Int64): HashMap<String, BrandAnswer> {
    let answers = HashMap<String, BrandAnswer>()
    let lock = Mutex()
    let chunks = ArrayList<Array<String>>()
    var start = 0
    while (start < keys.size) {
        chunks.add(keys[start..min(start + MAX_BRANDS_PER_SEARCH, keys.size)])
        start += MAX_BRANDS_PER_SEARCH
    }
    let running = chunks |> map { chunk: Array<String> =>
        spawn {
            let found = lookupAnalogArticles(oem, context, vin, chunk |> map { key: String => names[key] } |> collectArray,
                client, deadline, attempt)
            synchronized(lock) {
                for (i in 0..chunk.size) {
                    answers[chunk[i]] = found[i]
                }
            }
        }
    } |> collectArray
    for (task in running) {
        task.get()
    }
    answers
}

func lookupAnalogArticles(oem: String, context: CarContext, vin: String, brandNames: Array<String>, client: GenAI,
    deadline: MonoTime, attempt: Int64): Array<BrandAnswer> {
    let all = { skipped: String => brandNames |> map { _: String => BrandAnswer("", false, skipped: skipped) } |> collectArray }
    if (MonoTime.now() >= deadline) {
        return all("no_budget")
    }
    let request = GenRequest(buildAnalogPrompt(context.descriptor, vin, brandNames, oem))
    request.temperature = 0.0
    request.googleSearch = true
    request.deadline = deadline
    request.meta.put("stage", JsonString("analog_guard"))
    request.meta.put("brand", JsonString(String.join(brandNames, delimiter: ", ")))
    request.meta.put("oem", JsonString(oem))
    request.meta.put("attempt", JsonInt(attempt))
    let response = try { client.generate(request) } catch (_: Exception) { return all("call_failed") }
    let parsed = try { JsonValue.fromStr(extractJson(response.text).toString()) } catch (_: AiError) {
        try { JsonValue.fromStr(response.text.trimAscii()) } catch (_: Exception) {
            noteOutcome(response, jsonObjectOf([("skipped", JsonString("unparseable"))]))
            return all("unparseable")
        }
    }
    let entries = match (parsed) {
        case object: JsonObject where object.get("articles").flatMap { v: JsonValue => v as JsonArray }.isSome() => jsonObjects(object.get("articles"))
        case list: JsonArray => jsonObjects(Some(list))
        case object: JsonObject where object.containsKey("article") => ArrayList<JsonObject>([object])
        case _ =>
            noteOutcome(response, jsonObjectOf([("skipped", JsonString("unparseable"))]))
            return all("unparseable")
    }
    let grounded = response.grounded
    noteOutcome(response, jsonObjectOf([("articles", JsonArray(entries |> map { e: JsonObject => (e as JsonValue).getOrThrow() } |> collectArrayList)),
        ("grounded", JsonBool(grounded))]))
    brandNames |> map { brandName: String =>
        let entry = match (entries |> filter { item: JsonObject => normalizeBrand(jsonScalar(item.get("brand"))) == normalizeBrand(brandName) } |> first) {
            case Some(found) => Some(found)
            case None where brandNames.size == 1 && entries.size == 1 => Some(entries[0])
            case None => None<JsonObject>
        }
        let article = entry.map { e: JsonObject => jsonScalar(e.get("article")) } ?? ""
        if (normalizeArticle(article) == "") { BrandAnswer("", grounded) } else { BrandAnswer(article, grounded) }
    } |> collectArray
}

func buildAnalogPrompt(descriptor: String, vin: String, brandNames: Array<String>, oem: String): String {
    let brands = String.join(brandNames, delimiter: ", ")
    """
You are an automotive parts cross-reference specialist.
You MUST use Google Search before answering. Do NOT answer from memory.
REQUEST:
${descriptor} VIN номер: ${vin |> orDefault("не указан")} найди аналоги ${brands} по OEM номеру ${oem}
TASK:
For EACH aftermarket brand listed (${brands}), find the part number that brand
uses for the part whose original OEM number is "${oem}" on the
vehicle above.
1. Search cross-reference databases, the brands' own catalogs, and major parts
   distributors. Search in Russian and English.
2. Return each article EXACTLY as the brand prints it, including any letters and
   separators. Do not reformat it.
3. Return ONE article per brand. If a brand publishes no cross-reference for
   this OEM, or you cannot verify one, return an empty "article" for it.
4. Do NOT invent or pattern-match an article number. An empty answer is correct
   and useful; a guessed one puts the wrong part in a customer's order.
Return STRICT JSON only, no markdown and no code fences, one entry per brand:
{ "articles": [ { "brand": "", "article": "", "reason": "" } ] }
"""
}

func sameArticle(left: String, right: String): Bool {
    let a = normalizeArticle(left)
    let b = normalizeArticle(right)
    if (a == "" || b == "") {
        return false
    }
    if (a == b) {
        return true
    }
    let (short, long) = if (a.size <= b.size) { (a, b) } else { (b, a) }
    short.size >= MIN_ARTICLE_PREFIX && long.startsWith(short)
}

func pairKey(brand: String, article: String): String {
    "${normalizeArticle(brand)}\u{0}${normalizeArticle(article)}"
}

func maxAnalogs(): Int64 {
    match (Int64.tryParse(getVariable("GEMINI_ANALOG_MAX") ?? "")) {
        case Some(value) where value > 0 => value
        case _ => DEFAULT_MAX_ANALOGS
    }
}

func flagOn(name: String): Bool {
    !["off", "0", "false", "no"].contains((getVariable(name) ?? "on").toAsciiLower())
}
