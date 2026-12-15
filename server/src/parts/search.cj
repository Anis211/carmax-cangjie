package carmax_server.parts

import std.collection.*
import std.env.*
import std.convert.*
import std.math.*
import std.random.*
import std.sync.*
import std.time.*
import stdx.encoding.json.*
import carmax_server.storage.*
import carmax_server.util.*
import carmax_server.vendors.*

const LEGACY_SHATEM_AGREEMENT = "KSAGR00684"
let shatemAgreementWarned = AtomicBool(false)

public func shatemAgreement(): String {
    let configured = (getVariable("SHATEM_AGREEMENT") ?? "").trimAscii()
    if (configured != "") {
        return configured
    }
    if (!shatemAgreementWarned.swap(true)) {
        println("[Shatem] SHATEM_AGREEMENT is not set; using the legacy agreement number. Set it to the agreement of the " +
            "SHATEM_LOGIN account.")
    }
    LEGACY_SHATEM_AGREEMENT
}
let VENDOR_TIMEOUT = Duration.minute
const RETRY_ATTEMPTS = 3
const SHATEM_ATTEMPTS = 2
const RETRY_BACKOFF = 1.7
const RETRY_JITTER_MILLIS = 200
let RETRY_FIRST_DELAY = Duration.millisecond * 700
let RETRY_MAX_DELAY = Duration.second * 10
let CLIENT_ERROR_CODES = ["invalid_part_number", "selection_failed", "no_suitable_part", "missing_query"]
let AUTH_REJECTED_CODES = ["auth_expired"]
let jitter = Random()

public func isRetryableVendorError(error: VendorError): Bool {
    if (isCircuitOpenError(error) || isPermanentVendorError(error)) {
        return false
    }
    if (AUTH_REJECTED_CODES.contains(error.code)) {
        return true
    }
    !CLIENT_ERROR_CODES.contains(error.code) && error.retryable
}

public func runWithRetry<T>(name: String, attempts: Int64, body: (Int64) -> T): T {
    var delay = RETRY_FIRST_DELAY
    var failure = VendorError("vendor_failed", true)
    for (attempt in 1..=attempts) {
        try {
            return body(attempt)
        } catch (e: VendorError) {
            failure = e
            let retryable = isRetryableVendorError(e)
            println("[SessionAnalogs] vendor \"${name}\" attempt ${attempt}/${attempts} failed (${e.code}, retryable=${retryable})")
            if (!retryable || attempt == attempts) {
                break
            }
            let next = min(Duration.millisecond * Int64(Float64(delay.toMilliseconds()) * RETRY_BACKOFF + 0.999) +
                Duration.millisecond * jitter.nextInt64(RETRY_JITTER_MILLIS), RETRY_MAX_DELAY)
            sleep(next)
            delay = next
        }
    }
    throw failure
}

public func fetchVendorWithRetry<A, T>(name: String, fetchAuth: (Bool) -> A, fetchAnalog: (A) -> T): T {
    fetchVendorWithRetries(name, RETRY_ATTEMPTS, fetchAuth, fetchAnalog)
}

func fetchVendorWithRetries<A, T>(name: String, attempts: Int64, fetchAuth: (Bool) -> A, fetchAnalog: (A) -> T): T {
    let breaker = vendorBreaker(name)
    let forceRefresh = AtomicBool(false)
    runWithRetry(name, attempts) { _: Int64 =>
        breaker.exec { =>
            let auth = try {
                fetchAuth(forceRefresh.load())
            } catch (e: VendorError) {
                throw VendorError(e.code, false, payload: e.payload, diagnostic: e.diagnostic)
            }
            try {
                let result = fetchAnalog(auth)
                forceRefresh.store(false)
                result
            } catch (e: VendorError) {
                if (AUTH_REJECTED_CODES.contains(e.code)) {
                    forceRefresh.store(true)
                }
                throw e
            }
        }
    }
}

public func fetchVendorOffers(db: Db, vendorQuery: String, query: String, offerCache!: Bool = false, skipRossko!: Bool = false,
    rosskoPayload!: ?JsonObject = None): MergedOffers {
    let vendors = if (skipRossko) { VENDOR_PRIORITY[1..] } else { VENDOR_PRIORITY }
    println("[SessionAnalogs] querying ${vendors.size} vendor bridges in parallel: ${String.join(vendors, delimiter: ", ")}...")
    let rossko = { => settleVendor("rossko") { =>
        match (rosskoPayload) {
            case Some(payload) => mapRosskoOffers(payload, vendorQuery)
            case None => fetchVendorWithRetry("rossko", { refresh: Bool => rosskoAuth(db, forceRefresh: refresh) }) { session: String =>
                withinVendorTimeout { => mapRosskoOffers(rosskoLink(db, vendorQuery, partName: query, session: session), vendorQuery) }
            }
        }
    } }
    let secondary = [
        settleVendor("alatrade") { =>
            fetchVendorWithRetry("alatrade", { refresh: Bool => alatradeAuth(db, forceRefresh: refresh) }) { auth: AlatradeAuth =>
                withinVendorTimeout { => mapAlatradeOffers(alatradeSearch(auth, vendorQuery, partName: query), vendorQuery) }
            }
        },
        settleVendor("shatem") { =>
            fetchVendorWithRetries("shatem", SHATEM_ATTEMPTS, { refresh: Bool => shatemAuth(db, forceRefresh: refresh) }) { auth: ShatemAuth =>
                withinVendorTimeout { => mapShatemOffers(shatemSearch(auth, vendorQuery, agreement: shatemAgreement()), vendorQuery) }
            }
        },
        settleVendor("autotrade") { =>
            fetchVendorWithRetry("autotrade", { refresh: Bool => autotradeAuth(db, forceRefresh: refresh) }) { jar: JsonObject =>
                withinVendorTimeout { => mapAutotradeOffers(autotradeSearch(jar, vendorQuery), vendorQuery) }
            }
        }
    ]
    let searches = if (skipRossko) { secondary } else { [rossko()].concat(secondary) }
    let results = searches |> map { search: Future<VendorResult> => search.get() } |> collectArray
    if (offerCache) {
        for (i in 0..results.size) {
            results[i] = withOfferCacheFallback(db, vendors[i], vendorQuery, results[i])
        }
    }
    mergeOfferResults(results)
}

public func searchRosskoArticle(db: Db, rawInput: String): JsonObject {
    let candidates = articleCandidates(rawInput)
    if (candidates.isEmpty()) {
        throw VendorError("invalid_part_number", false)
    }
    let ask = { session: String => rosskoLink(db, candidates[0], partName: rawInput.trimAscii(), candidates: candidates, session: session) }
    try {
        ask(rosskoAuth(db))
    } catch (e: VendorError) {
        if (!AUTH_REJECTED_CODES.contains(e.code)) {
            throw e
        }
        ask(rosskoAuth(db, forceRefresh: true))
    }
}

func settleVendor(name: String, search: () -> VendorResult): Future<VendorResult> {
    spawn {
        let started = MonoTime.now()
        try {
            let result = search()
            println("[SessionAnalogs] <- vendor \"${name}\": ${result.analogs.size} offer(s) in ${(MonoTime.now() - started).toMilliseconds()}ms")
            result
        } catch (e: Exception) {
            println("[SessionAnalogs] <- vendor \"${name}\" FAILED after ${(MonoTime.now() - started).toMilliseconds()}ms: ${e.message}")
            VendorResult(None, ArrayList<VendorOffer>(), failed: true)
        }
    }
}

func withinVendorTimeout<T>(call: () -> T): T {
    let running = spawn { call() }
    try {
        running.get(VENDOR_TIMEOUT)
    } catch (_: TimeoutException) {
        throw VendorError("vendor_timeout", false)
    }
}

const DEFAULT_OFFER_CACHE_SECONDS = 10 * 60

func vendorOfferCacheKey(vendor: String, article: String): String {
    "offers:${vendor.toAsciiLower()}:${normalizeArticle(article)}"
}

public func readVendorOfferCache(db: Db, vendor: String, article: String): ?VendorResult {
    if (normalizeArticle(article) == "") {
        return None
    }
    readAiCache(db, vendorOfferCacheKey(vendor, article)).map { stored: JsonObject => vendorResultFromJson(stored) }
}

public func writeVendorOfferCache(db: Db, vendor: String, article: String, result: VendorResult): Bool {
    if (normalizeArticle(article) == "" || result.failed || !(result.analogs |> any { offer: VendorOffer => hasAvailableStock(offer) })) {
        return false
    }
    writeAiCache(db, vendorOfferCacheKey(vendor, article), vendorResultJson(result), ttlVariable: "VENDOR_OFFER_CACHE_TTL_SECONDS",
        defaultSeconds: DEFAULT_OFFER_CACHE_SECONDS)
    true
}

public func withOfferCacheFallback(db: Db, vendor: String, article: String, result: VendorResult): VendorResult {
    if (!result.failed) {
        writeVendorOfferCache(db, vendor, article, result)
        return result
    }
    match (readVendorOfferCache(db, vendor, article)) {
        case Some(cached) where !cached.analogs.isEmpty() =>
            println("[VendorOfferCache] serving cached offers for \"${vendor}\" after a failed search")
            cached
        case _ => result
    }
}

func strings(values: ArrayList<String>): JsonArray {
    JsonArray(values |> map { value: String => (JsonString(value) as JsonValue).getOrThrow() } |> collectArrayList)
}

func stringsFrom(value: ?JsonValue): ArrayList<String> {
    match (value) {
        case Some(list: JsonArray) => list.getItems() |> filterMap { item: JsonValue => (item as JsonString).map { s: JsonString => s.getValue() } } |> collectArrayList
        case _ => ArrayList<String>()
    }
}

func vendorResultJson(result: VendorResult): JsonObject {
    let json = JsonObject()
    json.put("original", match (result.original) {
        case Some(part) => jsonObjectOf([("name", JsonString(part.name)), ("brand", JsonString(part.brand)),
            ("guid", JsonString(part.guid)), ("article", JsonString(part.article))])
        case None => JsonNull()
    })
    json.put("analogs", JsonArray(result.analogs |> map { offer: VendorOffer => (vendorOfferJson(offer) as JsonValue).getOrThrow() } |> collectArrayList))
    json
}

public func vendorOfferJson(offer: VendorOffer): JsonObject {
    let json = JsonObject()
    for ((key, value) in [("source", offer.source), ("article", offer.article), ("brand", offer.brand), ("name", offer.name),
        ("guid", offer.guid)]) {
        json.put(key, JsonString(value))
    }
    json.put("sources", strings(offer.sources))
    json.put("isOriginal", JsonBool(offer.isOriginal))
    json.put("originalId", offer.originalId)
    json.put("pictures", strings(offer.pictures))
    json.put("compatibility", offer.compatibility)
    json.put("evidence", offer.evidence)
    json.put("cached", JsonBool(offer.cached))
    json.put("previouslyShown", JsonBool(offer.previouslyShown))
    json.put("_phase10Compatibility", offer.storedCompatibility)
    if (offer.compatibilityCaution) {
        json.put("compatibilityCaution", JsonBool(true))
    }
    json.put("stocks", JsonArray(offer.stocks |> map { stock: Stock =>
        let row = JsonObject()
        for ((key, value) in [("place", stock.place), ("city", stock.city), ("location", stock.location), ("currency", stock.currency),
            ("deliveryStart", stock.deliveryStart), ("deliveryEnd", stock.deliveryEnd)]) {
            row.put(key, JsonString(value))
        }
        row.put("partPrice", stock.partPrice)
        row.put("availability", stock.availability)
        row.put("inventory", stock.inventory)
        if (stock.multiplicity > 1) {
            row.put("multiplicity", JsonInt(stock.multiplicity))
        }
        row.put("vendorPartPrice", stock.vendorPartPrice.map { p: Float64 => (JsonFloat(p) as JsonValue).getOrThrow() } ?? JsonNull())
        row.put("listPartPrice", stock.listPartPrice.map { p: Float64 => (JsonFloat(p) as JsonValue).getOrThrow() } ?? JsonNull())
        (row as JsonValue).getOrThrow()
    } |> collectArrayList))
    json
}

func vendorResultFromJson(json: JsonObject): VendorResult {
    let original = match (json.get("original")) {
        case Some(part: JsonObject) => OriginalPart(jsonText(part, "name"), jsonText(part, "brand"), jsonText(part, "guid"), jsonText(part, "article"))
        case _ => None<OriginalPart>
    }
    let analogs = ArrayList<VendorOffer>()
    for (item in jsonObjects(json.get("analogs"))) {
        let offer = vendorOfferFromJson(item)
        offer.cached = true
        analogs.add(offer)
    }
    VendorResult(original, analogs)
}

public func vendorOfferFromJson(item: JsonObject): VendorOffer {
    let offer = VendorOffer()
    offer.source = jsonText(item, "source")
    offer.sources = stringsFrom(item.get("sources"))
    offer.isOriginal = jsonTruthy(item.get("isOriginal"))
    offer.originalId = item.get("originalId") ?? JsonNull()
    offer.article = jsonText(item, "article")
    offer.brand = jsonText(item, "brand")
    offer.name = jsonText(item, "name")
    offer.guid = jsonText(item, "guid")
    offer.pictures = stringsFrom(item.get("pictures"))
    offer.compatibility = item.get("compatibility") ?? JsonNull()
    offer.evidence = item.get("evidence") ?? JsonNull()
    offer.cached = jsonTruthy(item.get("cached"))
    offer.previouslyShown = jsonTruthy(item.get("previouslyShown"))
    offer.storedCompatibility = item.get("_phase10Compatibility") ?? JsonNull()
    offer.compatibilityCaution = jsonTruthy(item.get("compatibilityCaution"))
    for (row in jsonObjects(item.get("stocks"))) {
        let stock = Stock()
        stock.place = jsonText(row, "place")
        stock.city = jsonText(row, "city")
        stock.location = jsonText(row, "location")
        stock.currency = jsonText(row, "currency")
        stock.deliveryStart = jsonText(row, "deliveryStart")
        stock.deliveryEnd = jsonText(row, "deliveryEnd")
        stock.partPrice = row.get("partPrice") ?? JsonNull()
        stock.availability = row.get("availability") ?? JsonNull()
        stock.inventory = row.get("inventory") ?? JsonNull()
        stock.multiplicity = max(1, Int64.tryParse(jsonScalar(row.get("multiplicity"))) ?? 1)
        stock.vendorPartPrice = priceOrNone(row.get("vendorPartPrice"))
        stock.listPartPrice = priceOrNone(row.get("listPartPrice"))
        offer.stocks.add(stock)
    }
    offer
}

func priceOrNone(value: ?JsonValue): ?Float64 {
    let price = numeric(value ?? JsonNull())
    if (price.isNaN()) { None } else { price }
}
