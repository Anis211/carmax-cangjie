package carmax_server.services

import std.collection.*
import std.sort.*
import std.time.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*
import carmax_server.vendors.*

const RESCUE_MIN_ANALOGS = 3
const RESCUE_MAX_LOOKUPS = 4
const STORED_CONTEXT_VERSION = 2
const IDENTITY_NAME_HASH_CHARS = 16
let PHASE10_BUDGET = Duration.second * 170
let ANALOG_SCORE_BUDGET = Duration.second * 150
let CROSS_LIST_TIER_ORDER = ["rossko", "carreta", "exist"]

public class OfferCheckResult {
    public var original = OriginalPart("", "", "", "")
    public var offers = ArrayList<VendorOffer>()
    public var mergedCount = 0
    public var compatibility = Compatibility()
    public var droppedForCompatibility = 0
    public var droppedOnEvidence = 0
    public var verifiedAnalogs = 0
    public var carContext: ?CarContext = None
}

public class IdentityOutcome {
    IdentityOutcome(public let kept: Array<VendorOffer>, public let applied: Bool, public let cachedCount: Int64) {}
}

public class OfferChecks {
    public OfferChecks(
        public let verifyAnalogs: (String, ?CarContext, String, ArrayList<AnalogCandidate>, String, String, ?PartQuery, String) -> Compatibility,
        public let identity: (String, Array<VendorOffer>, Bool, Bool) -> IdentityOutcome,
        public let compatScore: (Array<VendorOffer>, Bool) -> AnalogScores,
        public let lookupArticle: (String) -> JsonObject,
        public let fitmentGate: (String, String) -> FitmentGate
    ) {}

    public static func live(db: Db, task: ?TaskModel, client: GenAI, context: ?CarContext, vin: String, partName: String,
        oemCode: String, vinCatalogConfirmed: Bool): OfferChecks {
        let scoreCache = context.map { car: CarContext => AnalogScoreCache(car, oemCode, db, vin: vin) }
        OfferChecks({ oem: String, car: ?CarContext, carVin: String, candidates: ArrayList<AnalogCandidate>, nsi: String, oemSource: String,
            query: ?PartQuery, reference: String =>
            verifyGeminiAnalogs(db, oem, car, carVin, candidates, { code: String, analogs: ArrayList<AnalogCandidate>, until: MonoTime =>
                verifyCandidatesAgainstCrossLists(code, analogs, until, crossListTiers(db, nsi))
            }, { code: String, analogs: ArrayList<AnalogCandidate>, until: MonoTime =>
                reverseConfirmAgainstCrossLists(code, analogs, until, [("carreta", { c: String, d: MonoTime => carretaOffers(c, deadline: d) }),
                    ("exist", { c: String, d: MonoTime => existOffers(c, deadline: d) })])[0]
            }, client: client, deadline: MonoTime.now() + PHASE10_BUDGET, nsiPartId: nsi, oemSource: oemSource, positionQuery: query,
                identityReferenceName: reference)
        }, { reference: String, offers: Array<VendorOffer>, failOpen: Bool, fresh: Bool =>
            cachedOfferIdentity(db, task, reference, offers, failOpen, fresh)
        }, { offers: Array<VendorOffer>, fresh: Bool =>
            match (context) {
                case Some(car) => scoreAnalogsCompatibility(car, partName, oemCode, offers, client, deadline: MonoTime.now() + ANALOG_SCORE_BUDGET,
                    scoreCache: if (fresh) { None } else { scoreCache })
                case None =>
                    let skipped = AnalogScores()
                    skipped.offers = ArrayList<VendorOffer>(offers)
                    skipped.skipped = "no_car_context"
                    skipped
            }
        }, { article: String => searchRosskoArticle(db, article) }, { oem: String, guid: String =>
            let deadline = MonoTime.now() + PHASE10_BUDGET
            verifyOriginalPartFitment(oem, "closed", { =>
                verifyOemFitment(oem, context.flatMap { car: CarContext => clientCarFromContext(car) }, guid, deadline,
                    { cardGuid: String, until: MonoTime => rosskoProductCard(db, cardGuid, deadline: until) })
            }, { rossko: FitmentVerdict, until: MonoTime => verifyFitmentOnWeb(oem, partName, context, vin, rossko, until, client) },
                vinCatalogConfirmed: vinCatalogConfirmed)
        })
    }
}

func identityCacheKey(nameHash: String, offer: VendorOffer): ?String {
    let brand = normalizeArticle(offer.brand)
    let article = normalizeArticle(offer.article)
    if (brand == "" || article == "") { None } else { "analog-identity:v2:${nameHash}:${brand}:${article}" }
}

public func cachedOfferIdentity(db: Db, task: ?TaskModel, reference: String, offers: Array<VendorOffer>, failOpen: Bool, fresh: Bool):
    IdentityOutcome {
    let name = String.join(reference.trimAscii().toLower().split(" ", removeEmpty: true), delimiter: " ")
    let nameHash = if (name == "") { "" } else { sha256(name)[..IDENTITY_NAME_HASH_CHARS] }
    let known = HashMap<Int64, Bool>()
    if (!fresh && nameHash != "") {
        for (i in 0..offers.size) {
            if (let Some(key) <- identityCacheKey(nameHash, offers[i])) {
                if (let Some(hit) <- readAiCache(db, key)) {
                    match (jsonText(hit, "verdict")) {
                        case "keep" => known[i] = true
                        case "drop" => known[i] = false
                        case _ => ()
                    }
                }
            }
        }
    }
    let unknown = (0..offers.size) |> filter { i: Int64 => !known.contains(i) } |> collectArray
    var applied = !known.isEmpty()
    if (!unknown.isEmpty()) {
        let verdict = verifyPartIdentity(reference, unknown |> map { i: Int64 => IdentityCandidate(offers[i].brand, offers[i].name) } |> collectArray,
            { prompt: String =>
                let model = task ?? throw AiError(0, "no chat model is configured")
                model.ask("identity", prompt, 0, system: IDENTITY_SYSTEM, jsonObject: true)
            }, failOpenOnAllRejected: failOpen)
        let keptLocal = HashSet<Int64>(verdict.kept)
        for (j in 0..unknown.size) {
            known[unknown[j]] = keptLocal.contains(j)
        }
        if (verdict.applied) {
            applied = true
            if (nameHash != "") {
                for (j in 0..unknown.size where keptLocal.contains(j) || fresh) {
                    if (let Some(key) <- identityCacheKey(nameHash, offers[unknown[j]])) {
                        writeAiCache(db, key, jsonObjectOf([("verdict", JsonString(if (keptLocal.contains(j)) { "keep" } else { "drop" }))]))
                    }
                }
            }
        }
    }
    IdentityOutcome((0..offers.size) |> filter { i: Int64 => known.get(i) ?? true } |> map { i: Int64 => offers[i] } |> collectArray,
        applied, offers.size - unknown.size)
}

public func resolveIdentityReferenceName(catalogCandidate: ?JsonObject, originalOffer: ?OriginalPart, clientQuery: String): (String, String) {
    let candidate = catalogCandidate ?? JsonObject()
    for ((source, value) in [("catalog_part_name", jsonText(candidate, "goodsName")), ("catalog_part_name", jsonText(candidate, "name")),
        ("original_offer_name", originalOffer.map { o: OriginalPart => o.name } ?? "")]) {
        let name = value.trimAscii()
        if (name != "" && !looksLikeArticle(name)) {
            return (name, source)
        }
    }
    (clientQuery.trimAscii(), "client_query")
}

func offerRosskoGuid(selected: ?JsonObject, merged: MergedOffers, oem: String): String {
    let row = selected ?? JsonObject()
    let originalGuid = (merged.analogs.toArray() |> filter { offer: VendorOffer =>
        offer.isOriginal && normalizeArticle(offer.article) == normalizeArticle(oem) && offer.guid != ""
    } |> first)?.guid ?? ""
    let values = [jsonScalar(row.get("nsiPartId")), jsonScalar(row.get("id")), jsonScalar(row.get("guid")), originalGuid,
        merged.original.map { o: OriginalPart => o.guid } ?? ""]
    (values |> map { v: String => v.trimAscii() } |> filter { v: String => isNsiGuid(v) } |> first) ?? ""
}

func isNsiGuid(value: String): Bool {
    let upper = value.toAsciiUpper()
    upper.size > 3 && upper.startsWith("NSI") && (upper[3..].toRuneArray() |> all { r: Rune => r.isAsciiLetter() || r.isAsciiNumber() })
}

func clientKey(offer: VendorOffer): String {
    let article = offer.article.trimAscii().toLower()
    let brand = offer.brand.trimAscii().toLower()
    if (article != "" && brand != "") {
        "a:${article}|${brand}"
    } else if (article != "") {
        "a:${article}"
    } else if (brand != "" && offer.name != "") {
        "bn:${brand}|${offer.name.trimAscii().toLower()}"
    } else {
        "n:${offer.name.trimAscii().toLower()}"
    }
}

public func mergeForClient(offers: Iterable<VendorOffer>): ArrayList<VendorOffer> {
    let merged = HashMap<String, VendorOffer>()
    let order = ArrayList<String>()
    for (item in offers) {
        let key = clientKey(item)
        let longShatemName = item.source == "shatem" && item.name.toRuneArray().size > 10
        match (merged.get(key)) {
            case None =>
                let copy = copyOffer(item)
                copy.sources = ArrayList<String>([item.source])
                merged[key] = copy
                order.add(key)
            case Some(previous) =>
                if (longShatemName && (previous.name == "" || previous.name.toRuneArray().size < 15)) {
                    previous.name = item.name
                }
                if (previous.article == "") { previous.article = item.article }
                if (previous.brand == "") { previous.brand = item.brand }
                if (previous.guid == "") { previous.guid = item.guid }
                previous.isOriginal = previous.isOriginal || item.isOriginal
                previous.cached = previous.cached || item.cached
                absorb(previous, item)
                if (!previous.sources.contains(item.source)) {
                    previous.sources.add(item.source)
                }
        }
    }
    ArrayList<VendorOffer>(order |> map { key: String => merged[key] } |> collectArray)
}

func verifiedMatch(offer: VendorOffer, compatibility: Compatibility): ?AnalogCandidate {
    let brand = normalizeArticle(offer.brand)
    let article = normalizeArticle(offer.article)
    if (brand == "" || article == "" || compatibility.status != "verified") {
        return None
    }
    compatibility.kept |> filter { c: AnalogCandidate => normalizeArticle(c.brandName) == brand && normalizeArticle(c.partNumber) == article } |> first
}

let DATA_GAP_REASONS = ["analog_cross_lists_unavailable", "verification_unavailable", "catalog_unavailable"]

public func droppedOnEvidence(compatibility: Compatibility): Int64 {
    if (compatibility.status != "verified") {
        return 0
    }
    (compatibility.dropped.toArray() |> filter { entry: AnalogCandidate => !DATA_GAP_REASONS.contains(entry.dropReason ?? "") } |>
        collectArray).size
}

func confirmedByJson(candidate: AnalogCandidate): JsonValue {
    JsonArray(candidate.confirmedBy |> map { tier: String => (JsonString(tier) as JsonValue).getOrThrow() } |> collectArrayList)
}

public func filterOffersByCompatibility(offers: ArrayList<VendorOffer>, compatibility: Compatibility, originalOemCode: String):
    (ArrayList<VendorOffer>, Int64) {
    let canonical = normalizeArticle(if (compatibility.targetOem != "") { compatibility.targetOem } else { originalOemCode })
    let retained = ArrayList<VendorOffer>()
    var verified = 0
    for (offer in offers) {
        let copy = copyOffer(offer)
        if (canonical != "" && normalizeArticle(offer.article) == canonical) {
            copy.isOriginal = true
            copy.compatibility = jsonObjectOf([("status", JsonString("original"))])
            retained.add(copy)
            continue
        }
        let confirmed = verifiedMatch(offer, compatibility) ?? continue
        copy.isOriginal = false
        copy.pictures = ArrayList<String>(confirmed.images)
        if (confirmed.unverified) {
            copy.compatibility = jsonObjectOf([("status", JsonString("unverified")), ("tier", JsonNull()),
                ("guid", textOrNull(confirmed.guid)), ("reason", JsonString(nonEmpty(confirmed.verificationReason, "catalog_unavailable")))])
            retained.add(copy)
            continue
        }
        verified++
        copy.compatibility = jsonObjectOf([("status", JsonString("verified")), ("tier", textOrNull(confirmed.confirmedTier)),
            ("guid", textOrNull(confirmed.guid))])
        if (!confirmed.confirmedBy.isEmpty()) {
            (copy.compatibility as JsonObject)?.put("confirmedBy", confirmedByJson(confirmed))
        }
        retained.add(copy)
    }
    if (!retained.isEmpty()) {
        retained[0].storedCompatibility = storedCompatibilityJson(compatibility, originalOemCode)
    }
    (retained, verified)
}

func textOrNull(value: ?String): JsonValue {
    match (value) {
        case Some(text) where text != "" => JsonString(text)
        case _ => JsonNull()
    }
}

public func storedCompatibilityJson(compatibility: Compatibility, originalOemCode: String): JsonObject {
    let verified = compatibility.kept.toArray() |> filter { c: AnalogCandidate => normalizeArticle(c.brandName) != "" && normalizeArticle(c.partNumber) != "" } |>
        map { c: AnalogCandidate => (jsonObjectOf([("brandName", JsonString(c.brandName)), ("partNumber", JsonString(c.partNumber)),
            ("guid", textOrNull(c.guid)), ("confirmedTier", textOrNull(c.confirmedTier)), ("confirmedBy", confirmedByJson(c)),
            ("unverified", JsonBool(c.unverified)), ("verificationReason", JsonString(c.verificationReason)),
            ("images", JsonArray(c.images |> map { i: String => (JsonString(i) as JsonValue).getOrThrow() } |> collectArrayList))]) as JsonValue).getOrThrow() } |>
        collectArrayList
    let isVerified = compatibility.status == "verified"
    jsonObjectOf([("version", JsonInt(STORED_CONTEXT_VERSION)), ("status", JsonString(if (isVerified) { "verified" } else { "original_only" })),
        ("target", jsonObjectOf([("oemCode", JsonString(if (compatibility.targetOem != "") { compatibility.targetOem } else { originalOemCode.trimAscii() })),
            ("nsiPartId", JsonString(compatibility.targetNsi))])),
        ("verified", JsonArray(verified)), ("verifiedCount", JsonInt(verified.size)), ("droppedCount", JsonInt(compatibility.droppedCount)),
        ("reason", if (isVerified) { JsonNull() } else { JsonString(nonEmpty(compatibility.reason, "verification_unavailable")) })])
}

public func extractStoredCompatibility(offers: Iterable<VendorOffer>): ?Compatibility {
    for (offer in offers) {
        let stored = match (offer.storedCompatibility) {
            case found: JsonObject => found
            case _ => continue
        }
        let version = match (stored.get("version")) {
            case Some(n: JsonInt) => n.getValue()
            case _ => 0
        }
        let status = jsonText(stored, "status")
        if (version != STORED_CONTEXT_VERSION || (status != "verified" && status != "original_only")) {
            return None
        }
        let compatibility = Compatibility()
        compatibility.status = status
        compatibility.reason = jsonText(stored, "reason")
        if (let Some(target) <- (stored.get("target").flatMap { v: JsonValue => v as JsonObject })) {
            compatibility.targetOem = jsonText(target, "oemCode")
            compatibility.targetNsi = jsonText(target, "nsiPartId")
        }
        for (entry in jsonObjects(stored.get("verified"))) {
            let candidate = AnalogCandidate(jsonText(entry, "brandName"), jsonText(entry, "partNumber"),
                guid: nonBlankText(jsonText(entry, "guid")))
            candidate.confirmedTier = nonBlankText(jsonText(entry, "confirmedTier"))
            candidate.confirmedBy = ArrayList<String>(jsonStrings(entry.get("confirmedBy")))
            candidate.unverified = jsonTruthy(entry.get("unverified"))
            candidate.verificationReason = jsonText(entry, "verificationReason")
            if (let Some(list) <- (entry.get("images").flatMap { v: JsonValue => v as JsonArray })) {
                for (i in 0..list.size()) {
                    candidate.images.add(jsonScalar(list[i]))
                }
            }
            compatibility.kept.add(candidate)
        }
        return compatibility
    }
    None
}

public class RescuePair {
    RescuePair(public let brandName: String, public let partNumber: String, public let confirmedTier: String) {}
}

public func selectRescuePairs(crossLists: HashMap<String, Array<Offer>>, offers: Array<VendorOffer>, dropped: Array<AnalogCandidate>,
    originalOemCode: String, limit!: Int64 = RESCUE_MAX_LOOKUPS): Array<RescuePair> {
    if (crossLists.isEmpty() || limit <= 0) {
        return []
    }
    let original = normalizeArticle(originalOemCode)
    let pairKey = { brand: String, article: String => "${normalizeArticle(brand)}\u{0}${normalizeArticle(article)}" }
    let onOffer = HashSet<String>(offers |> map { o: VendorOffer => pairKey(o.brand, o.article) } |> collectArray)
    let contradictedBrands = HashSet<String>(dropped |> filter { d: AnalogCandidate =>
        d.crossListState == Some("brand_mismatch") || d.dropReason == Some("cross_list_brand_part_mismatch")
    } |> map { d: AnalogCandidate => normalizeArticle(d.brandName) } |> collectArray)
    let offeredBrands = HashSet<String>(offers |> map { o: VendorOffer => normalizeArticle(o.brand) } |> collectArray)
    let tiers = CROSS_LIST_TIER_ORDER.concat(crossLists.keys() |> filter { k: String => !CROSS_LIST_TIER_ORDER.contains(k) } |> collectArray) |>
        filter { tier: String => crossLists.contains(tier) } |> collectArray
    let seen = HashSet<String>()
    let ranked = ArrayList<(RescuePair, Int64)>()
    for (tier in tiers where tier != "rossko") {
        for (entry in crossLists[tier]) {
            let brand = normalizeArticle(entry.brand)
            let article = normalizeArticle(entry.partNumber)
            let key = pairKey(entry.brand, entry.partNumber)
            if (brand == "" || article == "" || article == original || onOffer.contains(key) || !seen.add(key)) {
                continue
            }
            if (tiers |> any { other: String => confirmAgainst(crossLists[other], entry.brand, entry.partNumber) == "brand_mismatch" }) {
                continue
            }
            let rank = if (contradictedBrands.contains(brand)) { 0 } else if (offeredBrands.contains(brand)) { 1 } else { 2 }
            ranked.add((RescuePair(entry.brand.trimAscii(), entry.partNumber.trimAscii(), tier), rank))
        }
    }
    sort(ranked, by: { a: (RescuePair, Int64), b: (RescuePair, Int64) => a[1].compare(b[1]) }, stable: true)
    ranked.toArray()[..min(ranked.size, limit)] |> map { r: (RescuePair, Int64) => r[0] } |> collectArray
}

func sideFilter(query: PartQuery, offers: Array<VendorOffer>): Array<VendorOffer> {
    offers |> filter { o: VendorOffer => !rejectsOppositeSide(query, o.name, JsonNull()) } |> collectArray
}

func directionFilter(query: PartQuery, offers: ArrayList<VendorOffer>): ArrayList<VendorOffer> {
    let analogs = offers.toArray() |> filter { o: VendorOffer => !o.isOriginal } |> collectArray
    let safe = sideFilter(query, analogs)
    let matched = safe |> filter { o: VendorOffer => matchesPartQuery(query, o.name, JsonNull()) } |> collectArray
    let kept = if (matched.isEmpty()) { safe } else { matched }
    ArrayList<VendorOffer>(offers.toArray() |> filter { o: VendorOffer => o.isOriginal || (kept |> any { k: VendorOffer => refEq(k, o) }) } |>
        collectArray)
}

func rejectsAll(applied: Bool, kept: Int64, candidates: Int64): Bool {
    candidates > 0 && applied && kept == 0
}

func applyModelChecks(checks: OfferChecks, reference: String, failOpen: Bool, offers: Array<VendorOffer>): Array<VendorOffer> {
    let candidates = offers |> filter { o: VendorOffer => !o.isOriginal } |> collectArray
    let identityRun = spawn { checks.identity(reference, candidates, failOpen, false) }
    var compat = checks.compatScore(candidates, false)
    var identity = identityRun.get()
    if (rejectsAll(identity.applied, identity.kept.size, candidates.size) && identity.cachedCount < candidates.size) {
        let again = checks.identity(reference, candidates, failOpen, true)
        if (!rejectsAll(again.applied, again.kept.size, candidates.size)) {
            identity = again
        }
    }
    if (rejectsAll(compat.applied, compat.offers.size, candidates.size) && compat.source != "cache") {
        let again = checks.compatScore(candidates, true)
        if (!rejectsAll(again.applied, again.offers.size, candidates.size)) {
            compat = again
        }
    }
    let identityKept = identity.kept
    let compatKept = if (compat.applied && compat.droppedCount > 0) { Some(compat.offers.toArray()) } else { None<Array<VendorOffer>> }
    let identityAllows = { o: VendorOffer => (identityKept |> any { k: VendorOffer => refEq(k, o) }) || isIndependentlyConfirmedOffer(o) }
    offers |> filter { o: VendorOffer =>
        o.isOriginal || (identityAllows(o) &&
            (compatKept.map { kept: Array<VendorOffer> => kept |> any { k: VendorOffer => refEq(k, o) } } ?? true))
    } |> collectArray
}

func rescueOffers(checks: OfferChecks, pairs: Array<RescuePair>): Array<VendorOffer> {
    let lookups = pairs |> map { pair: RescuePair => spawn {
        try {
            let mapped = mapRosskoOffers(checks.lookupArticle(pair.partNumber), pair.partNumber)
            mapped.analogs.toArray() |> filter { o: VendorOffer =>
                normalizeArticle(o.brand) == normalizeArticle(pair.brandName) && normalizeArticle(o.article) == normalizeArticle(pair.partNumber) &&
                    !o.stocks.isEmpty()
            } |> map { o: VendorOffer =>
                let rescued = copyOffer(o)
                rescued.isOriginal = false
                rescued.sources = ArrayList<String>(["rossko"])
                rescued.compatibility = jsonObjectOf([("status", JsonString("verified")), ("tier", JsonString(pair.confirmedTier)),
                    ("guid", textOrNull(nonBlankText(o.guid))), ("rescued", JsonBool(true))])
                rescued
            } |> collectArray
        } catch (e: Exception) {
            println("[Rescue] lookup failed for ${pair.partNumber}: ${e.message}")
            Array<VendorOffer>()
        }
    } } |> collectArray
    let found = ArrayList<VendorOffer>()
    for (lookup in lookups) {
        found.add(all: lookup.get())
    }
    found.toArray()
}

public func checkVendorOffers(checks: OfferChecks, merged: MergedOffers, resolution: OemResolution, partName: String, vin: String,
    intent: ?SearchIntent, savedOriginal!: ?OriginalPart = None, storedCompatibility!: ?Compatibility = None): OfferCheckResult {
    let result = OfferCheckResult()
    let oem = resolution.partNumber
    let guid = offerRosskoGuid(resolution.selected, merged, oem)
    let fitment = match (resolution.fallback) {
        case Some(_) where !merged.analogs.isEmpty() => Some(spawn { checks.fitmentGate(oem, guid) })
        case _ => None<Future<FitmentGate>>
    }
    let clientQuery = intent.map { i: SearchIntent => i.originalQuery } ?? partName
    let query = match (intent) {
        case Some(found) => PartQuery.fromIntent(found)
        case None => PartQuery.of(partName)
    }
    let (_, candidates) = selectPhase10OfferCandidates(merged.analogs, oem)
    let (verifyReference, verifySource) = resolveIdentityReferenceName(resolution.selected, merged.original, clientQuery)
    let oemSource = if (resolution.fallback.isSome()) { "gemini_fallback" } else { "rossko_catalog" }
    result.compatibility = match (storedCompatibility) {
        case Some(stored) =>
            println("[PHASE10][chat] Reusing stored policy=${stored.status}")
            stored
        case None => try {
            checks.verifyAnalogs(oem, resolution.carContext, vin, candidates, guid, oemSource, Some(query),
                if (verifySource == "client_query") { "" } else { verifyReference })
        } catch (e: Exception) {
            println("[PHASE10][chat] Unavailable reason=${e.message}")
            createOriginalOnlyCompatibility(oem, e.message)
        }
    }
    let compatibility = result.compatibility
    let base = merged.original ?? savedOriginal ?? OriginalPart(partName, "", "", oem)
    result.original = if (compatibility.status == "verified") {
        OriginalPart(base.name, base.brand, nonEmpty(compatibility.targetNsi, base.guid), compatibility.targetOem)
    } else {
        base
    }
    let mergedOffers = mergeForClient(merged.analogs)
    result.mergedCount = mergedOffers.size
    let (retained, verified) = filterOffersByCompatibility(mergedOffers, compatibility, oem)
    result.verifiedAnalogs = verified
    result.droppedForCompatibility = max(0, mergedOffers.size - retained.size)
    result.droppedOnEvidence = droppedOnEvidence(compatibility)
    let directed = directionFilter(query, retained)
    let failOpen = verifySource == "client_query"
    var analogs = ArrayList<VendorOffer>(applyModelChecks(checks, verifyReference, failOpen, directed.toArray()))
    let confirmedAnalogs = (analogs.toArray() |> filter { o: VendorOffer => !o.isOriginal } |> collectArray).size
    if (confirmedAnalogs < RESCUE_MIN_ANALOGS && !compatibility.crossLists.isEmpty()) {
        let pairs = selectRescuePairs(compatibility.crossLists, mergedOffers.toArray(), compatibility.dropped.toArray(), oem)
        if (!pairs.isEmpty()) {
            let rescued = sideFilter(query, rescueOffers(checks, pairs))
            let kept = if (rescued.isEmpty()) { Array<VendorOffer>() } else { applyModelChecks(checks, verifyReference, failOpen, rescued) }
            analogs.add(all: kept)
            println("[Rescue] ${pairs.size} pair(s) looked up, ${kept.size} offer(s) added")
        }
    }
    if (let Some(_) <- resolution.fallback) {
        if (mergedOffers.isEmpty()) {
            println("[GeminiOEM] gate 1/2 FAIL — no supplier carries ${oem}; it is not sellable")
            throw PartSearchError("no_part_found")
        }
        let gate = fitment.map { f: Future<FitmentGate> => f.get() } ?? throw PartSearchError("oem_fitment_unverified")
        if (!gate.applicable) {
            println("[GeminiOEM] gate 2/2 FAIL (rossko=${gate.rossko.reason}, decision=${gate.decision})")
            throw PartSearchError("oem_fitment_unverified")
        }
        println("[GeminiOEM] gate 2/2 PASS (decision=${gate.decision}) — accepted ${oem}")
        for (offer in analogs) {
            offer.compatibilityCaution = true
        }
    }
    result.offers = analogs
    result
}
