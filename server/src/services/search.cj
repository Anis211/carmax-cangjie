package carmax_server.services

import std.collection.*
import std.sync.*
import std.time.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*
import carmax_server.vendors.*

const MAX_PART_NAME = 200
const VIN_LENGTH = 17
const MAX_SSD_LENGTH = 8192
const MAX_IDENTIFIER_LENGTH = 128
const MAX_IMAGE_COORDINATE = 20_000.0
const CATALOG_REQUESTS_PER_WINDOW = 30
const MAX_CONCURRENT_CATALOG_JOBS = 4
const CAPACITY_RETRY_SECONDS = 5
const MAX_VIN_ATTRIBUTES = 64
const MAX_ATTRIBUTE_VALUE = 512
const MAX_ATTRIBUTE_NAME = 256
const MAX_DROPPED_IN_RESPONSE = 200
let VERIFY_TIMEOUT = Duration.minute
let CATALOG_WINDOW = Duration.minute

class CatalogGuard {
    let lock = Mutex()
    let quota = FixedWindowLimiter(CATALOG_REQUESTS_PER_WINDOW, CATALOG_WINDOW)
    var jobs = 0

    func acquire(principal: String): ?(String, Int64) {
        if (let Some(retryAfter) <- quota.check(principal)) {
            return ("rate_limited", retryAfter)
        }
        synchronized(lock) {
            if (jobs >= MAX_CONCURRENT_CATALOG_JOBS) {
                return ("capacity_exhausted", CAPACITY_RETRY_SECONDS)
            }
            jobs++
            None
        }
    }

    func release(): Unit {
        synchronized(lock) {
            jobs = max(0, jobs - 1)
        }
    }
}

public class Search {
    let catalogGuard = CatalogGuard()

    public Search(let db: Db, let auth: Auth) {}

    public func register(router: Router): Unit {
        router.post("/api/search/warehouse-availability", warehouseAvailability)
        router.post("/api/search/resolveCatalogPart", resolveCatalogPart)
        router.post("/api/search/verifyAnalogCompatibility", verifyAnalogCompatibility)
    }

    func verifyAnalogCompatibility(request: Request): Response {
        let session = auth.requireAdmin(request)
        let body = request.json()
        if (body.containsKey("oemCode") || body.containsKey("nsiPartId")) {
            throw ApiError(400, "caller_target_rejected")
        }
        let (context, selector) = catalogSelectionRequest(body) ?? throw ApiError(400, "invalid_request")
        let vinCar = validVinCar(body.get("vinCar")) ?? throw ApiError(400, "invalid_request")
        let principal = session.user.phone ?? session.user.id.toString()
        if (let Some((refusal, retryAfter)) <- catalogGuard.acquire(principal)) {
            return fail(429, refusal, data: jsonOf([("retryable", JsonBool(true)), ("retry_after_seconds", JsonInt(retryAfter))]))
        }
        let deadline = deadlineIn(VERIFY_TIMEOUT)
        try {
            let (_, target) = fetchRosskoCatalogSelection(context, selector, rosskoAuth(db), deadline: deadline)
            let bundle = rosskoProductCard(db, target.nsiPartId, deadline: deadline)
            let crosses = match (bundle.get("crosses")) {
                case Some(found: JsonObject) => found
                case _ => JsonObject()
            }
            let result = runVerification(db, target.oemCode, flattenAnalogCandidates(crosses), mapVinCarToClientCar(vinCar),
                deadline)
            let shown = result.dropped.toArray()[..min(result.dropped.size, MAX_DROPPED_IN_RESPONSE)]
            ok(jsonOf([("target", jsonOf([("oemCode", JsonString(target.oemCode)), ("nsiPartId", JsonString(target.nsiPartId))])),
                ("verified", JsonArray(result.kept |> map { candidate: AnalogCandidate => (candidate.toJson() as JsonValue).getOrThrow() } |> collectArrayList)),
                ("dropped", JsonArray(shown |> map { candidate: AnalogCandidate => (candidate.toJson() as JsonValue).getOrThrow() } |> collectArrayList)),
                ("droppedTotal", JsonInt(result.dropped.size)),
                ("droppedTruncated", JsonBool(result.dropped.size > MAX_DROPPED_IN_RESPONSE))]))
        } catch (e: SelectionError) {
            fail(e.status, e.code)
        } catch (e: VendorError) {
            println("[VerifyAnalogCompatibility] failed error_class=${e.code}")
            fail(502, "Compatibility verification failed", data: jsonOf([("error_class", JsonString(e.code)),
                ("retryable", JsonBool(e.retryable))]))
        } finally {
            catalogGuard.release()
        }
    }

    func resolveCatalogPart(request: Request): Response {
        let session = auth.requireAdmin(request)
        let (context, selector) = catalogSelectionRequest(request.json()) ?? throw ApiError(400, "invalid_request")
        let principal = session.user.phone ?? session.user.id.toString()
        if (let Some((refusal, retryAfter)) <- catalogGuard.acquire(principal)) {
            return fail(429, refusal, data: jsonOf([("retryable", JsonBool(true)), ("retry_after_seconds", JsonInt(retryAfter))]))
        }
        try {
            let (imageUrl, target) = fetchRosskoCatalogSelection(context, selector, rosskoAuth(db))
            ok(jsonOf([("imageUrl", JsonString(imageUrl)), ("target", jsonOf([("oemCode", JsonString(target.oemCode)),
                ("nsiPartId", JsonString(target.nsiPartId))]))]))
        } catch (e: SelectionError) {
            fail(e.status, e.code)
        } catch (e: VendorError) {
            println("[ResolveCatalogPart] failed error_class=${e.code}")
            fail(502, "Catalog selection failed", data: jsonOf([("error_class", JsonString(e.code)),
                ("retryable", JsonBool(e.retryable))]))
        } finally {
            catalogGuard.release()
        }
    }

    func warehouseAvailability(request: Request): Response {
        auth.requireUser(request)
        let body = request.json()
        let partName = clip(text(body, "partName"), MAX_PART_NAME) ?? ""
        let vin = clip(text(body, "vin").toAsciiUpper(), VIN_LENGTH) ?? ""
        let article = (if (text(body, "article") != "") { text(body, "article") } else { text(body, "oem") }).trimAscii()
        if (article == "" && partName == "") {
            throw ApiError(400, "Provide an article/oem, or a partName to resolve one.")
        }
        if (article != "" && !looksLikeArticle(article)) {
            throw ApiError(400, "That article is not a part-number shape.")
        }
        if (article == "") {
            throw ApiError(503,
                "OEM resolution is unavailable (GEMINI_API_KEY is not set). Send an article/oem directly to scan for it.")
        }
        let started = MonoTime.now()
        let candidate = jsonOf([("oem", JsonString(article)), ("superseded", JsonBool(false)), ("grounded", JsonBool(false)),
            ("reason", JsonNull()), ("source", JsonString("supplied"))])
        let report = buildAvailabilityReport(article, scanArticle(db, article, partName: partName))
        ok(jsonOf([("ok", JsonBool(true)), ("resolved", JsonBool(true)),
            ("partName", if (partName == "") { JsonNull() } else { JsonString(partName) }),
            ("vin", if (vin == "") { JsonNull() } else { JsonString(vin) }),
            ("resolution", jsonOf([("source", JsonString("supplied")), ("candidates", JsonArray([candidate])),
                ("diagnostics", JsonNull()), ("neededInfo", JsonNull())])),
            ("reports", JsonArray([report.toJson()])), ("summary", summarizeScan([report])),
            ("vendorsScanned", JsonArray(SCAN_VENDORS |> map { vendor: String => (JsonString(vendor) as JsonValue).getOrThrow() } |> collectArrayList)),
            ("elapsedMs", JsonInt((MonoTime.now() - started).toMilliseconds()))]))
    }
}

func catalogSelectionRequest(body: JsonObject): ?(CatalogContext, PartSelector) {
    let ssd = opaqueToken(body.get("ssd")) ?? return None
    let unitSsd = optionalField(body, "unitSsd", opaqueToken) ?? return None
    let vehicleId = identifier(body.get("vehicleId")) ?? return None
    let catalogId = identifier(body.get("catalogId")) ?? return None
    let groupId = identifier(body.get("groupId")) ?? return None
    let parentGroupId = optionalField(body, "parentGroupId", identifier) ?? return None
    let unitId = identifier(body.get("unitId")) ?? return None
    let code = optionalField(body, "codeOnImage", { value: ?JsonValue => boundedTrim(value, MAX_IDENTIFIER_LENGTH) }) ?? return None
    let position = match (body.get("position")) {
        case None => Some(None<PartSelector>)
        case Some(found: JsonObject) where found.getFields().size == 2 =>
            match ((coordinate(found.get("x")), coordinate(found.get("y")))) {
                case (Some(x), Some(y)) => Some(Some(Position(x, y)))
                case _ => None<?PartSelector>
            }
        case _ => None<?PartSelector>
    }
    let selector = match ((code, position ?? return None)) {
        case (Some(text), None) => CodeOnImage(text)
        case (None, Some(point)) => point
        case _ => return None
    }
    (CatalogContext(ssd, unitSsd ?? "", vehicleId, catalogId, groupId, parentGroupId ?? "", unitId), selector)
}

func optionalField(body: JsonObject, key: String, parse: (?JsonValue) -> ?String): ??String {
    match (body.get(key)) {
        case None => Some(None<String>)
        case found => parse(found).map { value: String => Some(value) }
    }
}

func boundedTrim(value: ?JsonValue, limit: Int64): ?String {
    match (value) {
        case Some(found: JsonString) =>
            let trimmed = found.getValue().trimAscii()
            if (trimmed.size >= 1 && trimmed.toRuneArray().size <= limit) { trimmed } else { None }
        case _ => None
    }
}

func opaqueToken(value: ?JsonValue): ?String {
    boundedTrim(value, MAX_SSD_LENGTH).flatMap { token: String =>
        if (token.toArray() |> all { b: Byte => b >= 0x21 && b <= 0x7E }) { token } else { None }
    }
}

func identifier(value: ?JsonValue): ?String {
    boundedTrim(value, MAX_IDENTIFIER_LENGTH).flatMap { id: String =>
        if (id.toRuneArray() |> all { r: Rune => r.isAsciiLetter() || r.isAsciiNumber() || r == r'.' || r == r'_' || r == r'-' }) {
            id
        } else {
            None
        }
    }
}

func coordinate(value: ?JsonValue): ?Float64 {
    let number = match (value) {
        case Some(found: JsonInt) => Float64(found.getValue())
        case Some(found: JsonFloat) => found.getValue()
        case _ => return None
    }
    if (number.isNaN() || number.isInf() || number < -MAX_IMAGE_COORDINATE || number > MAX_IMAGE_COORDINATE) {
        None
    } else {
        number
    }
}

func validVinCar(value: ?JsonValue): ?JsonObject {
    let car = match (value) {
        case Some(found: JsonObject) => found
        case _ => return None
    }
    let brand = boundedTrim(car.get("brand"), MAX_IDENTIFIER_LENGTH) ?? return None
    let name = boundedTrim(car.get("name"), MAX_IDENTIFIER_LENGTH) ?? return None
    let clean = JsonObject()
    clean.put("brand", JsonString(brand))
    clean.put("name", JsonString(name))
    match (car.get("attributes")) {
        case None => ()
        case Some(list: JsonArray) where list.size() <= MAX_VIN_ATTRIBUTES =>
            let attributes = ArrayList<JsonValue>()
            for (item in list.getItems()) {
                let attribute = (item as JsonObject) ?? return None
                if (!fitsText(attribute.get("key"), MAX_IDENTIFIER_LENGTH, required: true) ||
                    !fitsText(attribute.get("value"), MAX_ATTRIBUTE_VALUE, required: false) ||
                    !fitsText(attribute.get("name"), MAX_ATTRIBUTE_NAME, required: false)) {
                    return None
                }
                attributes.add(attribute)
            }
            clean.put("attributes", JsonArray(attributes))
        case _ => return None
    }
    clean
}

func fitsText(value: ?JsonValue, limit: Int64, required!: Bool): Bool {
    match (value) {
        case None => !required
        case Some(found: JsonString) => found.getValue().toRuneArray().size <= limit
        case _ => false
    }
}
