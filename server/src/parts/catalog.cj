package carmax_server.parts

import std.collection.*
import std.time.*
import stdx.encoding.json.*
import carmax_server.util.*
import carmax_server.vendors.*

let ALLOWED_IMAGE_DOMAINS = ["laximo.ru", "rossko.ru"]
let SELECTION_ATTEMPT_TIMEOUT = Duration.second * 30
public let SELECTION_TIMEOUT = Duration.second * 45
const HTTPS_PREFIX = "https://"
const SIZE_PLACEHOLDER = "/%size%/"
const SOURCE_SIZE = "/source/"
const UNITS_LIMIT = 2000
const PARTS_LIMIT = 5000
const IMAGE_POSITIONS_LIMIT = 500
const ID_LIMIT = 128
const TEXT_LIMIT = 512
const URL_LIMIT = 2048

public enum PartSelector {
    | CodeOnImage(String) | Position(Float64, Float64)
}

public class SelectionError <: Exception {
    public SelectionError(public let code: String, public let status: UInt16) {
        super(code)
    }
}

public struct CatalogTarget {
    public CatalogTarget(public let oemCode: String, public let nsiPartId: String) {}
}

public struct CatalogContext {
    public CatalogContext(public let ssd: String, public let unitSsd: String, public let vehicleId: String,
        public let catalogId: String, public let groupId: String, public let parentGroupId: String,
        public let unitId: String) {}
}

public func toSourceResolution(imageUrl: String): String {
    if (!imageUrl.startsWith(HTTPS_PREFIX)) {
        return ""
    }
    let rest = imageUrl[HTTPS_PREFIX.size..]
    var authorityEnd = rest.size
    for ((index, r) in rest.toRuneArray() |> enumerate where (r == r'/' || r == r'?' || r == r'#') && index < authorityEnd) {
        authorityEnd = index
        break
    }
    let authority = String(rest.toRuneArray()[..authorityEnd])
    let host = authority.toAsciiLower()
    if (host == "" || host.contains("@") || host.contains(":") || host.endsWith(".") || host.startsWith("[") ||
        isIpv4Literal(host)) {
        return ""
    }
    if (!(ALLOWED_IMAGE_DOMAINS |> any { domain: String => host == domain || host.endsWith(".${domain}") })) {
        return ""
    }
    let tail = String(rest.toRuneArray()[authorityEnd..])
    let pathEnd = min(tail.indexOf("?") ?? tail.size, tail.indexOf("#") ?? tail.size)
    let path = tail[..pathEnd]
    let resolved = if (path.contains(SIZE_PLACEHOLDER)) { path.replace(SIZE_PLACEHOLDER, SOURCE_SIZE) } else { path }
    "${HTTPS_PREFIX}${host}${if (resolved == "") { "/" } else { resolved }}${tail[pathEnd..]}"
}

public func resolvePartSelector(parts: ArrayList<JsonObject>, unitId: String, selector: PartSelector): CatalogTarget {
    if (unitId == "") {
        throw SelectionError("invalid_selector", 400)
    }
    let found = ArrayList<CatalogTarget>()
    for (part in parts where jsonScalar(part.get("unitId")) == unitId) {
        let oemCode = jsonScalar(part.get("oemCode"))
        let nsiPartId = jsonScalar(part.get("nsiPartId"))
        if (oemCode == "" || nsiPartId == "") {
            continue
        }
        let positions = jsonObjects(part.get("imagePositions"))
        let hit = match (selector) {
            case CodeOnImage(code) =>
                jsonText(part, "codeOnImage") == code || (positions |> any { position: JsonObject => jsonText(position, "code") == code })
            case Position(x, y) => positions |> any { position: JsonObject => contains(position, x, y) }
        }
        if (hit && !(found |> any { target: CatalogTarget => target.oemCode == oemCode && target.nsiPartId == nsiPartId })) {
            found.add(CatalogTarget(oemCode, nsiPartId))
        }
    }
    if (found.isEmpty()) {
        throw SelectionError("selector_not_found", 404)
    }
    if (found.size > 1) {
        throw SelectionError("selector_ambiguous", 409)
    }
    found[0]
}

public func fetchRosskoCatalogSelection(context: CatalogContext, selector: PartSelector, authSession: String,
    deadline!: MonoTime = deadlineIn(SELECTION_TIMEOUT)): (String, CatalogTarget) {
    if (authSession.trimAscii() == "") {
        throw VendorError("missing_auth_session", false)
    }
    let detailsInput = jsonOf([("ssd", context.ssd), ("vehicle_id", context.vehicleId), ("catalog_id", context.catalogId),
        ("group_id", context.groupId), ("parent_group_id", context.parentGroupId), ("auth_session", authSession)])
    let unitInput = jsonOf([("ssd", if (context.unitSsd.trimAscii() == "") { context.ssd } else { context.unitSsd }),
        ("catalog_id", context.catalogId), ("unit_id", context.unitId), ("auth_session", authSession)])
    let secrets = [context.ssd, context.unitSsd, authSession] |> filter { secret: String => secret != "" } |> collectArray
    let details = spawn { innerResponse("rossko_details.py", detailsInput, secrets, deadline) }
    let unitInfo = innerResponse("rossko_unit.py", unitInput, secrets, deadline)
    let units = validUnits(details.get())
    let parts = validParts(unitInfo)
    let unit = units |> filter { candidate: JsonObject => jsonScalar(candidate.get("id")) == context.unitId } |> first
    let meta = unit ?? throw SelectionError("unit_not_found", 404)
    let target = resolvePartSelector(parts, context.unitId, selector)
    let imageUrl = toSourceResolution(jsonText(meta, "imageUrl"))
    if (imageUrl == "") {
        throw SelectionError("unit_image_rejected", 502)
    }
    (imageUrl, target)
}

func jsonOf(fields: Array<(String, String)>): JsonObject {
    let object = JsonObject()
    for ((key, value) in fields) {
        object.put(key, JsonString(value))
    }
    object
}

func innerResponse(script: String, input: JsonObject, secrets: Array<String>, deadline: MonoTime): JsonObject {
    let envelope = callPython(scraper(script), deadline: deadline, timeout: SELECTION_ATTEMPT_TIMEOUT, stdin: input,
        redact: secrets)
    let raw = jsonText(envelope, "response_text")
    if (raw.trimAscii() == "") {
        throw VendorError("unexpected", false)
    }
    try {
        JsonValue.fromStr(raw).asObject()
    } catch (_: Exception) {
        throw VendorError("unexpected", false)
    }
}

func validUnits(payload: JsonObject): ArrayList<JsonObject> {
    let units = contractList(payload, "units", UNITS_LIMIT)
    for (unit in units) {
        expectContract(isIdLike(unit.get("id")))
        checkText(unit, "name", TEXT_LIMIT, nullable: false)
        checkText(unit, "imageUrl", URL_LIMIT, nullable: false)
        checkText(unit, "largeImageUrl", URL_LIMIT, nullable: false)
    }
    units
}

func validParts(payload: JsonObject): ArrayList<JsonObject> {
    let parts = contractList(payload, "parts", PARTS_LIMIT)
    for (part in parts) {
        checkText(part, "name", TEXT_LIMIT, nullable: false)
        checkText(part, "oemCode", ID_LIMIT, nullable: false)
        checkText(part, "nsiPartId", ID_LIMIT, nullable: false)
        checkText(part, "codeOnImage", TEXT_LIMIT, nullable: false)
        expectContract(part.get("unitId").isNone() || isIdLike(part.get("unitId")))
        if (part.get("imagePositions").isSome()) {
            for (position in contractList(part, "imagePositions", IMAGE_POSITIONS_LIMIT)) {
                for (axis in ["x1", "x2", "y1", "y2"]) {
                    expectContract(isNumber(position.get(axis)))
                }
                expectContract(position.get("type").isNone() || isNumber(position.get("type")))
                checkText(position, "code", TEXT_LIMIT, nullable: false)
            }
        }
    }
    parts
}

func contractList(parent: JsonObject, key: String, limit: Int64): ArrayList<JsonObject> {
    let list = match (parent.get(key)) {
        case Some(found: JsonArray) => found
        case _ => throw VendorError("contract_violation", false)
    }
    expectContract(list.size() <= limit)
    let objects = ArrayList<JsonObject>()
    for (item in list.getItems()) {
        objects.add((item as JsonObject) ?? throw VendorError("contract_violation", false))
    }
    objects
}

func expectContract(holds: Bool): Unit {
    if (!holds) {
        throw VendorError("contract_violation", false)
    }
}

func checkText(parent: JsonObject, key: String, limit: Int64, nullable!: Bool): Unit {
    match (parent.get(key)) {
        case None => ()
        case Some(_: JsonNull) => expectContract(nullable)
        case Some(found: JsonString) => expectContract(found.getValue().toRuneArray().size <= limit)
        case Some(_) => expectContract(false)
    }
}

func isIdLike(value: ?JsonValue): Bool {
    match (value) {
        case Some(found: JsonString) => found.getValue().toRuneArray().size <= ID_LIMIT
        case _ => isNumber(value)
    }
}

func isNumber(value: ?JsonValue): Bool {
    match (value) {
        case Some(_: JsonInt) => true
        case Some(found: JsonFloat) => !found.getValue().isNaN() && !found.getValue().isInf()
        case _ => false
    }
}

func contains(position: JsonObject, x: Float64, y: Float64): Bool {
    let axes = ["x1", "x2", "y1", "y2"]
    if (!(axes |> all { axis: String => isNumber(position.get(axis)) })) {
        return false
    }
    let bound = { axis: String => numeric(position.get(axis).getOrThrow()) }
    x >= bound("x1") && x <= bound("x2") && y >= bound("y1") && y <= bound("y2")
}

func isIpv4Literal(host: String): Bool {
    let octets = host.split(".")
    octets.size == 4 && (octets |> all { octet: String =>
        octet.size >= 1 && octet.size <= 3 && (octet.toRuneArray() |> all { r: Rune => r.isAsciiNumber() })
    })
}
