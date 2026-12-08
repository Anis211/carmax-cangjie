package carmax_server.parts

import std.collection.*
import std.convert.*
import std.sync.*
import std.time.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.storage.*
import carmax_server.util.*
import carmax_server.vendors.*

public const MAX_ANALOG_CANDIDATES = 4000
public const MAX_TIER3_FETCHES = 200
public const PRODUCTCARD_FETCH_CONCURRENCY = 4
public const MAX_REVERSE_LOOKUPS = 8
public const MIN_VEHICLE_YEAR = 1950
public const MAX_VEHICLE_YEAR = 2100
let REVERSE_MIN_BUDGET = Duration.second * 20
const MAX_REVERSE_CONCURRENCY = 4
let CANDIDATE_BUCKETS = ["crosses", "includedInAggregates", "allCrosses"]
let CARTYPES_FAILURE_PRECEDENCE = ["malformed_date", "abbreviated_evidence", "year_out_of_range", "model_not_found",
    "make_not_found"]
const MIN_ENGINE_CODE = 3
const PREFIX_ENGINE_CODE = 4
const MAX_IMAGE_URL = 2048

public class AnalogCandidate {
    public var guid: ?String = None
    public var brandName = ""
    public var partNumber = ""
    public var sourceBuckets = ArrayList<String>()
    public var inBrandList = false
    public var confirmedTier: ?String = None
    public var confirmedBy = ArrayList<String>()
    public var listedBy = ArrayList<String>()
    public var contradictedBy: ?String = None
    public var crossListState: ?String = None
    public var tier: ?String = None
    public var dropReason: ?String = None
    public var images = ArrayList<String>()
    public var cardBrand = ""
    public var cardPartNumber = ""
    public var cardPartName = ""
    public var cardGuid = ""
    public var productCard: ?JsonObject = None
    public var productCardFailure: ?String = None
    public var name = ""
    public var features: JsonValue = JsonNull()
    public var sourceVendor = ""
    public var geminiArticle = ""
    public var geminiConfirmed = false
    public var variantBy = ArrayList<String>()
    public var contradictions = ArrayList<String>()
    public var unverified = false
    public var verificationReason = ""

    public init() {}

    public init(brandName: String, partNumber: String, guid!: ?String = None) {
        this.brandName = brandName
        this.partNumber = partNumber
        this.guid = guid
    }

    public func copy(): AnalogCandidate {
        let other = AnalogCandidate(brandName, partNumber, guid: guid)
        other.sourceBuckets = ArrayList<String>(sourceBuckets)
        other.inBrandList = inBrandList
        other.confirmedTier = confirmedTier
        other.confirmedBy = ArrayList<String>(confirmedBy)
        other.listedBy = ArrayList<String>(listedBy)
        other.contradictedBy = contradictedBy
        other.crossListState = crossListState
        other.tier = tier
        other.dropReason = dropReason
        other.images = ArrayList<String>(images)
        other.cardBrand = cardBrand
        other.cardPartNumber = cardPartNumber
        other.cardPartName = cardPartName
        other.cardGuid = cardGuid
        other.productCard = productCard
        other.productCardFailure = productCardFailure
        other.name = name
        other.features = features
        other.sourceVendor = sourceVendor
        other.geminiArticle = geminiArticle
        other.geminiConfirmed = geminiConfirmed
        other.variantBy = ArrayList<String>(variantBy)
        other.contradictions = ArrayList<String>(contradictions)
        other.unverified = unverified
        other.verificationReason = verificationReason
        other
    }

    public func confirmed(byTier: String): AnalogCandidate {
        let other = copy()
        other.confirmedTier = byTier
        other
    }

    public func dropped(reason: String, inTier!: ?String = None): AnalogCandidate {
        let other = copy()
        other.dropReason = reason
        if (inTier.isSome()) {
            other.tier = inTier
        }
        other
    }

    public func toJson(): JsonObject {
        let result = JsonObject()
        result.put("guid", guid.map { value: String => (JsonString(value) as JsonValue).getOrThrow() } ?? JsonNull())
        result.put("brandName", JsonString(brandName))
        result.put("partNumber", JsonString(partNumber))
        result.put("sourceBuckets", JsonArray(sourceBuckets |> map { bucket: String => (JsonString(bucket) as JsonValue).getOrThrow() } |> collectArrayList))
        for ((key, value) in [("confirmedTier", confirmedTier), ("tier", tier), ("dropReason", dropReason)]) {
            if (let Some(text) <- value) {
                result.put(key, JsonString(text))
            }
        }
        result
    }
}

public struct ClientCar {
    public ClientCar(public let make: String, public let model: String, public let year: Int64,
        public let engine!: String = "") {}
}

public struct CarTypesMatch {
    CarTypesMatch(public let matched: Bool, public let reason: String, public let yearMatched!: Bool = false,
        public let engineChecked!: Bool = false, public let engineMatched!: ?Bool = None,
        public let engineListed!: Array<String> = []) {}
}

public class CrossListResult {
    CrossListResult(public let kept: ArrayList<AnalogCandidate>, public let dropped: ArrayList<AnalogCandidate>,
        public let availableSources: ArrayList<String>, public let crossLists: HashMap<String, Array<Offer>>) {}
}

public class VerificationResult {
    VerificationResult(public let kept: ArrayList<AnalogCandidate>, public let dropped: ArrayList<AnalogCandidate>) {}
}

public type CrossSearch = (String, MonoTime) -> Array<Offer>
public type CardFetch = (String, MonoTime) -> JsonObject

public func flattenAnalogCandidates(crosses: JsonObject): ArrayList<AnalogCandidate> {
    let brandList = match (crosses.get("brandList")) {
        case Some(list: JsonArray) => list.getItems() |> map { item: JsonValue => jsonScalar(Some(item)) } |> collectArray
        case _ => Array<String>()
    }
    let byKey = HashMap<String, AnalogCandidate>()
    let ordered = ArrayList<AnalogCandidate>()
    for (bucket in CANDIDATE_BUCKETS) {
        for (entry in jsonObjects(crosses.get(bucket))) {
            let brandName = jsonText(entry, "brandName")
            let partNumber = jsonText(entry, "partNumber")
            let guid = jsonText(entry, "guid").trimAscii()
            let key = if (guid != "") { "guid:${guid}" } else { "bp:${normalizeArticle(brandName)}:${normalizeArticle(partNumber)}" }
            if (let Some(existing) <- byKey.get(key)) {
                if (!existing.sourceBuckets.contains(bucket)) {
                    existing.sourceBuckets.add(bucket)
                }
                continue
            }
            if (ordered.size >= MAX_ANALOG_CANDIDATES) {
                throw VendorError("too_many_analog_candidates", false)
            }
            let candidate = AnalogCandidate(brandName, partNumber, guid: if (guid == "") { None } else { guid })
            candidate.sourceBuckets.add(bucket)
            candidate.inBrandList = brandList.contains(brandName)
            byKey[key] = candidate
            ordered.add(candidate)
        }
    }
    ordered
}

public func isPlausibleVehicleYear(year: Int64): Bool {
    year >= MIN_VEHICLE_YEAR && year <= MAX_VEHICLE_YEAR
}

public func deriveVehicleYear(attributes: ArrayList<JsonObject>, primaryKey!: String = "", fallbackKey!: String = ""): ?Int64 {
    let tiers: Array<(Array<String>, (String) -> Bool)> = [
        (["modelyear"], { label: String => labelHasModelYear(label) }),
        (["date", "manufactured", "productiondate", "releasedate", "builddate"],
            { label: String => compactLower(label).contains("датавыпуска") || label.toLower().contains("выпущено") }),
        (["datefrom"], { label: String => compactLower(label).contains("выпускс") })]
    let extraKeys = [attributeKey(primaryKey), attributeKey(fallbackKey), ""]
    for (index in 0..tiers.size) {
        let (baseKeys, labelMatches) = tiers[index]
        let keys = HashSet<String>(baseKeys)
        if (extraKeys[index] != "") {
            keys.add(extraKeys[index])
        }
        var matched = attributes.toArray() |> filter { attribute: JsonObject => keys.contains(attributeKey(jsonScalar(attribute.get("key")))) } |> collectArray
        if (matched.isEmpty()) {
            matched = attributes.toArray() |> filter { attribute: JsonObject => labelMatches(jsonScalar(attribute.get("name"))) } |> collectArray
        }
        let years = HashSet<Int64>()
        for (attribute in matched) {
            if (let Some(value: JsonString) <- attribute.get("value")) {
                for (year in fourDigitYears(value.getValue())) {
                    years.add(year)
                }
            }
        }
        if (years.size == 1) {
            return years.toArray()[0]
        }
        if (years.size > 1) {
            return None
        }
    }
    None
}

public func mapVinCarToClientCar(vinCar: JsonObject): ?ClientCar {
    let make = jsonText(vinCar, "brand").trimAscii()
    let model = jsonText(vinCar, "name").trimAscii()
    if (make == "" || model == "") {
        return None
    }
    let year = deriveVehicleYear(jsonObjects(vinCar.get("attributes")), primaryKey: "model_year", fallbackKey: "date") ?? return None
    ClientCar(make, model, year)
}

public func engineSignals(value: String): (HashSet<String>, HashSet<String>) {
    let displacements = HashSet<String>()
    let codes = HashSet<String>()
    let runes = value.toRuneArray()
    let normalized = StringBuilder()
    for (i in 0..runes.size) {
        let decimalComma = runes[i] == r',' && i > 0 && i + 1 < runes.size && runes[i - 1].isAsciiNumber() && runes[i + 1].isAsciiNumber()
        normalized.append(if (decimalComma) { r'.' } else { runes[i] })
    }
    let token = StringBuilder()
    let flush = { =>
        let text = token.toString().trimAscii()
        token.reset()
        if (text != "") {
            let chars = text.toRuneArray()
            var displacement: ?String = None
            for (i in 1..chars.size - 1 where chars[i] == r'.' && chars[i - 1].isAsciiNumber() && chars[i + 1].isAsciiNumber()) {
                displacement = "${chars[i - 1]}.${chars[i + 1]}"
                break
            }
            match (displacement) {
                case Some(found) => displacements.add(found)
                case None =>
                    let code = StringBuilder()
                    for (r in text.toAsciiUpper().toRuneArray() where (r >= r'A' && r <= r'Z') || r.isAsciiNumber()) {
                        code.append(r)
                    }
                    let compact = code.toString()
                    if (compact.size >= MIN_ENGINE_CODE && (compact.toRuneArray() |> any { r: Rune => r.isAsciiLetter() }) &&
                        (compact.toRuneArray() |> any { r: Rune => r.isAsciiNumber() })) {
                        codes.add(compact)
                    }
            }
        }
    }
    for (r in normalized.toString().toRuneArray()) {
        if (r.isWhiteSpace() || r == r',' || r == r';' || r == r'/' || r == r'|' || r == r'(' || r == r')') {
            flush()
        } else {
            token.append(r)
        }
    }
    flush()
    (displacements, codes)
}

public func engineStringsMatch(vehicleEngine: String, catalogEngine: String): Bool {
    let (vehicleDisplacements, vehicleCodes) = engineSignals(vehicleEngine)
    let (catalogDisplacements, catalogCodes) = engineSignals(catalogEngine)
    if ((vehicleDisplacements.isEmpty() && vehicleCodes.isEmpty()) || (catalogDisplacements.isEmpty() && catalogCodes.isEmpty())) {
        return false
    }
    for (code in vehicleCodes) {
        if (catalogCodes.contains(code)) {
            return true
        }
        for (candidate in catalogCodes where code.size >= PREFIX_ENGINE_CODE && candidate.size >= PREFIX_ENGINE_CODE &&
            (code.startsWith(candidate) || candidate.startsWith(code))) {
            return true
        }
    }
    vehicleDisplacements |> any { displacement: String => catalogDisplacements.contains(displacement) }
}

public func confirmAgainstCarTypes(carTypes: ArrayList<JsonObject>, clientCar: ?ClientCar): CarTypesMatch {
    let car = match (clientCar) {
        case Some(found) where found.make != "" && found.model != "" => found
        case _ => return CarTypesMatch(false, "invalid_client_car")
    }
    if (carTypes.isEmpty()) {
        return CarTypesMatch(false, "abbreviated_evidence")
    }
    let makes = carTypes.toArray() |> filter { entry: JsonObject => comparable(entry.get("name")) == comparableText(car.make) } |> collectArray
    if (makes.isEmpty()) {
        return CarTypesMatch(false, "make_not_found")
    }
    let reasons = HashSet<String>()
    for (make in makes) {
        let models = jsonObjects(make.get("carModels"))
        if (models.isEmpty()) {
            reasons.add("abbreviated_evidence")
            continue
        }
        let sameModel = models.toArray() |> filter { model: JsonObject => comparable(model.get("name")) == comparableText(car.model) } |> collectArray
        if (sameModel.isEmpty()) {
            reasons.add("model_not_found")
            continue
        }
        for (model in sameModel) {
            match (yearRange(model)) {
                case None => reasons.add("malformed_date")
                case Some((begin, end)) where car.year < begin || (end.isSome() && car.year > end.getOrThrow()) =>
                    reasons.add("year_out_of_range")
                case Some(_) => return CarTypesMatch(true, "confirmed")
            }
        }
    }
    CarTypesMatch(false, (CARTYPES_FAILURE_PRECEDENCE |> filter { reason: String => reasons.contains(reason) } |> first) ?? "make_not_found")
}

public func matchCarTypesDetailed(carTypes: ArrayList<JsonObject>, clientCar: ClientCar): CarTypesMatch {
    let base = confirmAgainstCarTypes(carTypes, clientCar)
    if (!base.matched) {
        return base
    }
    let requested = clientCar.engine.trimAscii()
    let (displacements, codes) = engineSignals(requested)
    let listed = ArrayList<String>()
    for (make in carTypes where comparable(make.get("name")) == comparableText(clientCar.make)) {
        for (model in jsonObjects(make.get("carModels")) where comparable(model.get("name")) == comparableText(clientCar.model)) {
            match (yearRange(model)) {
                case Some((begin, end)) where clientCar.year >= begin && (end.isNone() || clientCar.year <= end.getOrThrow()) =>
                    for (engine in model.get("engines").flatMap { value: JsonValue => value as JsonArray }?.getItems() ?? ArrayList<JsonValue>()) {
                        if (let Some(text) <- (engine as JsonString)) {
                            if (text.getValue().trimAscii() != "") {
                                listed.add(text.getValue().trimAscii())
                            }
                        }
                    }
                case _ => ()
            }
        }
    }
    if ((displacements.isEmpty() && codes.isEmpty()) || listed.isEmpty()) {
        return CarTypesMatch(true, "confirmed", yearMatched: true, engineListed: listed.toArray())
    }
    let found = listed |> any { candidate: String => engineStringsMatch(requested, candidate) }
    CarTypesMatch(found, if (found) { "confirmed" } else { "engine_not_listed" }, yearMatched: true, engineChecked: true,
        engineMatched: found, engineListed: listed.toArray())
}

public func confirmAgainst(offers: Array<Offer>, brand: String, partNumber: String): String {
    let wantedBrand = normalizeBrand(brand)
    let wantedPart = normalizeArticle(partNumber)
    if (wantedBrand == "" || wantedPart == "") {
        return "brand_absent"
    }
    let brandOffers = offers |> filter { offer: Offer => normalizeBrand(offer.brand) == wantedBrand } |> collectArray
    if (brandOffers.isEmpty()) {
        "brand_absent"
    } else if (brandOffers |> any { offer: Offer => normalizeArticle(offer.partNumber) == wantedPart }) {
        "confirmed"
    } else if (brandOffers |> any { offer: Offer => isArticleVariant(offer.partNumber, partNumber) }) {
        "confirmed_variant"
    } else {
        "brand_mismatch"
    }
}

public func isConfirmedState(state: String): Bool {
    state == "confirmed" || state == "confirmed_variant"
}

public func searchRosskoCrossOffers(db: Db, nsiPartId: String, deadline: MonoTime): Array<Offer> {
    let bundle = rosskoProductCard(db, nsiPartId, deadline: deadline)
    let crosses = match (bundle.get("crosses")) {
        case Some(found: JsonObject) => found
        case _ => JsonObject()
    }
    let seen = HashSet<String>()
    let offers = ArrayList<Offer>()
    for (bucket in ["crosses", "allCrosses"]) {
        for (entry in jsonObjects(crosses.get(bucket))) {
            let brand = jsonText(entry, "brandName")
            let partNumber = jsonText(entry, "partNumber")
            if (brand == "" || partNumber == "" || !seen.add("${normalizeArticle(brand)} ${normalizeArticle(partNumber)}")) {
                continue
            }
            offers.add(Offer(brand, partNumber, None, ""))
        }
    }
    offers.toArray()
}

public func verifyCandidatesAgainstCrossLists(originalOemCode: String, analogs: ArrayList<AnalogCandidate>,
    deadline: MonoTime, tiers: Array<(String, CrossSearch)>): CrossListResult {
    if (analogs.size > MAX_ANALOG_CANDIDATES) {
        throw VendorError("too_many_analog_candidates", false)
    }
    let kept = ArrayList<AnalogCandidate>()
    let dropped = ArrayList<AnalogCandidate>()
    let pending = ArrayList<AnalogCandidate>()
    for (analog in analogs) {
        if (normalizeArticle(analog.brandName) == "" || normalizeArticle(analog.partNumber) == "") {
            let invalid = analog.dropped("invalid_brand_or_part_number")
            invalid.crossListState = "invalid"
            dropped.add(invalid)
        } else {
            pending.add(analog)
        }
    }
    let answers = if (pending.isEmpty()) {
        Array<(String, ?Array<Offer>)>()
    } else {
        tiers |> map { tier: (String, CrossSearch) =>
            (tier[0], spawn {
                try {
                    Some(tier[1](originalOemCode, deadline))
                } catch (e: Exception) {
                    println("[Phase10][CrossList] ${tier[0]} UNAVAILABLE: ${e.message}")
                    None<Array<Offer>>
                }
            })
        } |> collectArray |> map { pair: (String, Future<?Array<Offer>>) => (pair[0], pair[1].get()) } |> collectArray
    }
    let available = ArrayList<(String, Array<Offer>)>()
    for ((tier, offers) in answers) {
        if (let Some(list) <- offers) {
            available.add((tier, list))
        }
    }
    let unresolvedReason = if (available.isEmpty()) { "analog_cross_lists_unavailable" } else { "brand_and_part_number_not_found" }
    for (analog in pending) {
        let listedBy = ArrayList<String>()
        let variantBy = ArrayList<String>()
        let contradictions = ArrayList<String>()
        for ((tier, offers) in available) {
            match (confirmAgainst(offers, analog.brandName, analog.partNumber)) {
                case "confirmed" => listedBy.add(tier)
                case "confirmed_variant" =>
                    listedBy.add(tier)
                    variantBy.add(tier)
                case "brand_mismatch" => contradictions.add(tier)
                case _ => ()
            }
        }
        let strongContradiction = contradictions.contains("exist") || contradictions.size >= 2
        if (!listedBy.isEmpty()) {
            let confirmed = analog.confirmed(listedBy[0])
            confirmed.confirmedBy = listedBy
            confirmed.variantBy = variantBy
            confirmed.contradictions = contradictions
            kept.add(confirmed)
        } else if (strongContradiction) {
            let refuted = analog.dropped("cross_list_brand_part_mismatch")
            refuted.crossListState = "brand_mismatch"
            refuted.contradictedBy = contradictions[0]
            refuted.contradictions = contradictions
            dropped.add(refuted)
        } else if (!contradictions.isEmpty()) {
            let unresolved = analog.dropped(unresolvedReason)
            unresolved.crossListState = "absent"
            unresolved.contradictions = contradictions
            dropped.add(unresolved)
        } else {
            let unresolved = analog.dropped(unresolvedReason)
            unresolved.crossListState = if (available.isEmpty()) { "unavailable" } else { "absent" }
            dropped.add(unresolved)
        }
    }
    let crossLists = HashMap<String, Array<Offer>>()
    for ((tier, offers) in available) {
        crossLists[tier] = offers
    }
    CrossListResult(kept, dropped, ArrayList<String>(available |> map { pair: (String, Array<Offer>) => pair[0] } |> collectArray), crossLists)
}

public func reverseConfirmAgainstCrossLists(originalOemCode: String, analogs: ArrayList<AnalogCandidate>,
    deadline: MonoTime, searches: Array<(String, CrossSearch)>, maxLookups!: Int64 = MAX_REVERSE_LOOKUPS,
    concurrency!: Int64 = MAX_REVERSE_CONCURRENCY): (ArrayList<AnalogCandidate>, ArrayList<AnalogCandidate>, Int64) {
    let oem = normalizeArticle(originalOemCode)
    if (analogs.isEmpty() || oem == "" || remaining(deadline) < REVERSE_MIN_BUDGET) {
        return (ArrayList<AnalogCandidate>(), analogs, 0)
    }
    let groups = HashMap<String, ArrayList<AnalogCandidate>>()
    let articleOrder = ArrayList<String>()
    for (analog in analogs) {
        let key = normalizeArticle(analog.partNumber)
        if (key == "") {
            continue
        }
        if (!groups.contains(key)) {
            groups[key] = ArrayList<AnalogCandidate>()
            articleOrder.add(key)
        }
        groups[key].add(analog)
    }
    let disputed = { article: String => groups[article] |> any { analog: AnalogCandidate => !analog.contradictions.isEmpty() } }
    let ordered = (articleOrder |> filter { article: String => !disputed(article) } |> collectArray).concat(
        articleOrder |> filter { article: String => disputed(article) } |> collectArray)
    let seenBrands = HashSet<String>()
    let firstPerBrand = ArrayList<String>()
    let rest = ArrayList<String>()
    for (article in ordered) {
        let brand = normalizeArticle(groups[article][0].brandName)
        if (brand != "" && seenBrands.add(brand)) { firstPerBrand.add(article) } else { rest.add(article) }
    }
    firstPerBrand.add(all: rest)
    let articles = firstPerBrand.toArray()[..min(max(0, maxLookups), firstPerBrand.size)]
    if (articles.isEmpty()) {
        return (ArrayList<AnalogCandidate>(), analogs, 0)
    }
    let cursor = AtomicInt64(0)
    let lookups = AtomicInt64(0)
    let lock = Mutex()
    let confirmedArticles = HashMap<String, String>()
    let runner = { =>
        while (true) {
            let index = cursor.fetchAdd(1)
            if (index >= articles.size) {
                break
            }
            let article = articles[index]
            let query = groups[article][0].partNumber.trimAscii()
            for ((tier, search) in searches) {
                if (remaining(deadline) <= Duration.Zero) {
                    return
                }
                lookups.fetchAdd(1)
                let offers = try { search(query, deadline) } catch (_: Exception) { continue }
                if (offers |> any { offer: Offer => normalizeArticle(offer.partNumber) == oem }) {
                    synchronized(lock) {
                        confirmedArticles[article] = "${tier}_reverse"
                    }
                    break
                }
            }
        }
    }
    let workers = (0..min(max(1, concurrency), articles.size)) |> map { _: Int64 => spawn { runner() } } |> collectArray
    for (worker in workers) {
        worker.get()
    }
    let confirmed = ArrayList<AnalogCandidate>()
    let unresolved = ArrayList<AnalogCandidate>()
    for (analog in analogs) {
        match (confirmedArticles.get(normalizeArticle(analog.partNumber))) {
            case Some(tier) => confirmed.add(analog.confirmed(tier))
            case None => unresolved.add(analog)
        }
    }
    (confirmed, unresolved, lookups.load())
}

public func enrichAnalogProductCards(analogs: ArrayList<AnalogCandidate>, fetchCard: CardFetch, deadline: MonoTime,
    concurrency!: Int64 = PRODUCTCARD_FETCH_CONCURRENCY): VerificationResult {
    if (analogs.size > MAX_ANALOG_CANDIDATES) {
        throw VendorError("too_many_analog_candidates", false)
    }
    let guids = ArrayList<String>()
    for (analog in analogs) {
        let guid = (analog.guid ?? "").trimAscii()
        if (guid != "" && !guids.contains(guid)) {
            guids.add(guid)
        }
    }
    let cards = HashMap<String, ?JsonObject>()
    let lock = Mutex()
    let cursor = AtomicInt64(0)
    let workers = (0..min(guids.size, max(1, concurrency))) |> map { _: Int64 =>
        spawn {
            while (true) {
                let index = cursor.fetchAdd(1)
                if (index >= guids.size) {
                    break
                }
                let card = try { Some(fetchCard(guids[index], deadline)) } catch (_: Exception) { None<JsonObject> }
                synchronized(lock) {
                    cards[guids[index]] = card
                }
            }
        }
    } |> collectArray
    for (worker in workers) {
        worker.get()
    }
    let enriched = ArrayList<AnalogCandidate>()
    let dropped = ArrayList<AnalogCandidate>()
    for (analog in analogs) {
        let guid = (analog.guid ?? "").trimAscii()
        if (guid == "") {
            dropped.add(analog.dropped("missing_analog_guid", inTier: "rossko"))
            continue
        }
        let card = match (cards.get(guid)) {
            case Some(Some(found)) => found
            case _ =>
                dropped.add(analog.dropped("rossko_productcard_unreachable", inTier: "rossko"))
                continue
        }
        match (validateAnalogProductCard(analog, card)) {
            case Some(reason) => dropped.add(analog.dropped(reason, inTier: "rossko"))
            case None =>
                let ready = analog.copy()
                let mainPart = card.get("card").getOrThrow().asObject().get("mainPart").getOrThrow().asObject()
                ready.images = validatedImages(mainPart) ?? ArrayList<String>()
                ready.cardBrand = jsonText(mainPart, "brandName").trimAscii()
                ready.cardPartNumber = jsonText(mainPart, "partNumber").trimAscii()
                ready.cardPartName = jsonText(mainPart, "marketGroupName").trimAscii()
                ready.cardGuid = jsonText(mainPart, "guid").trimAscii() |> orDefault(guid)
                ready.productCard = card
                enriched.add(ready)
        }
    }
    VerificationResult(enriched, dropped)
}

public func verifyAnalogs(originalOemCode: String, analogs: ArrayList<AnalogCandidate>, clientCar: ?ClientCar,
    carretaSearch: CrossSearch, existSearch: CrossSearch, fetchCard: CardFetch, deadline: MonoTime): VerificationResult {
    let kept = ArrayList<AnalogCandidate>()
    let dropped = ArrayList<AnalogCandidate>()
    if (analogs.isEmpty()) {
        return VerificationResult(kept, dropped)
    }
    if (analogs.size > MAX_ANALOG_CANDIDATES) {
        throw VendorError("too_many_analog_candidates", false)
    }
    var remainingAnalogs = analogs
    for ((tier, search) in [("carreta", carretaSearch), ("exist", existSearch)]) {
        if (remainingAnalogs.isEmpty()) {
            return VerificationResult(kept, dropped)
        }
        let offers = try { Some(search(originalOemCode, deadline)) } catch (_: Exception) { None<Array<Offer>> }
        let next = ArrayList<AnalogCandidate>()
        for (analog in remainingAnalogs) {
            match (offers) {
                case None => dropped.add(analog.dropped("${tier}_unavailable", inTier: tier))
                case Some(list) => match (confirmAgainst(list, analog.brandName, analog.partNumber)) {
                    case state where isConfirmedState(state) => kept.add(analog.confirmed(tier))
                    case "brand_mismatch" => dropped.add(analog.dropped("${tier}_brand_part_mismatch", inTier: tier))
                    case _ => next.add(analog)
                }
            }
        }
        remainingAnalogs = next
    }
    if (remainingAnalogs.isEmpty()) {
        return VerificationResult(kept, dropped)
    }
    if (remainingAnalogs.size > MAX_TIER3_FETCHES) {
        throw VendorError("tier3_fanout_exceeded", false)
    }
    for (analog in remainingAnalogs) {
        if (let Some(failure) <- analog.productCardFailure) {
            dropped.add(analog.dropped(failure, inTier: "rossko"))
            continue
        }
        let guid = match (analog.guid) {
            case Some(found) => found
            case None =>
                dropped.add(analog.dropped("missing_analog_guid", inTier: "rossko"))
                continue
        }
        let card = match (analog.productCard) {
            case Some(found) => found
            case None => try { fetchCard(guid, deadline) } catch (_: Exception) {
                dropped.add(analog.dropped("rossko_productcard_unavailable", inTier: "rossko"))
                continue
            }
        }
        let carTypes = match (card.get("carTypes")) {
            case Some(list: JsonArray) where card.get("card").flatMap { value: JsonValue => value as JsonObject }.isSome() => jsonObjects(list)
            case _ =>
                dropped.add(analog.dropped("rossko_productcard_malformed", inTier: "rossko"))
                continue
        }
        if (!oemCharacteristicIncludes(card.get("card").getOrThrow().asObject(), originalOemCode)) {
            dropped.add(analog.dropped("rossko_oem_not_confirmed", inTier: "rossko"))
            continue
        }
        let fit = confirmAgainstCarTypes(carTypes, clientCar)
        if (!fit.matched) {
            dropped.add(analog.dropped("rossko_cartypes_${fit.reason}", inTier: "rossko"))
            continue
        }
        kept.add(analog.confirmed("rossko"))
    }
    VerificationResult(kept, dropped)
}

public func runVerification(db: Db, originalOemCode: String, analogs: ArrayList<AnalogCandidate>, clientCar: ?ClientCar,
    deadline: MonoTime): VerificationResult {
    let fetchCard: CardFetch = { guid: String, until: MonoTime => rosskoProductCard(db, guid, deadline: until) }
    let enrichment = enrichAnalogProductCards(analogs, fetchCard, deadline)
    let failures = HashMap<String, String>()
    for (candidate in enrichment.dropped) {
        failures[cardKey(candidate)] = candidate.dropReason ?? ""
    }
    let inputs = ArrayList<AnalogCandidate>()
    for (candidate in analogs) {
        let key = cardKey(candidate)
        match (enrichment.kept |> filter { ready: AnalogCandidate => cardKey(ready) == key } |> first) {
            case Some(ready) => inputs.add(ready)
            case None =>
                let pending = candidate.copy()
                pending.productCardFailure = failures.get(key) ??
                    (if ((candidate.guid ?? "") != "") { "rossko_productcard_unreachable" } else { "missing_analog_guid" })
                inputs.add(pending)
        }
    }
    let result = verifyAnalogs(originalOemCode, inputs, clientCar, { code: String, until: MonoTime => carretaOffers(code, deadline: until) },
        { code: String, until: MonoTime => existOffers(code, deadline: until) }, fetchCard, deadline)
    let dropped = ArrayList<AnalogCandidate>(enrichment.dropped)
    dropped.add(all: result.dropped |> filter { candidate: AnalogCandidate => !failures.contains(cardKey(candidate)) } |> collectArray)
    VerificationResult(ArrayList<AnalogCandidate>(result.kept |> filter { candidate: AnalogCandidate => !failures.contains(cardKey(candidate)) } |> collectArray),
        dropped)
}

func validateAnalogProductCard(analog: AnalogCandidate, card: JsonObject): ?String {
    let mainPart = match (card.get("card")) {
        case Some(inner: JsonObject) => match (inner.get("mainPart")) {
            case Some(found: JsonObject) => found
            case _ => return "rossko_productcard_malformed"
        }
        case _ => return "rossko_productcard_malformed"
    }
    if (!(card.get("carTypes").flatMap { value: JsonValue => value as JsonArray }.isSome())) {
        return "rossko_productcard_malformed"
    }
    let cardBrand = jsonText(mainPart, "brandName").trimAscii()
    let cardPartNumber = jsonText(mainPart, "partNumber").trimAscii()
    let cardGuid = jsonText(mainPart, "guid").trimAscii()
    if (cardBrand == "" || cardPartNumber == "") {
        return "rossko_productcard_malformed"
    }
    if (normalizeArticle(cardBrand) != normalizeArticle(analog.brandName) ||
        normalizeArticle(cardPartNumber) != normalizeArticle(analog.partNumber) || (cardGuid != "" && (analog.guid ?? "") != cardGuid)) {
        return "rossko_productcard_identity_mismatch"
    }
    match (mainPart.get("images")) {
        case Some(_: JsonArray) => ()
        case _ => return "rossko_productcard_images_malformed"
    }
    match (validatedImages(mainPart)) {
        case None => "rossko_productcard_images_malformed"
        case Some(images) where images.isEmpty() => "rossko_productcard_images_missing"
        case Some(_) => None
    }
}

func validatedImages(mainPart: JsonObject): ?ArrayList<String> {
    let images = ArrayList<String>()
    for (value in mainPart.get("images").flatMap { found: JsonValue => found as JsonArray }?.getItems() ?? ArrayList<JsonValue>()) {
        let url = match (value) {
            case found: JsonString where found.getValue().size <= MAX_IMAGE_URL => found.getValue()
            case _ => return None
        }
        let scheme = if (url.startsWith("https://")) { "https://" } else if (url.startsWith("http://")) { "http://" } else { return None }
        if (url.size == scheme.size) {
            return None
        }
        if (!images.contains(url)) {
            images.add(url)
        }
    }
    images
}

func oemCharacteristicIncludes(card: JsonObject, originalOemCode: String): Bool {
    let target = normalizeArticle(originalOemCode)
    let mainPart = match (card.get("mainPart")) {
        case Some(found: JsonObject) => found
        case _ => JsonObject()
    }
    let entry = jsonObjects(mainPart.get("characteristics")) |> filter { item: JsonObject => jsonText(item, "name").trimAscii().toAsciiUpper() == "OEM" } |> first
    let value = match (entry?.get("value")) {
        case Some(Some(found)) => match (found) {
            case text: JsonString => text.getValue()
            case _ => return false
        }
        case _ => return false
    }
    if (target == "") {
        return false
    }
    value.split("\n") |> any { line: String =>
        let tokens = line.trimAscii().split(" ", removeEmpty: true)
        (0..tokens.size) |> any { start: Int64 => normalizeArticle(String.join(tokens[start..], delimiter: " ")) == target }
    }
}

func cardKey(candidate: AnalogCandidate): String {
    "${(candidate.guid ?? "").trimAscii()}\u{0}${normalizeArticle(candidate.brandName)}\u{0}${normalizeArticle(candidate.partNumber)}"
}

func yearRange(model: JsonObject): ?(Int64, ?Int64) {
    let begin = isoYear(model.get("beginDate")) ?? return None
    match (model.get("endDate")) {
        case None | Some(_: JsonNull) => (begin, None<Int64>)
        case Some(end) => (begin, Some(isoYear(end) ?? return None))
    }
}

func isoYear(value: ?JsonValue): ?Int64 {
    let text = match (value) {
        case Some(found: JsonString) => found.getValue()
        case _ => return None
    }
    let runes = text.toRuneArray()
    if (runes.size < 11 || runes[4] != r'-' || runes[7] != r'-' || runes[10] != r'T' ||
        !([0, 1, 2, 3, 5, 6, 8, 9] |> all { i: Int64 => runes[i].isAsciiNumber() })) {
        return None
    }
    Int64.parse(String(runes[..4]))
}

func comparable(value: ?JsonValue): String {
    match (value) {
        case Some(found: JsonString) => comparableText(found.getValue())
        case _ => ""
    }
}

func comparableText(value: String): String {
    value.trimAscii().toLower()
}

func attributeKey(value: String): String {
    let kept = StringBuilder()
    for (r in value.toAsciiLower().toRuneArray() where (r >= r'a' && r <= r'z') || r.isAsciiNumber()) {
        kept.append(r)
    }
    kept.toString()
}

func compactLower(value: String): String {
    let kept = StringBuilder()
    for (r in value.toLower().toRuneArray() where !r.isWhiteSpace()) {
        kept.append(r)
    }
    kept.toString()
}

func labelHasModelYear(label: String): Bool {
    let lower = label.toLower()
    let start = lower.indexOf("модельн") ?? return false
    let rest = lower[start + "модельн".size..].toRuneArray()
    var i = 0
    while (i < rest.size && rest[i].isLetter()) {
        i++
    }
    while (i < rest.size && rest[i].isWhiteSpace()) {
        i++
    }
    String(rest[i..]).startsWith("год")
}

func fourDigitYears(value: String): ArrayList<Int64> {
    let years = ArrayList<Int64>()
    let runes = value.toRuneArray()
    var i = 0
    while (i + 4 <= runes.size) {
        if (runes[i..i + 4] |> all { r: Rune => r.isAsciiNumber() }) {
            let year = Int64.parse(String(runes[i..i + 4]))
            if (isPlausibleVehicleYear(year)) {
                years.add(year)
            }
            i += 4
        } else {
            i++
        }
    }
    years
}
