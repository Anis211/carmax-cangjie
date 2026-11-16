package carmax_server.services

import std.collection.*
import std.sync.*
import std.time.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.http.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*
import carmax_server.vendors.*

const MAX_PART_NAME = 200
const MAX_NOTES = 500
const MAX_SCANNED_CANDIDATES = 4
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
        router.post("/api/search/catalogSearch", catalogSearch)
    }

    func catalogSearch(request: Request): Response {
        auth.requireAdmin(request)
        let body = request.json()
        let partName = jsonText(body, "partName").trimAscii()
        let vin = jsonText(body, "vin").trimAscii()
        if (partName == "" || (vin == "" && jsonText(body, "mode") != "session_analogs")) {
            return fail(400, "Missing required fields: vin and partName")
        }
        if (jsonText(body, "mode") == "session_analogs") {
            return fail(400, "mode_not_supported")
        }
        let budget = match (body.get("budgetMs")) {
            case Some(n: JsonInt) where n.getValue() > 0 => Some(Duration.millisecond * n.getValue())
            case Some(n: JsonFloat) where n.getValue() > 0.0 => Some(Duration.millisecond * Int64(n.getValue()))
            case _ => None<Duration>
        }
        let catalog = try {
            vehicleCatalog(db, vin)
        } catch (e: VendorError) {
            println("[catalogSearch] catalog failed error_class=${e.code}")
            return catalogSearchFailure(e.code)
        }
        try {
            ok(CatalogSearchRun.live(db, chatAgent(), budget: budget).run(partName, catalog).json())
        } catch (e: Exception) {
            println("[catalogSearch] Part matching error: ${e.message}")
            dropVehicleCatalog(db, vin)
            catalogSearchFailure(match (e) {
                case vendor: VendorError => vendor.code
                case ai: AiError => ai.code
                case _ => ""
            })
        }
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
        let started = MonoTime.now()
        let candidates = ArrayList<OemCandidate>()
        var source = "supplied"
        var diagnostics: JsonValue = JsonNull()
        var neededInfo: JsonValue = JsonNull()
        if (article != "") {
            candidates.add(OemCandidate(article, "", partName, false, "", false, 0, "supplied"))
        } else {
            if (!geminiConfigured()) {
                throw ApiError(503,
                    "OEM resolution is unavailable (GEMINI_API_KEY is not set). Send an article/oem directly to scan for it.")
            }
            let savedCars = match (body.get("car")) {
                case Some(car: JsonObject) => [car]
                case _ => Array<JsonObject>()
            }
            let context = try {
                resolveCarContext(None, savedCars, vin)
            } catch (_: CarDetailsNeeded) {
                return fail(422, "needs_car_details", data: jsonOf([("message", JsonString(
                    "Which car is this for? Send car: { make, model, year } (engine helps) or an article/oem to scan directly."))]))
            }
            let notes = clip(text(body, "notes"), MAX_NOTES) ?? ""
            let (found, searched) = searchOemCandidates(db, context, vin, partName, genaiClient(), extraInfo: notes,
                maxCandidates: MAX_SCANNED_CANDIDATES)
            source = "gemini"
            diagnostics = searched
            neededInfo = match (searched.get("neededInfo")) {
                case Some(text: JsonString) where text.getValue() != "" => text
                case _ => JsonNull()
            }
            if (found.isEmpty()) {
                let reason = match (searched.get("rejected")) {
                    case Some(text: JsonString) => text.getValue()
                    case _ => "no_candidates"
                }
                return ok(jsonOf([("ok", JsonBool(true)), ("resolved", JsonBool(false)), ("reason", JsonString(reason)),
                    ("neededInfo", neededInfo),
                    ("message", JsonString("No OEM number could be resolved for that part and car, so there was nothing to scan for.")),
                    ("elapsedMs", JsonInt((MonoTime.now() - started).toMilliseconds()))]))
            }
            candidates.add(all: found)
        }
        let reports = candidates.toArray() |> map { candidate: OemCandidate =>
            buildAvailabilityReport(candidate.oem, scanArticle(db, candidate.oem, partName: partName))
        } |> collectArray
        ok(jsonOf([("ok", JsonBool(true)), ("resolved", JsonBool(true)),
            ("partName", if (partName == "") { JsonNull() } else { JsonString(partName) }),
            ("vin", if (vin == "") { JsonNull() } else { JsonString(vin) }),
            ("resolution", jsonOf([("source", JsonString(source)),
                ("candidates", JsonArray(candidates |> map { candidate: OemCandidate => (candidate.toJson() as JsonValue).getOrThrow() } |> collectArrayList)),
                ("diagnostics", diagnostics), ("neededInfo", neededInfo)])),
            ("reports", JsonArray(reports |> map { report: AvailabilityReport => (report.toJson() as JsonValue).getOrThrow() } |> collectArrayList)),
            ("summary", summarizeScan(reports)),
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

func catalogSearchFailure(code: String): Response {
    let vinRejected = code == "vin_not_found" || code == "invalid_vin_syntax"
    fail(if (vinRejected) { 422 } else { 500 }, "Failed to match part group", data: jsonOf([("code", JsonString(code))]))
}
