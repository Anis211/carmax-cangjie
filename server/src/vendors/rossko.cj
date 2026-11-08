package carmax_server.vendors

import std.collection.*
import std.convert.*
import std.env.*
import std.math.*
import std.regex.*
import std.sort.*
import std.sync.*
import std.time.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.storage.*
import carmax_server.util.*

let CATALOG_ATTEMPT_TIMEOUT = Duration.second * 15
let CATALOG_RETRY_DELAY = Duration.millisecond * 700
const CATALOG_BACKOFF = 1.7
const CATALOG_ATTEMPTS = 3
let PAGE_TIMEOUT = Duration.second * 30
let LINK_TIMEOUT = Duration.second * 75
let PRODUCT_CARD_TIMEOUT = Duration.second * 45
let SCRAPER_ATTEMPT_TIMEOUT = Duration.second * 20
let SCRAPER_RETRY_DELAY = Duration.millisecond * 700
let VIN_TIMEOUT = Duration.second * 30
const VIN_MAX_STDOUT_BYTES = 2_000_000
const MAX_CANDIDATES = 10
const MAX_MAKE_LENGTH = 120
const MAX_MODEL_LENGTH = 240
const MAX_CATALOG_LENGTH = 128
const MAX_SSD_LENGTH = 4096
const FIRST_CAR_YEAR = 1886
const YEARS_AHEAD = 2
let ARTICLE_PATTERN = Regex("^[A-Za-z0-9 ./\\-]{1,40}$")
let GUID_PATTERN = Regex("^[A-Za-z0-9_-]{1,64}$")
let REDIRECT_ID = Regex("[?&]id=([^&#]*)")
let VEHICLE_ID_IN_HTML = Regex("vehicleId[\"']?\\s*[:=]\\s*[\"']?(\\d+)[\"']?", [IgnoreCase])
let ANY_ID_IN_HTML = Regex("id[\"']?\\s*[:=]\\s*[\"']?(\\d{4,})[\"']?", [IgnoreCase])
let YEAR_PATTERN = Regex("(\\d{4})")
let NAME_STOP_WORDS = ["для", "в", "и", "на", "с", "стд", "комплект", "оригинал", "качество", "левый", "правый",
    "передний", "задний"]

let cardsInFlight = HashMap<String, Future<JsonObject>>()
let cardsLock = Mutex()

public struct RecognizedVin {
    RecognizedVin(public let vin: String, public let make: String, public let model: String, public let year: ?Int64,
        public let catalog: String, public let ssd: String) {}
}

public func rosskoCatalog(db: Db, vin: String, includeCategories!: Bool = true, includeGroups!: Bool = true): JsonObject {
    let cleanVin = normalizeVin(vin) ?? throw VendorError("invalid_vin_syntax", false)
    let session = rosskoAuth(db)
    let lookupInput = JsonObject()
    lookupInput.put("vin", JsonString(cleanVin))
    lookupInput.put("auth_session", JsonString(session))
    let vinResult = try {
        withCatalogRetries { =>
            callPython(scraper("rossko_vin.py"), deadline: deadlineIn(CATALOG_ATTEMPT_TIMEOUT), stdin: lookupInput,
                redact: [session])
        }
    } catch (e: VendorError) {
        if (text((e.payload as JsonObject) ?? JsonObject(), "reason") == "vin_not_found") {
            throw VendorError("vin_not_found", false, payload: e.payload)
        }
        throw e
    }
    let response = match (vinResult.get("data")) {
        case Some(data) => data
        case None where text(vinResult, "response_text") != "" =>
            try { JsonValue.fromStr(text(vinResult, "response_text")) } catch (_: Exception) {
                throw VendorError("vin_invalid_response_text", false)
            }
        case None => throw VendorError("vin_missing_response_data", false)
    }
    let car = match (response) {
        case found: JsonObject => match (found.get("car")) {
            case Some(details: JsonObject) => details
            case _ => throw VendorError("vin_not_found", false)
        }
        case _ => throw VendorError("vin_not_found", false)
    }
    let vehicleId = vehicleIdOf(car, response.asObject())
    let ssd = text(car, "ssd")
    let catalog = scalarText(car.get("catalog"))
    let aggregator = scalarText(car.get("catalogAggregator"))
    let ready = ssd != "" && catalog != "" && vehicleId != ""
    let pageInput = { extra: Array<(String, String)> =>
        let input = JsonObject()
        input.put("ssd", JsonString(ssd))
        input.put("catalog_id", JsonString(catalog))
        input.put("vehicle_id", JsonString(vehicleId))
        input.put("auth_session", JsonString(session))
        for ((key, value) in extra) {
            input.put(key, JsonString(value))
        }
        input
    }
    let categories = if (includeCategories && ready) {
        optionalPage("rossko_categories.py", pageInput([]), session)
    } else {
        JsonNull()
    }
    let groups = if (includeGroups && ready && aggregator != "") {
        optionalPage("rossko_groups.py", pageInput([("catalog_aggregator", aggregator)]), session)
    } else {
        JsonNull()
    }
    let lookup = copyOf(vinResult)
    if (let Some(raw: JsonString) <- vinResult.get("response_text")) {
        try { lookup.put("response_text", JsonValue.fromStr(raw.getValue())) } catch (_: Exception) {}
    }
    let result = JsonObject()
    result.put("categories", categories)
    result.put("groups", groups)
    result.put("vinLookup", lookup)
    result
}

public func rosskoDetails(db: Db, ssd: String, vehicleId: String, catalogId: String, groupId: String,
    parentGroupId!: String = ""): JsonObject {
    requireParameters([("ssd", ssd), ("vehicleId", vehicleId), ("catalogId", catalogId), ("groupId", groupId)])
    let session = rosskoAuth(db)
    let input = JsonObject()
    input.put("ssd", JsonString(ssd.trimAscii()))
    input.put("vehicle_id", JsonString(vehicleId.trimAscii()))
    input.put("catalog_id", JsonString(catalogId.trimAscii()))
    input.put("group_id", JsonString(groupId.trimAscii()))
    input.put("parent_group_id", JsonString(parentGroupId.trimAscii()))
    input.put("auth_session", JsonString(session))
    let meta = JsonObject()
    meta.put("requestedGroupId", JsonString(groupId.trimAscii()))
    meta.put("requestedParentGroupId", if (parentGroupId.trimAscii() == "") { JsonNull() } else { JsonString(parentGroupId.trimAscii()) })
    meta.put("vehicleId", JsonString(vehicleId.trimAscii()))
    meta.put("catalogId", JsonString(catalogId.trimAscii()))
    withParsedResponse(callPython(scraper("rossko_details.py"), deadline: deadlineIn(PAGE_TIMEOUT), stdin: input,
        redact: [session, ssd.trimAscii()]), meta, requireText: true)
}

public func rosskoUnit(db: Db, ssd: String, catalogId: String, unitId: String): JsonObject {
    requireParameters([("ssd", ssd), ("catalogId", catalogId), ("unitId", unitId)])
    let session = rosskoAuth(db)
    let input = JsonObject()
    input.put("ssd", JsonString(ssd.trimAscii()))
    input.put("catalog_id", JsonString(catalogId.trimAscii()))
    input.put("unit_id", JsonString(unitId.trimAscii()))
    input.put("auth_session", JsonString(session))
    let meta = JsonObject()
    meta.put("catalogId", JsonString(catalogId.trimAscii()))
    meta.put("unitId", JsonString(unitId.trimAscii()))
    withParsedResponse(callPython(scraper("rossko_unit.py"), deadline: deadlineIn(PAGE_TIMEOUT), stdin: input,
        redact: [session, ssd.trimAscii()]), meta, requireText: false)
}

public func rosskoLink(db: Db, partNumber: String, partName!: String = "", candidates!: Array<String> = []): JsonObject {
    let provided = if (candidates.isEmpty()) { articleCandidates(partNumber) } else { candidates }
    let candidateList = ArrayList<String>()
    for (candidate in provided[..min(provided.size, MAX_CANDIDATES)]) {
        let trimmed = candidate.trimAscii()
        if (ARTICLE_PATTERN.matches(trimmed) && !candidateList.contains(trimmed)) {
            candidateList.add(trimmed)
        }
    }
    if (candidateList.isEmpty()) {
        throw VendorError("invalid_part_number", false)
    }
    let joined = String.join(candidateList.toArray(), delimiter: "|")
    let deadline = deadlineIn(LINK_TIMEOUT)
    let keysPresent = (getVariable("ROSSKO_KEY1") ?? "") != "" && (getVariable("ROSSKO_KEY2") ?? "") != ""
    var session = if (keysPresent) { "" } else { rosskoAuth(db) }
    var payload: ?JsonObject = None
    if (keysPresent) {
        try {
            payload = scraperWithRetries("rossko_api_search.py", [joined], 2, deadline, [])
        } catch (e: VendorError) {
            if (e.code.startsWith("spawn_error")) {
                throw e
            }
            if (remaining(deadline) <= Duration.Zero) {
                throw VendorError("deadline_exceeded", false)
            }
            println("[Rossko] api_fallback error_class=${e.code}")
        }
    }
    let fromScraper = payload.isNone()
    if (fromScraper && session == "") {
        session = rosskoAuth(db)
    }
    let found = payload ?? scraperWithRetries("rossko_link.py", [joined], if (keysPresent) { 1 } else { 2 }, deadline,
        [("ROSSKO_AUTH_SESSION", session)])
    let wanted = HashSet<String>()
    for (candidate in candidateList where normalizeArticle(candidate) != "") {
        wanted.add(normalizeArticle(candidate))
    }
    let matched = ArrayList<JsonObject>()
    let others = ArrayList<JsonObject>()
    for (product in objectsIn(found.get("products"))) {
        let article = normalizeArticle(scalarText(product.get("article") ?? product.get("ARTICLE")))
        if (article != "" && wanted.contains(article)) { matched.add(product) } else { others.add(product) }
    }
    let ranked = ArrayList<JsonObject>()
    ranked.add(all: sortPartsByName(matched, partName))
    ranked.add(all: sortPartsByName(others, partName))
    var analogs = objectsIn(found.get("analogs"))
    let seed = match (firstWithId(matched)) {
        case Some(product) => Some(product)
        case None => firstWithId(ranked)
    }
    if (fromScraper) {
        if (let Some(product) <- seed) {
            analogs = try {
                objectsIn(scraperWithRetries("rossko_analogs.py", [scalarText(product.get("id"))], 1, deadline,
                    [("ROSSKO_AUTH_SESSION", session)]).get("analogs"))
            } catch (e: VendorError) {
                println("[Rossko] analogs error_class=${e.code}")
                ArrayList<JsonObject>()
            }
        }
    }
    let result = JsonObject()
    result.put("products", JsonArray(ranked |> map { product: JsonObject => (product as JsonValue).getOrThrow() } |> collectArrayList))
    result.put("analogs", JsonArray(analogs |> map { analog: JsonObject => (analog as JsonValue).getOrThrow() } |> collectArrayList))
    result
}

public func rosskoProductCard(db: Db, guid: String, deadline!: MonoTime = deadlineIn(PRODUCT_CARD_TIMEOUT)): JsonObject {
    let key = guid.trimAscii()
    let shared = synchronized(cardsLock) {
        match (cardsInFlight.get(key)) {
            case Some(running) => running
            case None =>
                let started = spawn {
                    try {
                        productCardOnce(db, key, deadline)
                    } finally {
                        synchronized(cardsLock) {
                            cardsInFlight.remove(key)
                        }
                    }
                }
                cardsInFlight[key] = started
                started
        }
    }
    shared.get()
}

public func recognizeVin(db: Db, vin: String, deadline!: MonoTime = deadlineIn(VIN_TIMEOUT)): RecognizedVin {
    let cleanVin = normalizeVin(vin) ?? throw VendorError("invalid_syntax", false)
    let session = try { rosskoAuth(db) } catch (_: VendorError) { throw VendorError("missing_auth", false) }
    if (session == "") {
        throw VendorError("missing_auth", false)
    }
    if (remaining(deadline) <= Duration.Zero) {
        throw VendorError("timeout", false)
    }
    let input = JsonObject()
    input.put("vin", JsonString(cleanVin))
    input.put("auth_session", JsonString(session))
    let stdout = try {
        runPython(scraper("rossko_vin.py"), deadline: deadline, timeout: VIN_TIMEOUT, stdin: input, redact: [session],
            maxStdoutBytes: VIN_MAX_STDOUT_BYTES)
    } catch (e: VendorError) {
        throw VendorError(if (e.code.startsWith("spawn_error")) {
            "spawn_error"
        } else if (e.code == "deadline_exceeded") {
            "timeout"
        } else {
            "network_error"
        }, false)
    }
    let envelope = try {
        parseContract(stdout)
    } catch (e: VendorError) {
        let reason = text((e.payload as JsonObject) ?? JsonObject(), "reason")
        throw VendorError(if (reason == "vin_not_found") {
            "unknown_vin"
        } else if (e.code == "contract_violation") {
            "malformed_response"
        } else {
            "network_error"
        }, false)
    }
    let car = carFromEnvelope(envelope)
    let make = boundedVendorText(car.get("brand"), MAX_MAKE_LENGTH)
    let model = boundedVendorText(car.get("name"), MAX_MODEL_LENGTH)
    let catalog = boundedVendorText(car.get("catalog"), MAX_CATALOG_LENGTH)
    let ssd = boundedVendorText(car.get("ssd"), MAX_SSD_LENGTH)
    match ((make, model, catalog, ssd)) {
        case (Some(make), Some(model), Some(catalog), Some(ssd)) =>
            RecognizedVin(cleanVin, make, model, yearOf(car), catalog, ssd)
        case _ =>
            let typed = ["brand", "name", "catalog", "ssd"] |> all { key: String => car.get(key).flatMap { value: JsonValue => value as JsonString }.isSome() }
            throw VendorError(if (typed) { "malformed_response" } else { "incomplete_data" }, false)
    }
}

public func articleCandidates(raw: String): Array<String> {
    let found = ArrayList<String>()
    for (candidate in [normalizeArticle(raw), raw.trimAscii().toAsciiUpper(), raw.trimAscii()]) {
        if (candidate != "" && !found.contains(candidate)) {
            found.add(candidate)
        }
    }
    found.toArray()
}

func withCatalogRetries(body: () -> JsonObject): JsonObject {
    var delay = CATALOG_RETRY_DELAY
    var failure = VendorError("catalog_failed", true)
    for (attempt in 1..=CATALOG_ATTEMPTS) {
        try {
            return body()
        } catch (e: VendorError) {
            failure = e
            if (!e.retryable && e.code != "deadline_exceeded") {
                throw e
            }
        }
        if (attempt < CATALOG_ATTEMPTS) {
            sleep(delay)
            delay = Duration.millisecond * Int64(ceil(Float64(delay.toMilliseconds()) * CATALOG_BACKOFF))
        }
    }
    throw failure
}

func optionalPage(script: String, input: JsonObject, session: String): JsonValue {
    try {
        let page = withCatalogRetries { =>
            callPython(scraper(script), deadline: deadlineIn(CATALOG_ATTEMPT_TIMEOUT), stdin: input, redact: [session])
        }
        match (page.get("data")) {
            case Some(data) => data
            case None where text(page, "response_text") != "" => JsonValue.fromStr(text(page, "response_text"))
            case None => JsonNull()
        }
    } catch (e: Exception) {
        println("[Rossko] ${script} failed: ${e.message}")
        JsonNull()
    }
}

func scraperWithRetries(script: String, args: Array<String>, attempts: Int64, deadline: MonoTime,
    env: Array<(String, String)>): JsonObject {
    let secrets = env |> map { pair: (String, String) => pair[1] } |> collectArray
    for (attempt in 1..=attempts) {
        try {
            return callPython(scraper(script), deadline: deadline, timeout: SCRAPER_ATTEMPT_TIMEOUT, args: args,
                env: env, redact: secrets)
        } catch (e: VendorError) {
            if (!e.retryable || attempt == attempts) {
                throw e
            }
            if (remaining(deadline) <= SCRAPER_RETRY_DELAY) {
                throw VendorError("deadline_exceeded", false)
            }
            sleep(SCRAPER_RETRY_DELAY)
        }
    }
    throw VendorError("unexpected", false)
}

func productCardOnce(db: Db, guid: String, deadline: MonoTime): JsonObject {
    if (!GUID_PATTERN.matches(guid)) {
        throw VendorError("invalid_guid", false)
    }
    let session = rosskoAuth(db)
    validProductCard(scraperWithRetries("rossko_productcard.py", [guid], 2, deadline, [("ROSSKO_AUTH_SESSION", session)]))
}

func vehicleIdOf(car: JsonObject, response: JsonObject): String {
    let direct = scalarText(car.get("id"))
    if (direct != "") {
        return direct
    }
    let redirect = text(response, "redirectUrl")
    if (let Some(found) <- REDIRECT_ID.find(redirect, group: true)) {
        let id = found.matchString(1)
        if (id != "" && id != "null" && id != "0") {
            return id
        }
    }
    let html = text(response, "response_text")
    if (html != "") {
        let found = match (VEHICLE_ID_IN_HTML.find(html, group: true)) {
            case Some(first) => Some(first)
            case None => ANY_ID_IN_HTML.find(html, group: true)
        }
        if (let Some(found) <- found) {
            return found.matchString(1)
        }
    }
    ""
}

func withParsedResponse(result: JsonObject, meta: JsonObject, requireText!: Bool): JsonObject {
    let out = copyOf(result)
    meta.put("timestamp", JsonString(DateTime.now().toString()))
    let raw = text(result, "response_text")
    if (raw != "" || requireText) {
        try {
            out.put("parsed", JsonValue.fromStr(raw))
        } catch (e: Exception) {
            out.put("parsingError", JsonString("Failed to parse response_text: ${e.message}"))
            if (!requireText) {
                out.put("meta", meta)
            }
            return out
        }
    } else {
        out.put("parsed", JsonNull())
    }
    out.put("meta", meta)
    out
}

func requireParameters(parameters: Array<(String, String)>): Unit {
    let missing = ArrayList<String>()
    for ((name, value) in parameters where value.trimAscii() == "") {
        missing.add(name)
    }
    if (!missing.isEmpty()) {
        throw VendorError("missing_parameters: ${String.join(missing.toArray(), delimiter: ", ")}", false)
    }
}

func carFromEnvelope(envelope: JsonObject): JsonObject {
    let response = match (envelope.get("data")) {
        case Some(data) => data
        case None => match (envelope.get("response_text")) {
            case Some(raw: JsonString) => try { JsonValue.fromStr(raw.getValue()) } catch (_: Exception) {
                throw VendorError("malformed_response", false)
            }
            case _ => throw VendorError("malformed_response", false)
        }
    }
    let api = (response as JsonObject) ?? throw VendorError("malformed_response", false)
    match (api.get("car")) {
        case Some(car: JsonObject) => car
        case _ where truthy(api.get("id")) && truthy(api.get("name")) && truthy(api.get("brand")) => api
        case _ => throw VendorError("unknown_vin", false)
    }
}

func yearOf(car: JsonObject): ?Int64 {
    let date = match (car.get("attributes")) {
        case Some(list: JsonArray) =>
            var value: ?JsonValue = None
            for (attribute in list.getItems()) {
                if (let Some(entry) <- (attribute as JsonObject)) {
                    if (text(entry, "key") == "date") {
                        value = entry.get("value")
                        break
                    }
                }
            }
            value
        case Some(map: JsonObject) => match (map.get("date")) {
            case Some(date: JsonObject) => date.get("value")
            case _ => None<JsonValue>
        }
        case _ => None<JsonValue>
    }
    let raw = match (date) {
        case Some(value: JsonString) => value.getValue()
        case _ => return None
    }
    let year = Int64.parse(YEAR_PATTERN.find(raw, group: true)?.matchString(1) ?? (return None))
    if (year >= FIRST_CAR_YEAR && year <= DateTime.nowUTC().year + YEARS_AHEAD) { year } else { None }
}

func boundedVendorText(value: ?JsonValue, maxLength: Int64): ?String {
    let normalized = match (value) {
        case Some(found: JsonString) => found.getValue().trimAscii()
        case _ => return None
    }
    let runes = normalized.toRuneArray()
    if (runes.isEmpty() || runes.size > maxLength || (runes |> any { r: Rune => UInt32(r) < 0x20 || UInt32(r) == 0x7F })) {
        None
    } else {
        normalized
    }
}

func truthy(value: ?JsonValue): Bool {
    match (value) {
        case Some(found: JsonString) => found.getValue() != ""
        case Some(found: JsonInt) => found.getValue() != 0
        case Some(found: JsonFloat) => found.getValue() != 0.0
        case Some(found: JsonBool) => found.getValue()
        case Some(_: JsonNull) | None => false
        case Some(_) => true
    }
}

func scalarText(value: ?JsonValue): String {
    match (value) {
        case Some(found: JsonString) => found.getValue().trimAscii()
        case Some(found: JsonInt) => found.getValue().toString()
        case Some(found: JsonFloat) => found.toString()
        case _ => ""
    }
}

func copyOf(source: JsonObject): JsonObject {
    let out = JsonObject()
    for ((key, value) in source.getFields()) {
        out.put(key, value)
    }
    out
}

func objectsIn(value: ?JsonValue): ArrayList<JsonObject> {
    let found = ArrayList<JsonObject>()
    if (let Some(list: JsonArray) <- value) {
        for (item in list.getItems()) {
            if (let Some(entry) <- (item as JsonObject)) {
                found.add(entry)
            }
        }
    }
    found
}

func firstWithId(products: ArrayList<JsonObject>): ?JsonObject {
    for (product in products) {
        match (product.get("id")) {
            case Some(_: JsonNull) | None => ()
            case Some(_) => return product
        }
    }
    None
}

func sortPartsByName(parts: ArrayList<JsonObject>, requestedName: String): ArrayList<JsonObject> {
    let sorted = ArrayList<JsonObject>(parts)
    if (requestedName.trimAscii() == "") {
        return sorted
    }
    let target = normalizeName(requestedName)
    let targetTokens = target.split(" ", removeEmpty: true)
    let targetGrams = trigrams(target)
    let targetKeyTokens = HashSet<String>(withoutStopWords(targetTokens))
    let targetCompact = asciiAlphanumeric(target)
    let scored = ArrayList<(Int64, JsonObject)>()
    for (part in parts) {
        let name = scalarText(part.get("NAME") ?? part.get("name"))
        var score = nameScore(normalizeName(name), target, targetTokens, targetKeyTokens, targetGrams)
        let article = asciiAlphanumeric(normalizeName(scalarText(part.get("article") ?? part.get("ARTICLE"))))
        if (name == "" && article != "" && targetCompact != "" &&
            (targetCompact.contains(article) || article.contains(targetCompact))) {
            score += 10
        }
        scored.add((score, part))
    }
    let ordered = scored.toArray()
    sort(ordered, by: { a: (Int64, JsonObject), b: (Int64, JsonObject) => b[0].compare(a[0]) }, stable: true)
    sorted.clear()
    for ((_, part) in ordered) {
        sorted.add(part)
    }
    sorted
}

func nameScore(candidate: String, target: String, targetTokens: Array<String>, targetKeyTokens: HashSet<String>,
    targetGrams: HashSet<String>): Int64 {
    if (candidate == "") {
        return 0
    }
    if (candidate == target) {
        return 100
    }
    if (candidate.contains(target) || target.contains(candidate)) {
        return 92
    }
    let gramSimilarity = jaccard(targetGrams, trigrams(candidate))
    let candidateTokens = withoutStopWords(candidate.split(" ", removeEmpty: true))
    var common = 0
    for (token in candidateTokens where targetKeyTokens.contains(token)) {
        common++
    }
    let tokenOverlap = Float64(common) / Float64(max(1, max(targetKeyTokens.size, candidateTokens.size)))
    let firstBoost = if (!targetTokens.isEmpty() && !candidateTokens.isEmpty() && targetTokens[0] == candidateTokens[0]) {
        0.08
    } else {
        0.0
    }
    let targetLength = target.toRuneArray().size
    let distanceSimilarity = max(0.0, 1.0 - Float64(levenshtein(target, candidate, 60)) / Float64(max(6, targetLength)))
    let score = 70.0 * gramSimilarity + 18.0 * tokenOverlap + 7.0 * distanceSimilarity + 100.0 * firstBoost
    max(0, min(99, Int64(floor(score + 0.5))))
}

func normalizeName(raw: String): String {
    let kept = StringBuilder()
    var pendingSpace = false
    for (r in raw.toLower().replace("ё", "е").toRuneArray()) {
        if (r.isAsciiLowerCase() || r.isAsciiNumber() || (r >= r'а' && r <= r'я') || r == r'-') {
            if (pendingSpace && kept.size > 0) {
                kept.append(r' ')
            }
            pendingSpace = false
            kept.append(r)
        } else {
            pendingSpace = true
        }
    }
    kept.toString()
}

func asciiAlphanumeric(text: String): String {
    let kept = StringBuilder()
    for (r in text.toRuneArray() where r.isAsciiLowerCase() || r.isAsciiNumber()) {
        kept.append(r)
    }
    kept.toString()
}

func withoutStopWords(tokens: Array<String>): Array<String> {
    tokens |> filter { token: String => !NAME_STOP_WORDS.contains(token) } |> collectArray
}

func trigrams(normalized: String): HashSet<String> {
    let runes = " ${normalized} ".toRuneArray()
    let grams = HashSet<String>()
    if (runes.size < 3) {
        grams.add(String(runes))
        return grams
    }
    for (i in 0..=runes.size - 3) {
        grams.add(String(runes[i..i + 3]))
    }
    grams
}

func jaccard(a: HashSet<String>, b: HashSet<String>): Float64 {
    if (a.isEmpty() && b.isEmpty()) {
        return 0.0
    }
    var shared = 0
    for (gram in a where b.contains(gram)) {
        shared++
    }
    let union = a.size + b.size - shared
    Float64(shared) / Float64(if (union == 0) { 1 } else { union })
}

func levenshtein(left: String, right: String, cap: Int64): Int64 {
    if (left == right) {
        return 0
    }
    let a = left.toRuneArray()
    let b = right.toRuneArray()
    if (max(a.size, b.size) == 0) {
        return 0
    }
    if (abs(a.size - b.size) > cap) {
        return cap
    }
    let row = Array<Int64>(b.size + 1) { j => j }
    for (i in 1..=a.size) {
        var previous = row[0]
        row[0] = i
        for (j in 1..=b.size) {
            let saved = row[j]
            row[j] = min(min(row[j] + 1, row[j - 1] + 1), previous + if (a[i - 1] == b[j - 1]) { 0 } else { 1 })
            previous = saved
        }
    }
    min(row[b.size], cap)
}

const IDENTIFIER_LIMIT = 128
const SHORT_TEXT_LIMIT = 512
const LONG_TEXT_LIMIT = 8192
const IMAGES_LIMIT = 200
const CHARACTERISTICS_LIMIT = 1000
const CROSSES_BUCKET_LIMIT = 10_000
const BRAND_LIST_LIMIT = 5000
const CAR_TYPE_MAKES_LIMIT = 2000
const CAR_MODELS_LIMIT = 5000
const ENGINES_LIMIT = 2000
let CROSS_BUCKETS = ["crosses", "includedInAggregates", "aggregates", "pair", "kits", "allCrosses"]

func validProductCard(payload: JsonObject): JsonObject {
    let card = requiredObject(payload, "card")
    let mainPart = requiredObject(card, "mainPart")
    checkText(mainPart, "brandName", SHORT_TEXT_LIMIT, nullable: true)
    checkText(mainPart, "partNumber", IDENTIFIER_LIMIT, nullable: true)
    checkText(mainPart, "guid", IDENTIFIER_LIMIT, nullable: true)
    checkText(mainPart, "marketGroupName", SHORT_TEXT_LIMIT, nullable: true)
    checkList(mainPart, "images", IMAGES_LIMIT)
    for (characteristic in checkObjects(mainPart, "characteristics", CHARACTERISTICS_LIMIT)) {
        checkText(characteristic, "name", SHORT_TEXT_LIMIT, nullable: false)
        checkText(characteristic, "value", LONG_TEXT_LIMIT, nullable: false)
    }
    let crosses = requiredObject(payload, "crosses")
    let keptCrosses = JsonObject()
    for (bucket in CROSS_BUCKETS where crosses.containsKey(bucket)) {
        for (entry in checkObjects(crosses, bucket, CROSSES_BUCKET_LIMIT)) {
            checkText(entry, "guid", IDENTIFIER_LIMIT, nullable: true)
            checkText(entry, "brandName", SHORT_TEXT_LIMIT, nullable: true)
            checkText(entry, "partNumber", IDENTIFIER_LIMIT, nullable: true)
        }
        keptCrosses.put(bucket, crosses.get(bucket).getOrThrow())
    }
    for ((bucket, limit) in [("availableOnRossko", CROSSES_BUCKET_LIMIT), ("brandList", BRAND_LIST_LIMIT)]
        where crosses.containsKey(bucket)) {
        for (item in checkList(crosses, bucket, limit)) {
            expectContract(((item as JsonString)?.getValue().toRuneArray().size ?? (SHORT_TEXT_LIMIT + 1)) <= SHORT_TEXT_LIMIT)
        }
        keptCrosses.put(bucket, crosses.get(bucket).getOrThrow())
    }
    let carTypes = match (payload.get("carTypes")) {
        case Some(list: JsonArray) => list
        case _ => throw VendorError("contract_violation", false)
    }
    expectContract(carTypes.size() <= CAR_TYPE_MAKES_LIMIT)
    for (carType in carTypes.getItems()) {
        let make = (carType as JsonObject) ?? throw VendorError("contract_violation", false)
        checkText(make, "name", SHORT_TEXT_LIMIT, nullable: true)
        for (model in checkObjects(make, "carModels", CAR_MODELS_LIMIT)) {
            checkText(model, "name", SHORT_TEXT_LIMIT, nullable: true)
            checkText(model, "beginDate", IDENTIFIER_LIMIT, nullable: true)
            checkText(model, "endDate", IDENTIFIER_LIMIT, nullable: true)
            checkList(model, "engines", ENGINES_LIMIT)
        }
    }
    let keptCard = JsonObject()
    keptCard.put("mainPart", mainPart)
    let bundle = JsonObject()
    bundle.put("card", keptCard)
    bundle.put("crosses", keptCrosses)
    bundle.put("carTypes", carTypes)
    bundle
}

func expectContract(holds: Bool): Unit {
    if (!holds) {
        throw VendorError("contract_violation", false)
    }
}

func requiredObject(parent: JsonObject, key: String): JsonObject {
    match (parent.get(key)) {
        case Some(found: JsonObject) => found
        case _ => throw VendorError("contract_violation", false)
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

func checkList(parent: JsonObject, key: String, limit: Int64): ArrayList<JsonValue> {
    match (parent.get(key)) {
        case None => ArrayList<JsonValue>()
        case Some(found: JsonArray) =>
            expectContract(found.size() <= limit)
            found.getItems()
        case Some(_) => throw VendorError("contract_violation", false)
    }
}

func checkObjects(parent: JsonObject, key: String, limit: Int64): ArrayList<JsonObject> {
    let objects = ArrayList<JsonObject>()
    for (item in checkList(parent, key, limit)) {
        objects.add((item as JsonObject) ?? throw VendorError("contract_violation", false))
    }
    objects
}
