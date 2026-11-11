package carmax_server.services

import std.collection.*
import std.time.*
import stdx.crypto.crypto.*
import stdx.encoding.hex.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.models.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*
import carmax_server.vendors.*

const CATALOG_LOOKUPS_PER_MINUTE = 30
const OFFER_SEARCHES_PER_MINUTE = 8
const CUSTOMER_OFFER_LIMIT = 10
const DEFAULT_CATALOG_CACHE_SECONDS = 30 * 60
const QUOTE_ID_BYTES: Int32 = 16
const MAX_CATALOG_ID = 128
const MIN_GROUP_NAME = 2
const SESSION_FINGERPRINT_LENGTH = 16
let QUOTE_LIFETIME = "2 hours"

public class CatalogService {
    let catalogLookups = FixedWindowLimiter(CATALOG_LOOKUPS_PER_MINUTE, Duration.minute)
    let offerSearches = FixedWindowLimiter(OFFER_SEARCHES_PER_MINUTE, Duration.minute)
    let random = SecureRandom()

    public CatalogService(let db: Db, let auth: Auth, let account: Account) {}

    public func register(router: Router): Unit {
        router.post("/api/catalog/vehicle", vehicle)
        router.post("/api/catalog/units", units)
        router.post("/api/catalog/parts", parts)
        router.post("/api/catalog/offers", offers)
    }

    func vehicle(request: Request): Response {
        let user = auth.requireUser(request)
        let vin = requestVin(request.json())
        throttle(catalogLookups, "catalog:${user.id}")
        vendorCall { =>
            let stored = vehicleCatalog(vin)
            ok(jsonOf([("vehicle", publicVehicle(vin, stored)), ("groups", stored.get("groups") ?? JsonArray())]))
        }
    }

    func units(request: Request): Response {
        let user = auth.requireUser(request)
        let body = request.json()
        let vin = requestVin(body)
        let groupId = catalogId(body, "group_id")
        throttle(catalogLookups, "catalog:${user.id}")
        vendorCall { =>
            let car = vehicleOf(vehicleCatalog(vin))
            let details = rosskoDetails(db, jsonText(car, "ssd"), jsonText(car, "vehicleId"), jsonText(car, "catalogId"), groupId)
            let found = match (details.get("parsed")) {
                case Some(parsed: JsonObject) => jsonObjects(parsed.get("units"))
                case _ => ArrayList<JsonObject>()
            }
            let remembered = readAiCache(db, unitsKey(vin)) ?? JsonObject()
            let listed = JsonArray()
            for (unit in found) {
                let id = jsonScalar(unit.get("id"))
                if (id == "") {
                    continue
                }
                remembered.put(id, jsonOf([("ssd", JsonString(jsonText(unit, "ssd"))), ("name", JsonString(jsonText(unit, "name"))),
                    ("imageUrl", JsonString(jsonText(unit, "imageUrl")))]))
                listed.add(jsonOf([("id", JsonString(id)), ("name", JsonString(jsonText(unit, "name"))),
                    ("image_url", imageOf(jsonText(unit, "imageUrl")))]))
            }
            writeCatalogCache(unitsKey(vin), remembered)
            ok(jsonOf([("units", listed)]))
        }
    }

    func parts(request: Request): Response {
        let user = auth.requireUser(request)
        let body = request.json()
        let vin = requestVin(body)
        let unitId = catalogId(body, "unit_id")
        throttle(catalogLookups, "catalog:${user.id}")
        vendorCall { =>
            let car = vehicleOf(vehicleCatalog(vin))
            let unit = match (readAiCache(db, unitsKey(vin)).flatMap { known: JsonObject => known.get(unitId) }) {
                case Some(found: JsonObject) => found
                case _ => return fail(404, "unit_not_found")
            }
            let unitSsd = if (jsonText(unit, "ssd") == "") { jsonText(car, "ssd") } else { jsonText(unit, "ssd") }
            let info = match (rosskoUnit(db, unitSsd, jsonText(car, "catalogId"), unitId).get("parsed")) {
                case Some(parsed: JsonObject) => parsed
                case _ => JsonObject()
            }
            let listed = JsonArray()
            for (part in jsonObjects(info.get("parts"))) {
                let article = jsonText(part, "oemCode").trimAscii()
                if (article != "") {
                    listed.add(jsonOf([("name", (JsonString(jsonText(part, "name")) as JsonValue).getOrThrow()), ("article", JsonString(article)),
                        ("code", JsonString(jsonText(part, "codeOnImage")))]))
                }
            }
            let image = match (info.get("unit")) {
                case Some(meta: JsonObject) => jsonText(meta, "imageUrl")
                case _ => jsonText(unit, "imageUrl")
            }
            ok(jsonOf([("unit", jsonOf([("id", JsonString(unitId)), ("name", JsonString(jsonText(unit, "name"))),
                ("image_url", imageOf(image))])), ("parts", listed)]))
        }
    }

    func offers(request: Request): Response {
        let user = auth.requireUser(request)
        let body = request.json()
        let article = text(body, "article").trimAscii()
        if (!looksLikeArticle(article)) {
            throw ApiError(400, "That article is not a part-number shape.")
        }
        let name = clip(text(body, "name"), MAX_PART_NAME) ?? ""
        throttle(offerSearches, "offers:${user.id}")
        let merged = fetchVendorOffers(db, normalizeArticle(article), name, offerCache: true)
        let percent = Float64(account.loyaltyOf(user)[1].tier.percent)
        let ranked = rankSessionAnalogOffers(merged.analogs, limit: CUSTOMER_OFFER_LIMIT) |>
            filter { offer: RankedOffer => isPriceable(offer.vendorPrice) } |> collectArray
        let quotes = JsonArray()
        let listed = JsonArray()
        for (offer in ranked) {
            let price = discountedPrice(offer.price, percent)
            let listPrice: JsonValue = if (price == offer.price) { JsonNull() } else { JsonFloat(offer.price) }
            let label: JsonValue = match (offer.deliveryStart.flatMap { start: String => describeAvailability(start) }) {
                case Some(text) => JsonString(text)
                case None => JsonNull()
            }
            let id = toHexString(random.nextBytes(QUOTE_ID_BYTES))
            quotes.add(jsonOf([("id", JsonString(id)), ("source", JsonString(offer.source)), ("brand", JsonString(offer.brand)),
                ("article", JsonString(offer.article)), ("name", JsonString(offer.name)), ("vendor_price", JsonFloat(offer.vendorPrice)),
                ("price", JsonFloat(price)), ("list_price", listPrice), ("delivery_label", label)]))
            listed.add(jsonOf([("quote_id", JsonString(id)), ("brand", JsonString(offer.brand)), ("article", JsonString(offer.article)),
                ("name", JsonString(offer.name)), ("price", JsonFloat(price)), ("list_price", listPrice),
                ("discount_percent", JsonFloat(if (listPrice is JsonNull) { 0.0 } else { percent })),
                ("delivery_label", label), ("in_stock", JsonBool(offer.availability > 0.0)), ("is_original", JsonBool(offer.isOriginal)),
                ("cached", JsonBool(offer.cached))]))
        }
        db.query("delete from part_quotes where expires_at < now()", [])
        if (quotes.size() > 0) {
            db.query("insert into part_quotes (id, user_id, source, brand, article, name, vendor_price, price, list_price, " +
                "delivery_label, expires_at) select q.id, $1, q.source, q.brand, q.article, q.name, q.vendor_price, q.price, " +
                "q.list_price, q.delivery_label, now() + interval '${QUOTE_LIFETIME}' from jsonb_to_recordset($2::jsonb) as q(id text, " +
                "source text, brand text, article text, name text, vendor_price numeric, price numeric, list_price numeric, " +
                "delivery_label text)", [user.id.toString(), quotes.toString()])
        }
        ok(jsonOf([("article", JsonString(article)), ("offers", listed),
            ("from_snapshot", JsonBool(ranked |> any { offer: RankedOffer => offer.cached }))]))
    }

    func vehicleCatalog(vin: String): JsonObject {
        if (let Some(hit) <- readAiCache(db, catalogKey(vin))) {
            return hit
        }
        let fresh = rosskoCatalog(db, vin, includeCategories: false)
        let car = vehicleOf(fresh)
        if (jsonText(car, "ssd") == "" || jsonText(car, "vehicleId") == "" || jsonText(car, "catalogId") == "") {
            throw VendorError("catalog_unavailable", false)
        }
        let stored = jsonOf([("vehicle", car), ("groups", compressGroups(fresh.get("groups")))])
        writeCatalogCache(catalogKey(vin), stored)
        stored
    }

    func catalogKey(vin: String): String {
        "rossko:catalog:${vin}:${sessionFingerprint()}"
    }

    func unitsKey(vin: String): String {
        "rossko:units:${vin}:${sessionFingerprint()}"
    }

    func sessionFingerprint(): String {
        sha256(rosskoAuth(db))[..SESSION_FINGERPRINT_LENGTH]
    }

    func writeCatalogCache(key: String, value: JsonObject): Unit {
        writeAiCache(db, key, value, ttlVariable: "ROSSKO_CATALOG_CACHE_TTL_SECONDS", defaultSeconds: DEFAULT_CATALOG_CACHE_SECONDS)
    }
}

func vendorCall(body: () -> Response): Response {
    try {
        body()
    } catch (e: VendorError) {
        println("[Catalog] vendor call failed error_class=${e.code}")
        if (e.code == "vin_not_found" || e.code == "unknown_vin") {
            fail(404, "vin_not_found")
        } else {
            fail(502, "Catalog is unavailable right now", data: jsonOf([("error_class", JsonString(e.code)),
                ("retryable", JsonBool(e.retryable))]))
        }
    }
}

func vehicleOf(stored: JsonObject): JsonObject {
    match (stored.get("vehicle")) {
        case Some(car: JsonObject) => car
        case _ => throw VendorError("vin_not_found", false)
    }
}

func throttle(limiter: FixedWindowLimiter, key: String): Unit {
    if (let Some(retryAfter) <- limiter.check(key)) {
        throw ApiError(429, "Too many requests", data: jsonOf([("retry_after_seconds", JsonInt(retryAfter))]))
    }
}

func requestVin(body: JsonObject): String {
    normalizeVin(text(body, "vin")) ?? throw ApiError(400, "invalid_vin")
}

func catalogId(body: JsonObject, key: String): String {
    let value = jsonScalar(body.get(key)).trimAscii()
    if (value == "" || value.size > MAX_CATALOG_ID) {
        throw ApiError(400, "invalid_request")
    }
    value
}

func imageOf(url: String): JsonValue {
    let source = toSourceResolution(url)
    if (source == "") { JsonNull() } else { JsonString(source) }
}

func publicVehicle(vin: String, stored: JsonObject): JsonObject {
    let car = vehicleOf(stored)
    jsonOf([("vin", JsonString(vin)), ("make", JsonString(jsonText(car, "make"))), ("model", JsonString(jsonText(car, "model"))),
        ("year", car.get("year") ?? JsonNull())])
}

public func compressGroups(raw: ?JsonValue): JsonArray {
    let groups = JsonArray()
    let items = match (raw) {
        case Some(list: JsonArray) => list.getItems()
        case _ => return groups
    }
    for (item in items) {
        let group = match (item) {
            case found: JsonObject => found
            case _ => continue
        }
        let id = jsonScalar(group.get("id")).trimAscii()
        let name = jsonText(group, "name").trimAscii()
        let isLink = match (group.get("isLink")) {
            case Some(flag: JsonBool) => flag.getValue()
            case _ => continue
        }
        if (id == "" || name.toRuneArray().size < MIN_GROUP_NAME) {
            continue
        }
        let parent = jsonScalar(group.get("parentId")).trimAscii()
        groups.add(jsonOf([("id", JsonString(id)), ("name", JsonString(name)), ("is_link", JsonBool(isLink)),
            ("parent_id", if (parent == "") { JsonNull() } else { JsonString(parent) })]))
    }
    groups
}
