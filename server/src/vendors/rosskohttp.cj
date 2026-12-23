package carmax_server.vendors

import std.collection.*
import std.env.*
import std.time.*
import stdx.encoding.json.*
import carmax_server.integrations.*
import carmax_server.util.*

const ROSSKO_ORIGIN = "https://ns.rossko.ru"
const ROSSKO_REFERER = "https://ns.rossko.ru/"
const OEM_CATALOG = "https://oem-catalog.rossko.ru/api"
const SEARCH_RESULT = "https://searchresult.rossko.ru/api/Search"
const PRODUCT_CARD_API = "https://productcard.rossko.ru/api/Product"
const MOBILE_UA = "Mozilla/5.0 (Linux; Android 6.0; Nexus 5 Build/MRA58N) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Mobile Safari/537.36"
const DESKTOP_UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
const CATALOG_ACCEPT_LANGUAGE = "zh-CN,zh-TW;q=0.9,zh;q=0.8,en-US;q=0.7,en;q=0.6,ru;q=0.5,kk;q=0.4"
const JSON_ACCEPT = "application/json, text/plain, */*"
const CATALOG_ADDRESS_GUID = "432e97fb-61a7-2fb8-4cf8-167af30cc583"
const CATALOG_CURRENCY = "398"
const CATALOG_DELIVERY = "000000002"
const DEFAULT_SEARCH_SID = "9d4ef8b18226f3324534a1c40f136918"
const ROSSKO_RETRY_TIMES = 2
const ROSSKO_MAX_RESPONSE_BYTES = 8 * 1024 * 1024
const ROSSKO_MAX_VALUE_BYTES = 64 * 1024
const ROSSKO_MAX_LIST_ITEMS = 10_000
const ROSSKO_MAX_STRING_CHARS = 8192
const HTTP_OK: UInt16 = 200
let ROSSKO_RETRY_CODES: Array<UInt16> = [500, 502, 503, 504, 522, 524, 408, 429]
let ROSSKO_HTTP_SCRIPTS = ["rossko_vin.py", "rossko_categories.py", "rossko_groups.py", "rossko_unit.py", "rossko_details.py",
    "rossko_link.py", "rossko_analogs.py", "rossko_productcard.py"]
let GENUINE_ANALOG_CROSS_TYPES = ["replacement", "pairdetail"]
let CROSSES_OBJECT_BUCKETS = ["originals", "crosses", "includedInAggregates", "aggregates", "pair", "kits", "includedInKits",
    "repairKits", "allCrosses"]
let CROSSES_STRING_BUCKETS = ["availableOnRossko", "brandList"]

public class RosskoReply {
    public RosskoReply(public let status: UInt16, public let body: String) {}
}

public class RosskoRequest {
    public RosskoRequest(public let url: String, public let headers: Array<(String, String)>, public let timeout: Duration) {}
}

public var rosskoTransport: (RosskoRequest) -> RosskoReply = { request: RosskoRequest =>
    let reply = getBytes(request.url, request.headers, ROSSKO_MAX_RESPONSE_BYTES, request.timeout)
    if (reply.bytes.size > ROSSKO_MAX_RESPONSE_BYTES) {
        throw VendorError("output_too_large", false)
    }
    RosskoReply(reply.status, String.fromUtf8(reply.bytes))
}

func searchSid(): String {
    let configured = (getVariable("ROSSKO_SID") ?? "").trimAscii()
    if (configured == "") { DEFAULT_SEARCH_SID } else { configured }
}

func addressGuid(): String {
    let configured = (getVariable("ROSSKO_ADDRESS_GUID") ?? "").trimAscii()
    if (configured == "") { CATALOG_ADDRESS_GUID } else { configured }
}

func percentEncode(value: String): String {
    let out = StringBuilder()
    for (byte in value.toArray()) {
        let rune = Rune(UInt32(byte))
        if (byte == 0x20u8) {
            out.append("+")
        } else if (byte < 0x80u8 && (rune.isAsciiLetter() || rune.isAsciiNumber() || "_.-~".contains(String(rune)))) {
            out.append(rune)
        } else {
            let hex = "0123456789ABCDEF".toRuneArray()
            out.append("%")
            out.append(hex[Int64(byte >> 4)])
            out.append(hex[Int64(byte & 0x0Fu8)])
        }
    }
    out.toString()
}

func rosskoUrl(base: String, params: Array<(String, String)>): String {
    "${base}?${urlencode(params)}"
}

func urlencode(params: Array<(String, String)>): String {
    String.join(params |> map { pair: (String, String) => "${percentEncode(pair[0])}=${percentEncode(pair[1])}" } |>
        collectArray, delimiter: "&")
}

func failureDocument(error: String, retryable: Bool): JsonObject {
    jsonObjectOf([("ok", JsonBool(false)), ("error", JsonString(error)), ("retryable", JsonBool(retryable))])
}

func settleRossko(document: JsonObject): JsonObject {
    parseContract(document.toString())
}

func classifyHttpStatus(status: UInt16): JsonObject {
    if (status == 401 || status == 403) {
        failureDocument("auth_expired", false)
    } else if (status == 429) {
        failureDocument("rate_limited", true)
    } else if (status >= 500) {
        failureDocument("network", true)
    } else {
        failureDocument("unexpected", false)
    }
}

func inputText(input: JsonObject, name: String): ?String {
    match (input.get(name)) {
        case Some(text: JsonString) => text.getValue()
        case Some(_: JsonNull) | None => None
        case _ => throw VendorError("malformed_stdin_payload", false)
    }
}

func requireInput(input: JsonObject, names: Array<String>): Unit {
    for (name in names) {
        let value = inputText(input, name) ?? ""
        if (value.trimAscii() == "") {
            settleRossko(failureDocument("missing_stdin_field", false))
        }
        if (value.size > ROSSKO_MAX_VALUE_BYTES) {
            settleRossko(failureDocument("stdin_field_too_large", false))
        }
    }
}

func field(input: JsonObject, name: String): String {
    let value = inputText(input, name) ?? ""
    if (value.size > ROSSKO_MAX_VALUE_BYTES) {
        settleRossko(failureDocument("stdin_field_too_large", false))
    }
    value
}

class RosskoAttempt {
    RosskoAttempt(let deadline: MonoTime, let attemptDeadline: MonoTime) {}

    func get(url: String, headers: Array<(String, String)>, label: String): ?RosskoReply {
        var attempt = 0
        while (true) {
            let left = remaining(attemptDeadline)
            if (left <= Duration.Zero) {
                throw if (remaining(deadline) <= Duration.Zero) {
                    VendorError("deadline_exceeded", false)
                } else {
                    VendorError("network", true)
                }
            }
            let started = MonoTime.now()
            let reply = try {
                Some(rosskoTransport(RosskoRequest(url, headers, left)))
            } catch (e: VendorError) {
                throw e
            } catch (e: Exception) {
                println("[RosskoHttp] ${label} network_error ms=${(MonoTime.now() - started).toMilliseconds()} try=${attempt + 1}")
                None<RosskoReply>
            }
            match (reply) {
                case Some(found) =>
                    println("[RosskoHttp] ${label} status=${found.status} bytes=${found.body.size} ms=" +
                        "${(MonoTime.now() - started).toMilliseconds()}${if (attempt > 0) { " try=${attempt + 1}" } else { "" }}")
                    if (!(ROSSKO_RETRY_CODES.contains(found.status) && attempt < ROSSKO_RETRY_TIMES &&
                        remaining(attemptDeadline) > Duration.Zero)) {
                        return found
                    }
                case None =>
                    if (attempt >= ROSSKO_RETRY_TIMES || remaining(attemptDeadline) <= Duration.Zero) {
                        return None
                    }
            }
            attempt++
        }
        None
    }
}

func rosskoAttempt(deadline: MonoTime, timeout: ?Duration): RosskoAttempt {
    let left = remaining(deadline)
    if (left <= Duration.Zero) {
        throw VendorError("deadline_exceeded", false)
    }
    RosskoAttempt(deadline, MonoTime.now() + min(timeout ?? left, left))
}

func vinHeaders(session: String): Array<(String, String)> {
    [("User-Agent", MOBILE_UA), ("Accept", JSON_ACCEPT), ("Accept-Language", "en"), ("Referer", ROSSKO_REFERER),
        ("Origin", ROSSKO_ORIGIN), ("Authorization-Domain", ROSSKO_ORIGIN), ("Authorization-Session", session),
        ("Source", "frontend")]
}

func categoriesHeaders(session: String): Array<(String, String)> {
    let headers = ArrayList<(String, String)>([("User-Agent", MOBILE_UA), ("Accept", JSON_ACCEPT), ("Referer", ROSSKO_REFERER),
        ("Origin", ROSSKO_ORIGIN), ("Authorization-Domain", ROSSKO_ORIGIN), ("Source", "frontend"),
        ("Accept-Language", CATALOG_ACCEPT_LANGUAGE)])
    if (session.trimAscii() != "" && session != "undefined") {
        headers.add(("Authorization-Session", session.trimAscii()))
    }
    headers.toArray()
}

func oemCatalogHeaders(session: String): Array<(String, String)> {
    [("User-Agent", MOBILE_UA), ("Accept", JSON_ACCEPT), ("Referer", ROSSKO_REFERER), ("Origin", ROSSKO_ORIGIN),
        ("Authorization-Domain", ROSSKO_ORIGIN), ("Authorization-Session", session), ("Source", "frontend"),
        ("Accept-Language", CATALOG_ACCEPT_LANGUAGE)]
}

func searchHeaders(session: String): Array<(String, String)> {
    [("User-Agent", DESKTOP_UA), ("Accept", JSON_ACCEPT), ("Accept-Language", "en-US,en;q=0.9"), ("Referer", ROSSKO_REFERER),
        ("Origin", ROSSKO_ORIGIN), ("Authorization-Domain", ROSSKO_ORIGIN), ("Authorization-Session", session),
        ("Sec-Fetch-Site", "same-site"), ("Sec-Fetch-Mode", "cors"), ("Sec-Fetch-Dest", "empty")]
}

func productHeaders(session: String, accept!: String = JSON_ACCEPT): Array<(String, String)> {
    [("User-Agent", DESKTOP_UA), ("Accept", accept), ("Accept-Language", "en-US,en;q=0.9"), ("Referer", ROSSKO_REFERER),
        ("Origin", ROSSKO_ORIGIN), ("Authorization-Domain", ROSSKO_ORIGIN), ("Authorization-Session", session),
        ("Source", "frontend"), ("Sec-Fetch-Site", "same-site"), ("Sec-Fetch-Mode", "cors"), ("Sec-Fetch-Dest", "empty")]
}

func crossesParams(): Array<(String, String)> {
    [("CurrencyCode", "398"), ("uin", ""), ("extendedCrosses", "false"), ("includeRepairKits", "false"),
        ("tariffTimings", "true"), ("filterBySelectedStock", ""), ("newCart", "true"), ("addressGuid", addressGuid()),
        ("deliveryType", "000000002"), ("searchByCategory", "true")]
}

func catalogEnvelope(url: String, reply: RosskoReply): JsonObject {
    jsonObjectOf([("ok", JsonBool(reply.status == HTTP_OK)), ("url", JsonString(url)), ("status_code", JsonInt(Int64(reply.status))),
        ("response_text", JsonString(reply.body)), ("cookies", JsonArray()), ("cookie_jar", JsonObject())])
}

func catalogErrback(url: String): JsonObject {
    jsonObjectOf([("ok", JsonBool(false)), ("url", JsonString(url)), ("status_code", JsonNull()), ("response_text", JsonNull()),
        ("cookies", JsonArray()), ("cookie_jar", JsonObject()), ("error", JsonString("network"))])
}

public func rosskoVinDocument(input: JsonObject, deadline: MonoTime, timeout: ?Duration): JsonObject {
    requireInput(input, ["vin", "auth_session"])
    let url = rosskoUrl("${OEM_CATALOG}/Search", [("query", field(input, "vin"))])
    let reply = rosskoAttempt(deadline, timeout).get(url, vinHeaders(field(input, "auth_session")), "vin") ??
        return catalogErrback(url)
    if (reply.status == HTTP_OK) {
        return catalogEnvelope(url, reply)
    }
    let document = catalogEnvelope(url, reply)
    let notFound = reply.status == 204 || reply.status == 404
    document.put("error", JsonString("HTTP ${reply.status}"))
    document.put("retryable", JsonBool(!notFound))
    if (notFound) {
        document.put("reason", JsonString("vin_not_found"))
    }
    document
}

func oemCatalogPage(url: String, headers: Array<(String, String)>, label: String, deadline: MonoTime, timeout: ?Duration,
    markErrors!: Bool = true): JsonObject {
    let reply = rosskoAttempt(deadline, timeout).get(url, headers, label) ?? return settleRossko(catalogErrback(url))
    let document = catalogEnvelope(url, reply)
    if (markErrors && reply.status != HTTP_OK) {
        document.put("error", JsonString("HTTP ${reply.status}"))
    }
    settleRossko(document)
}

func rosskoCategories(input: JsonObject, deadline: MonoTime, timeout: ?Duration): JsonObject {
    requireInput(input, ["ssd", "catalog_id", "vehicle_id", "auth_session"])
    let url = rosskoUrl("${OEM_CATALOG}/catalog/categories", [("ssd", field(input, "ssd")), ("catalogId", field(input, "catalog_id")),
        ("vehicleId", field(input, "vehicle_id")), ("catalogType", "LightWeight")])
    oemCatalogPage(url, categoriesHeaders(field(input, "auth_session")), "categories", deadline, timeout)
}

func rosskoGroups(input: JsonObject, deadline: MonoTime, timeout: ?Duration): JsonObject {
    requireInput(input, ["ssd", "catalog_id", "vehicle_id", "catalog_aggregator", "auth_session"])
    let url = rosskoUrl("${OEM_CATALOG}/catalog/quick/groups", [("ssd", field(input, "ssd")),
        ("catalogId", field(input, "catalog_id")), ("vehicleId", field(input, "vehicle_id")), ("catalogType", "LightWeight"),
        ("catalogAggregator", field(input, "catalog_aggregator"))])
    oemCatalogPage(url, oemCatalogHeaders(field(input, "auth_session")), "groups", deadline, timeout)
}

func rosskoUnitInfo(input: JsonObject, deadline: MonoTime, timeout: ?Duration): JsonObject {
    requireInput(input, ["ssd", "catalog_id", "unit_id", "auth_session"])
    let url = rosskoUrl("${OEM_CATALOG}/unit/info", [("catalogId", field(input, "catalog_id")), ("ssd", field(input, "ssd")),
        ("unitId", field(input, "unit_id")), ("deliveryType", CATALOG_DELIVERY), ("currencyCode", CATALOG_CURRENCY),
        ("addressGuid", CATALOG_ADDRESS_GUID), ("catalogType", "LightWeight"), ("catalogAggregator", "Laximo")])
    oemCatalogPage(url, oemCatalogHeaders(field(input, "auth_session")), "unit", deadline, timeout)
}

func rosskoUnitDetails(input: JsonObject, deadline: MonoTime, timeout: ?Duration): JsonObject {
    requireInput(input, ["ssd", "vehicle_id", "catalog_id", "group_id", "auth_session"])
    let url = rosskoUrl("${OEM_CATALOG}/catalog/quick/detail", [("ssd", field(input, "ssd")),
        ("vehicleId", field(input, "vehicle_id")), ("catalogId", field(input, "catalog_id")), ("groupId", field(input, "group_id")),
        ("currencyCode", CATALOG_CURRENCY), ("deliveryType", CATALOG_DELIVERY), ("addressGuid", CATALOG_ADDRESS_GUID),
        ("catalogType", "LightWeight"), ("catalogAggregator", "Laximo"), ("acatTypeId", ""),
        ("parentGroupId", field(input, "parent_group_id"))])
    oemCatalogPage(url, oemCatalogHeaders(field(input, "auth_session")), "details", deadline, timeout, markErrors: false)
}

func isJsonObject(value: ?JsonValue): Bool {
    match (value) {
        case Some(_: JsonObject) => true
        case _ => false
    }
}

func strippedText(value: ?JsonValue): String {
    match (value) {
        case Some(text: JsonString) => text.getValue().trimAscii()
        case Some(_: JsonNull) | None => ""
        case Some(flag: JsonBool) where !flag.getValue() => ""
        case Some(number: JsonInt) where number.getValue() == 0 => ""
        case _ => throw VendorError("shape", false)
    }
}

func listOrEmpty(container: JsonObject, key: String): ArrayList<JsonValue> {
    match (container.get(key)) {
        case Some(_: JsonNull) | None => ArrayList<JsonValue>()
        case Some(list: JsonArray) => list.getItems()
        case _ => throw VendorError("shape", false)
    }
}

public func rosskoSearchByArticle(candidates: Array<String>, session: String, deadline: MonoTime, timeout: ?Duration): JsonObject {
    let wanted = candidates |> map { value: String => value.trimAscii() } |> filter { value: String => value != "" } |>
        collectArray
    if (wanted.isEmpty()) {
        settleRossko(failureDocument("missing_args", false))
    }
    let attempt = rosskoAttempt(deadline, timeout)
    for (candidate in wanted) {
        let url = rosskoUrl("${SEARCH_RESULT}", [("searchString", candidate), ("CurrencyCode", "398"), ("tariffTimings", "true"),
            ("addressGuid", addressGuid()), ("deliveryType", "000000002"), ("newCart", "true"), ("isFullTextSearch", "false"),
            ("sid", searchSid()), ("oemCatalog", "true")])
        let reply = attempt.get(url, searchHeaders(session), "search") ?? return settleRossko(failureDocument("network", true))
        if (!(reply.status >= 200 && reply.status < 300)) {
            return settleRossko(classifyHttpStatus(reply.status))
        }
        let products = try {
            searchProducts(reply.body)
        } catch (_: Exception) {
            return settleRossko(failureDocument("unexpected", false))
        }
        if (!products.isEmpty()) {
            return settleRossko(jsonObjectOf([("ok", JsonBool(true)), ("products", JsonArray(products))]))
        }
    }
    settleRossko(jsonObjectOf([("ok", JsonBool(true)), ("products", JsonArray())]))
}

func searchProducts(body: String): ArrayList<JsonValue> {
    let data = (JsonValue.fromStr(body) as JsonObject) ?? throw VendorError("shape", false)
    let products = ArrayList<JsonValue>()
    for (group in listOrEmpty(data, "results")) {
        let rows = listOrEmpty((group as JsonObject) ?? throw VendorError("shape", false), "searchResults")
        for (row in rows) {
            let product = (row as JsonObject) ?? throw VendorError("shape", false)
            products.add(jsonObjectOf([("name", JsonString(strippedText(product.get("goodsName")))),
                ("brand", JsonString(strippedText(product.get("brandName")))), ("id", JsonString(strippedText(product.get("id")))),
                ("article", JsonString(strippedText(product.get("article")))),
                ("stocks", match (product.get("stocks")) {
                    case Some(stocks: JsonArray) => stocks
                    case _ => JsonArray()
                })]))
        }
    }
    products
}

func crossText(value: ?JsonValue): String {
    match (value) {
        case Some(text: JsonString) => text.getValue()
        case Some(number: JsonInt) where number.getValue() != 0 => number.getValue().toString()
        case Some(flag: JsonBool) where flag.getValue() => "True"
        case _ => ""
    }
}

func crossKey(cross: JsonObject): String {
    let guid = crossText(cross.get("guid")).trimAscii()
    if (guid != "") {
        return "guid:${guid}"
    }
    "bp:${crossText(cross.get("brandName")).trimAscii().toAsciiLower()}:${crossText(cross.get("partNumber")).trimAscii().toAsciiLower()}"
}

public func collectCrosses(data: JsonObject): Array<JsonObject> {
    let result = ArrayList<JsonObject>()
    let seen = HashSet<String>()
    for (bucket in ["allCrosses", "crosses"]) {
        let entries = match (data.get(bucket)) {
            case Some(list: JsonArray) => list.getItems()
            case _ => continue
        }
        for (entry in entries) {
            let cross = (entry as JsonObject) ?? continue
            if (!GENUINE_ANALOG_CROSS_TYPES.contains(crossText(cross.get("crossType")).trimAscii().toAsciiLower())) {
                continue
            }
            if (seen.add(crossKey(cross))) {
                result.add(cross)
            }
        }
    }
    result.toArray()
}

func orNull(value: ?JsonValue): JsonValue {
    value ?? JsonNull()
}

public func rosskoAnalogs(productId: String, session: String, deadline: MonoTime, timeout: ?Duration): JsonObject {
    let id = productId.trimAscii()
    if (id == "") {
        settleRossko(failureDocument("missing_args", false))
    }
    let url = rosskoUrl("${PRODUCT_CARD_API}/Crosses/${id}", crossesParams())
    let reply = rosskoAttempt(deadline, timeout).get(url, productHeaders(session, accept: "*/*"), "analogs") ??
        return settleRossko(failureDocument("network", true))
    if (!(reply.status >= 200 && reply.status < 300)) {
        return settleRossko(classifyHttpStatus(reply.status))
    }
    let data = match (try { JsonValue.fromStr(reply.body) } catch (_: Exception) { JsonNull() }) {
        case found: JsonObject => found
        case _ => return settleRossko(failureDocument("unexpected", false))
    }
    let analogs = collectCrosses(data) |> map { cross: JsonObject =>
        (jsonObjectOf([("original_id", JsonString(id)), ("article", orNull(cross.get("partNumber"))),
            ("brand", orNull(cross.get("brandName"))), ("name", orNull(cross.get("goodsName"))),
            ("cross_type", orNull(cross.get("crossType"))), ("guid", orNull(cross.get("guid"))),
            ("market_group_name", orNull(cross.get("marketGroupName"))), ("stocks", match (cross.get("stocks")) {
                case Some(stocks: JsonArray) => stocks
                case _ => JsonArray()
            }), ("source", JsonString("crosses_api"))]) as JsonValue).getOrThrow()
    } |> collectArrayList
    settleRossko(jsonObjectOf([("ok", JsonBool(true)), ("analogs", JsonArray(analogs))]))
}

func optionalShapeList(container: JsonObject, key: String): JsonArray {
    match (container.get(key)) {
        case Some(_: JsonNull) | None => JsonArray()
        case Some(list: JsonArray) where list.size() <= ROSSKO_MAX_LIST_ITEMS => list
        case _ => throw VendorError("shape", false)
    }
}

func optionalShapeText(container: JsonObject, key: String): JsonValue {
    match (container.get(key)) {
        case Some(_: JsonNull) | None => JsonNull()
        case Some(text: JsonString) where text.getValue().toRuneArray().size <= ROSSKO_MAX_STRING_CHARS => text
        case _ => throw VendorError("shape", false)
    }
}

public func parseCardPayload(raw: JsonValue): JsonObject {
    let card = (raw as JsonObject) ?? throw VendorError("shape", false)
    let mainPart = match (card.get("mainPart")) {
        case Some(found: JsonObject) => found
        case _ => throw VendorError("shape", false)
    }
    let characteristics = optionalShapeList(mainPart, "characteristics")
    for (entry in characteristics.getItems()) {
        let item = (entry as JsonObject) ?? throw VendorError("shape", false)
        optionalShapeText(item, "name")
        optionalShapeText(item, "value")
    }
    let stocks = optionalShapeList(mainPart, "stocks")
    for (entry in stocks.getItems() where !(entry is JsonObject)) {
        throw VendorError("shape", false)
    }
    let flag = { key: String => JsonBool(match (mainPart.get(key)) {
        case Some(found: JsonBool) => found.getValue()
        case _ => false
    }) }
    jsonObjectOf([("mainPart", jsonObjectOf([("crossType", orNull(mainPart.get("crossType"))),
        ("brandName", optionalShapeText(mainPart, "brandName")), ("partNumber", optionalShapeText(mainPart, "partNumber")),
        ("guid", optionalShapeText(mainPart, "guid")), ("marketGroupName", optionalShapeText(mainPart, "marketGroupName")),
        ("goodsName", optionalShapeText(mainPart, "goodsName")), ("unit", optionalShapeText(mainPart, "unit")),
        ("isOriginal", flag("isOriginal")), ("hasImages", flag("hasImages")), ("hasCarsApplicability", flag("hasCarsApplicability")),
        ("images", optionalShapeList(mainPart, "images")), ("characteristics", characteristics), ("stocks", stocks)]))])
}

public func parseCrossesPayload(raw: JsonValue): JsonObject {
    let data = (raw as JsonObject) ?? throw VendorError("shape", false)
    let result = JsonObject()
    for (key in CROSSES_OBJECT_BUCKETS) {
        let entries = optionalShapeList(data, key)
        for (entry in entries.getItems() where !(entry is JsonObject)) {
            throw VendorError("shape", false)
        }
        result.put(key, entries)
    }
    for (key in CROSSES_STRING_BUCKETS) {
        let entries = optionalShapeList(data, key)
        for (entry in entries.getItems() where !(entry is JsonString)) {
            throw VendorError("shape", false)
        }
        result.put(key, entries)
    }
    result
}

public func parseCarTypesPayload(raw: JsonValue): JsonArray {
    let makes = match (raw) {
        case list: JsonArray where list.size() <= ROSSKO_MAX_LIST_ITEMS => list
        case _ => throw VendorError("shape", false)
    }
    JsonArray(makes.getItems() |> map { entry: JsonValue =>
        let make = (entry as JsonObject) ?? throw VendorError("shape", false)
        let models = optionalShapeList(make, "carModels").getItems() |> map { item: JsonValue =>
            let model = (item as JsonObject) ?? throw VendorError("shape", false)
            let parsed = jsonObjectOf([("name", optionalShapeText(model, "name")), ("beginDate", optionalShapeText(model, "beginDate"))])
            if (model.containsKey("endDate")) {
                parsed.put("endDate", optionalShapeText(model, "endDate"))
            }
            parsed.put("engines", optionalShapeList(model, "engines"))
            (parsed as JsonValue).getOrThrow()
        } |> collectArrayList
        (jsonObjectOf([("name", optionalShapeText(make, "name")), ("carModels", JsonArray(models))]) as JsonValue).getOrThrow()
    } |> collectArrayList)
}

public func rosskoProductCardDocument(guid: String, session: String, deadline: MonoTime, timeout: ?Duration): JsonObject {
    let id = guid.trimAscii()
    if (id == "") {
        settleRossko(failureDocument("missing_args", false))
    }
    let headers = productHeaders(session)
    let attempt = rosskoAttempt(deadline, timeout)
    let requests: Array<(String, String, (JsonValue) -> JsonValue)> = [
        ("card", rosskoUrl("${PRODUCT_CARD_API}/Card/${id}", [("CurrencyCode", "398"), ("uin", ""), ("tariffTimings", "true"),
            ("newCart", "true"), ("addressGuid", addressGuid()), ("deliveryType", "000000002")]),
            { raw: JsonValue => parseCardPayload(raw) }),
        ("crosses", rosskoUrl("${PRODUCT_CARD_API}/Crosses/${id}", crossesParams()), { raw: JsonValue => parseCrossesPayload(raw) }),
        ("carTypes", rosskoUrl("${PRODUCT_CARD_API}/CarTypes/${id}", [("CurrencyCode", "398"), ("addressGuid", addressGuid()),
            ("deliveryType", "000000002")]), { raw: JsonValue => parseCarTypesPayload(raw) })]
    let running = requests |> map { request: (String, String, (JsonValue) -> JsonValue) =>
        spawn { attempt.get(request[1], headers, "productcard.${request[0]}") }
    } |> collectArray
    let bundle = jsonObjectOf([("ok", JsonBool(true))])
    for (i in 0..requests.size) {
        let reply = running[i].get() ?? return settleRossko(failureDocument("network", true))
        if (!(reply.status >= 200 && reply.status < 300)) {
            return settleRossko(classifyHttpStatus(reply.status))
        }
        let parsed = try {
            requests[i][2](JsonValue.fromStr(reply.body))
        } catch (_: Exception) {
            return settleRossko(failureDocument("unexpected", false))
        }
        bundle.put(requests[i][0], parsed)
    }
    settleRossko(bundle)
}

public func callRossko(script: String, deadline!: MonoTime, timeout!: ?Duration = None, stdin!: JsonObject = JsonObject(),
    args!: Array<String> = [], env!: Array<(String, String)> = []): JsonObject {
    let session = (env |> filter { pair: (String, String) => pair[0] == "ROSSKO_AUTH_SESSION" } |> first).map {
        pair: (String, String) => pair[1] } ?? ""
    let argument = (args |> first) ?? ""
    match (script) {
        case "rossko_vin.py" => settleRossko(rosskoVinDocument(stdin, deadline, timeout))
        case "rossko_categories.py" => rosskoCategories(stdin, deadline, timeout)
        case "rossko_groups.py" => rosskoGroups(stdin, deadline, timeout)
        case "rossko_unit.py" => rosskoUnitInfo(stdin, deadline, timeout)
        case "rossko_details.py" => rosskoUnitDetails(stdin, deadline, timeout)
        case "rossko_link.py" => rosskoSearchByArticle(argument.split("|"), session, deadline, timeout)
        case "rossko_analogs.py" => rosskoAnalogs(argument, session, deadline, timeout)
        case "rossko_productcard.py" => rosskoProductCardDocument(argument, session, deadline, timeout)
        case _ => throw VendorError("unknown_rossko_call:${script}", false)
    }
}
