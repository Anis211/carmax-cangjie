package carmax_server.services

import std.collection.*
import std.sort.*
import std.sync.*
import std.time.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.models.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*
import carmax_server.vendors.*

const DEFAULT_CATALOG_CACHE_SECONDS = 30 * 60
const MAX_CATALOG_ID = 64
const SESSION_FINGERPRINT_LENGTH = 16
const MAX_CHIP_BATCH = 12
const CHIP_BRANDS = 3
const CHIP_CONCURRENCY = 3
const CHIP_CACHE_SECONDS = 10 * 60
const MIN_NODE_NAME = 2
public const ACCOUNT_CATALOG_PATH = "/api/account/catalog"
public const ADMIN_CATALOG_PATH = "/api/admin/catalog"
let CATALOG_ERROR_STATUS = HashMap<String, UInt16>([("vin_not_resolved", 422), ("vin_not_found", 422), ("invalid_guid", 400),
    ("unit_handle_expired", 409), ("contract_violation", 502), ("deadline_exceeded", 504), ("timeout", 504)])

public class CatalogService {
    let limiters = HashMap<String, FixedWindowLimiter>([("vehicle", FixedWindowLimiter(10, Duration.minute)),
        ("group", FixedWindowLimiter(30, Duration.minute)), ("unit", FixedWindowLimiter(60, Duration.minute)),
        ("chips", FixedWindowLimiter(30, Duration.minute)), ("offers", FixedWindowLimiter(30, Duration.minute))])

    public CatalogService(let db: Db, let auth: Auth, let account: Account) {}

    public func register(router: Router): Unit {
        router.post("${ACCOUNT_CATALOG_PATH}/vehicle", { request: Request => route("vehicle", request, vehicle) })
        router.post("${ACCOUNT_CATALOG_PATH}/group", { request: Request => route("group", request, group) })
        router.post("${ACCOUNT_CATALOG_PATH}/unit", { request: Request => route("unit", request, unit) })
        router.post("${ACCOUNT_CATALOG_PATH}/chips", { request: Request => route("chips", request, chips) })
        router.post("${ACCOUNT_CATALOG_PATH}/offers", { request: Request => route("offers", request, offers) })
        router.post("${ADMIN_CATALOG_PATH}/vehicle", { request: Request => route("vehicle", request, vehicle, admin: true) })
        router.post("${ADMIN_CATALOG_PATH}/group", { request: Request => route("group", request, group, admin: true) })
        router.post("${ADMIN_CATALOG_PATH}/unit", { request: Request => route("unit", request, unit, admin: true) })
        router.post("${ADMIN_CATALOG_PATH}/chips", { request: Request => route("chips", request, wholesaleChips, admin: true) })
        router.post("${ADMIN_CATALOG_PATH}/part", { request: Request => route("offers", request, part, admin: true) })
    }

    func route(name: String, request: Request, run: (User, JsonObject) -> Response, admin!: Bool = false): Response {
        let user = if (admin) { auth.requireAdmin(request).user } else { auth.requireUser(request) }
        throttle(limiters[name], "${if (admin) { "admin" } else { "account" }}:${user.id}")
        try {
            run(user, request.json())
        } catch (e: VendorError) {
            println("[AccountCatalog] ${name} failed code=${e.code}")
            fail(CATALOG_ERROR_STATUS.get(e.code) ?? 502, "Catalog request failed", data: jsonOf([("code", JsonString(e.code))]))
        }
    }

    func vehicle(_: User, body: JsonObject): Response {
        let vin = requestVin(body)
        let stored = vehicleCatalog(db, vin)
        let car = catalogVinCar(stored) ?? JsonObject()
        let attributes = JsonArray(jsonObjects(car.get("attributes")) |> filter { attribute: JsonObject =>
            jsonText(attribute, "name") != "" && jsonScalar(attribute.get("value")) != "" } |> map { attribute: JsonObject =>
            (jsonObjectOf([("key", JsonString(jsonText(attribute, "key"))), ("name", JsonString(jsonText(attribute, "name"))),
                ("value", JsonString(jsonScalar(attribute.get("value"))))]) as JsonValue).getOrThrow() } |> collectArrayList)
        ok(jsonOf([("car", jsonObjectOf([("brand", JsonString(jsonText(car, "brand"))), ("name", JsonString(jsonText(car, "name"))),
            ("attributes", attributes)])), ("categories", stored.get("categories") ?? JsonArray()),
            ("groups", stored.get("groups") ?? JsonArray())]))
    }

    func group(_: User, body: JsonObject): Response {
        let vin = requestVin(body)
        let groupId = catalogId(body, "groupId")
        let parentGroupId = optionalCatalogId(body, "parentGroupId")
        let car = vehicleOf(vehicleCatalog(db, vin))
        let details = rosskoDetails(db, jsonText(car, "ssd"), jsonText(car, "vehicleId"), jsonText(car, "catalogId"), groupId,
            parentGroupId: parentGroupId)
        let found = match (details.get("parsed")) {
            case Some(parsed: JsonObject) => jsonObjects(parsed.get("units"))
            case _ => ArrayList<JsonObject>()
        }
        let remembered = readAiCache(db, unitsKey(db, vin)) ?? JsonObject()
        let listed = JsonArray()
        for (found in found) {
            let id = jsonScalar(found.get("id"))
            if (id == "") {
                continue
            }
            remembered.put(id, jsonOf([("ssd", JsonString(jsonText(found, "ssd"))), ("name", JsonString(jsonText(found, "name"))),
                ("imageUrl", JsonString(jsonText(found, "imageUrl")))]))
            listed.add(jsonOf([("id", JsonString(id)), ("name", JsonString(jsonText(found, "name"))),
                ("imageUrl", imageOf(jsonText(found, "imageUrl")))]))
        }
        writeCatalogCache(db, unitsKey(db, vin), remembered)
        ok(jsonOf([("units", listed)]))
    }

    func unit(_: User, body: JsonObject): Response {
        let vin = requestVin(body)
        let unitId = catalogId(body, "unitId")
        let car = vehicleOf(vehicleCatalog(db, vin))
        let handle = match (readAiCache(db, unitsKey(db, vin)).flatMap { known: JsonObject => known.get(unitId) }) {
            case Some(found: JsonObject) => found
            case _ => throw VendorError("unit_handle_expired", false)
        }
        let unitSsd = if (jsonText(handle, "ssd") == "") { jsonText(car, "ssd") } else { jsonText(handle, "ssd") }
        let info = match (rosskoUnit(db, unitSsd, jsonText(car, "catalogId"), unitId).get("parsed")) {
            case Some(parsed: JsonObject) => parsed
            case _ => JsonObject()
        }
        let parts = JsonArray()
        for (part in jsonObjects(info.get("parts")) where jsonText(part, "oemCode") != "" || jsonScalar(part.get("nsiPartId")) != "") {
            let positions = JsonArray(jsonObjects(part.get("imagePositions")) |> map { position: JsonObject =>
                (jsonOf([("x1", position.get("x1") ?? JsonNull()), ("x2", position.get("x2") ?? JsonNull()),
                    ("y1", position.get("y1") ?? JsonNull()), ("y2", position.get("y2") ?? JsonNull()),
                    ("code", JsonString(jsonScalar(position.get("code"))))]) as JsonValue).getOrThrow() } |> collectArrayList)
            parts.add(jsonOf([("name", JsonString(jsonText(part, "name"))), ("oemCode", JsonString(jsonText(part, "oemCode"))),
                ("nsiPartId", JsonString(jsonScalar(part.get("nsiPartId")))), ("codeOnImage", JsonString(jsonScalar(part.get("codeOnImage")))),
                ("imagePositions", positions)]))
        }
        let image = match (info.get("unit")) {
            case Some(meta: JsonObject) where jsonText(meta, "imageUrl") != "" => jsonText(meta, "imageUrl")
            case _ => jsonText(handle, "imageUrl")
        }
        ok(jsonOf([("unit", jsonOf([("id", JsonString(unitId)), ("name", JsonString(jsonText(handle, "name"))),
            ("imageUrl", imageOf(image))])), ("parts", parts)]))
    }

    func chips(user: User, body: JsonObject): Response {
        chipsFor(body, retail: true)
    }

    func wholesaleChips(_: User, body: JsonObject): Response {
        chipsFor(body, retail: false)
    }

    func part(_: User, body: JsonObject): Response {
        let guid = jsonText(body, "guid").trimAscii()
        if (!validCatalogGuid(guid)) {
            throw ApiError(400, "Invalid part", data: jsonOf([("code", JsonString("invalid_guid"))]))
        }
        ok(procurementOffers(db, guid, None))
    }

    func chipsFor(body: JsonObject, retail!: Bool): Response {
        let raw = match (body.get("guids")) {
            case Some(list: JsonArray) where list.size() > 0 && list.size() <= MAX_CHIP_BATCH => list.getItems()
            case _ => throw ApiError(400, "Invalid batch", data: jsonOf([("code", JsonString("invalid_batch"))]))
        }
        let guids = ArrayList<String>()
        for (value in raw) {
            let guid = jsonScalar(Some(value)).trimAscii()
            if (validCatalogGuid(guid) && !guids.contains(guid)) {
                guids.add(guid)
            }
        }
        if (guids.isEmpty()) {
            throw ApiError(400, "Invalid batch", data: jsonOf([("code", JsonString("invalid_batch"))]))
        }
        let result = JsonObject()
        let lock = Mutex()
        let cursor = AtomicInt64(0)
        let workers = (0..min(CHIP_CONCURRENCY, guids.size)) |> map { _: Int64 => spawn {
            while (true) {
                let index = cursor.fetchAdd(1)
                if (index >= guids.size) {
                    break
                }
                let summary = partChips(guids[index], retail)
                synchronized(lock) {
                    result.put(guids[index], summary)
                }
            }
        } } |> collectArray
        for (worker in workers) {
            worker.get()
        }
        ok(jsonOf([("chips", result)]))
    }

    func partChips(guid: String, retail: Bool): JsonValue {
        let key = "rossko-chips:${guid}"
        let summary = match (readAiCache(db, key)) {
            case Some(hit) => hit
            case None =>
                let fresh = try { chipSummary(offersFromCard(rosskoProductCard(db, guid)) |> filter { offer: VendorOffer =>
                    !offer.isOriginal || offer.guid != guid } |> collectArray) } catch (e: Exception) {
                    println("[AccountCatalog] chips skipped (${e.message})")
                    return JsonNull()
                }
                writeAiCache(db, key, fresh, defaultSeconds: CHIP_CACHE_SECONDS)
                fresh
        }
        if (retail) { retailChipSummary(summary) } else { summary }
    }

    func offers(user: User, body: JsonObject): Response {
        let guid = jsonText(body, "guid").trimAscii()
        if (!validCatalogGuid(guid)) {
            throw ApiError(400, "Invalid part", data: jsonOf([("code", JsonString("invalid_guid"))]))
        }
        let loaded = loadProductOffers(db, guid)
        let discount = Float64(account.loyaltyOf(user)[1].tier.percent)
        let (rows, locationMatched) = customerOffers(loaded.offers, discount)
        let withoutArticle = { row: OfferRow =>
            let shown = JsonObject()
            for ((name, value) in row.json.getFields() where name != "article") {
                shown.put(name, value)
            }
            (shown as JsonValue).getOrThrow()
        }
        let product = loaded.product
        ok(jsonOf([("product", jsonObjectOf([("guid", JsonString(jsonText(product, "guid"))), ("brand", JsonString(jsonText(product, "brand"))),
            ("name", JsonString(jsonText(product, "name"))), ("category", JsonString(jsonText(product, "category"))),
            ("isOriginal", JsonBool(jsonTruthy(product.get("isOriginal"))))])),
            ("originals", JsonArray(rows |> filter { row: OfferRow => row.offer.isOriginal } |> map(withoutArticle) |> collectArrayList)),
            ("analogs", JsonArray(rows |> filter { row: OfferRow => !row.offer.isOriginal } |> map(withoutArticle) |> collectArrayList)),
            ("locationMatched", JsonBool(locationMatched)), ("discountPercent", JsonFloat(discount))]))
    }
}

public func validCatalogGuid(guid: String): Bool {
    guid.size >= 1 && guid.size <= MAX_CATALOG_ID &&
        (guid.toRuneArray() |> all { r: Rune => r.isAsciiLetter() || r.isAsciiNumber() || r == r'_' || r == r'-' })
}

func validCatalogId(value: String): Bool {
    value.size >= 1 && value.size <= MAX_CATALOG_ID &&
        (value.toRuneArray() |> all { r: Rune => r.isAsciiLetter() || r.isAsciiNumber() || r == r'_' || r == r'-' || r == r'.' })
}

public func chipSummary(analogs: Array<VendorOffer>): JsonObject {
    let best = HashMap<String, (Float64, String, String)>()
    for (offer in analogs where offer.brand != "") {
        for (stock in offer.stocks) {
            let price = numeric(stock.partPrice)
            if (price.isNaN() || price <= 0.0) {
                continue
            }
            if (best.get(offer.brand).map { known: (Float64, String, String) => price < known[0] } ?? true) {
                best[offer.brand] = (price, offer.guid, offer.article)
            }
        }
    }
    let ranked = best.toArray()
    sort(ranked, by: { a: (String, (Float64, String, String)), b: (String, (Float64, String, String)) => a[1][0].compare(b[1][0]) },
        stable: true)
    jsonObjectOf([("brands", JsonArray(ranked[..min(CHIP_BRANDS, ranked.size)] |> map { entry: (String, (Float64, String, String)) =>
        (jsonObjectOf([("brand", JsonString(entry[0])), ("minPrice", JsonFloat(entry[1][0])), ("guid", JsonString(entry[1][1])),
            ("article", JsonString(entry[1][2]))]) as JsonValue).getOrThrow() } |> collectArrayList)), ("total", JsonInt(analogs.size))])
}

public func retailChipSummary(summary: JsonObject): JsonValue {
    let brands = JsonArray()
    for (entry in jsonObjects(summary.get("brands"))) {
        let cost = numeric(entry.get("minPrice") ?? JsonNull())
        if (jsonText(entry, "brand") == "" || !isPriceable(cost)) {
            continue
        }
        let guid = jsonText(entry, "guid")
        brands.add(jsonObjectOf([("brand", JsonString(jsonText(entry, "brand"))), ("minPrice", JsonFloat(applyRetailMargin(cost))),
            ("guid", JsonString(if (validCatalogGuid(guid)) { guid } else { "" })), ("article", JsonString(clipRunes(jsonText(entry, "article"),
            MAX_CATALOG_ID)))]))
    }
    jsonObjectOf([("brands", brands), ("total", summary.get("total") ?? JsonInt(brands.size()))])
}

public func flatCatalogNodes(raw: ?JsonValue, parentId!: String = ""): JsonArray {
    let flat = JsonArray()
    for (node in jsonObjects(raw)) {
        let id = if (jsonScalar(node.get("id")).trimAscii() != "") { jsonScalar(node.get("id")).trimAscii() } else {
            jsonScalar(node.get("quickGroupId")).trimAscii()
        }
        let name = jsonText(node, "name").trimAscii()
        if (id == "" || name.toRuneArray().size < MIN_NODE_NAME) {
            continue
        }
        let ownParent = if (jsonScalar(node.get("parentId")).trimAscii() != "") { jsonScalar(node.get("parentId")).trimAscii() } else {
            parentId
        }
        let children = match (firstSome(node.get("children")) { => node.get("childs") }) {
            case Some(list: JsonArray) where list.size() > 0 => Some(list)
            case _ => None<JsonArray>
        }
        let isLink = match (node.get("isLink")) {
            case Some(flag: JsonBool) => flag.getValue()
            case _ => true
        }
        flat.add(jsonOf([("id", JsonString(id)), ("name", JsonString(name)), ("parentId", JsonString(ownParent)),
            ("isLink", JsonBool(children.isNone() && isLink))]))
        if (let Some(list) <- children) {
            for (child in flatCatalogNodes(list, parentId: id).getItems()) {
                flat.add(child)
            }
        }
    }
    flat
}

public func vehicleCatalog(db: Db, vin: String): JsonObject {
    if (let Some(hit) <- readAiCache(db, catalogKey(db, vin))) {
        return hit
    }
    let fresh = rosskoCatalog(db, vin)
    let car = vehicleOf(fresh)
    if (jsonText(car, "ssd") == "" || jsonText(car, "vehicleId") == "" || jsonText(car, "catalogId") == "") {
        throw VendorError("catalog_unavailable", false)
    }
    let stored = jsonOf([("vehicle", car), ("vinCar", vinCarOf(fresh) ?? JsonNull()), ("groups", flatCatalogNodes(fresh.get("groups"))),
        ("categories", flatCatalogNodes(fresh.get("categories")))])
    writeCatalogCache(db, catalogKey(db, vin), stored)
    stored
}

public func catalogVinCar(stored: JsonObject): ?JsonObject {
    match (stored.get("vinCar")) {
        case Some(car: JsonObject) => car
        case _ => None
    }
}

func vinCarOf(fresh: JsonObject): ?JsonObject {
    let lookup = match (fresh.get("vinLookup")) {
        case Some(found: JsonObject) => found
        case _ => return None
    }
    for (key in ["response_text", "data"]) {
        if (let Some(response) <- (lookup.get(key).flatMap { v: JsonValue => v as JsonObject })) {
            if (let Some(car) <- (response.get("car").flatMap { v: JsonValue => v as JsonObject })) {
                return car
            }
        }
    }
    None
}

public func dropVehicleCatalog(db: Db, vin: String): Unit {
    dropAiCache(db, catalogKey(db, vin))
}

func catalogKey(db: Db, vin: String): String {
    "rossko:catalog:${vin}:${sessionFingerprint(db)}"
}

func unitsKey(db: Db, vin: String): String {
    "rossko:units:${vin}:${sessionFingerprint(db)}"
}

func sessionFingerprint(db: Db): String {
    sha256(rosskoAuth(db))[..SESSION_FINGERPRINT_LENGTH]
}

func writeCatalogCache(db: Db, key: String, value: JsonObject): Unit {
    writeAiCache(db, key, value, ttlVariable: "ROSSKO_CATALOG_CACHE_TTL_SECONDS", defaultSeconds: DEFAULT_CATALOG_CACHE_SECONDS)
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
    if (!validCatalogId(value)) {
        throw ApiError(400, "Invalid request", data: jsonOf([("code", JsonString("invalid_${key}"))]))
    }
    value
}

func optionalCatalogId(body: JsonObject, key: String): String {
    if (jsonScalar(body.get(key)).trimAscii() == "") { "" } else { catalogId(body, key) }
}

func imageOf(url: String): JsonValue {
    let source = toSourceResolution(url)
    if (source == "") { JsonNull() } else { JsonString(source) }
}

