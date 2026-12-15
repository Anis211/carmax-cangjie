package carmax_server.services

import std.collection.*
import std.convert.*
import std.regex.*
import std.time.*
import std.unicode.*
import stdx.crypto.crypto.*
import stdx.encoding.hex.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.http.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

public const PROMPT_CHOOSE_CAR = "choose_car"
public const CAR_OPTION_OTHER = "other"
const MAX_OFFERED_CARS = 12
const CAR_SELECTION_MINUTES = 30
const MAX_SELECTION_QUERY = 4000
const SELECTION_NONCE_BYTES: Int32 = 6
const MAX_CAR_BUTTON_CHARS = 40
const VIN_TAIL_CHARS = 6
const MAX_VENDOR_FIELD = 240
const MAX_REFERENCE_FAILURES = 3
const MIN_LITRES = 0.5
const MAX_LITRES = 9.0
let ACTIVE_CAR_TTL = Duration.hour * 12
let ACTIVE_CAR_TAG = Regex("\\[SYSTEM_META:\\s*search_vin=\"([A-HJ-NPR-Z0-9]{17})\"\\]")
let VIN_TOKEN = Regex("\\b[A-HJ-NPR-Z0-9]{17}\\b")
let DIFFERENT_CAR = Regex("(?:друг(?:ая|ой|ую|ого)\\s+(?:машин${LETTER}*|авто${LETTER}*|тачк${LETTER}*)|" +
    "не\\s+(?:для|на)\\s+эт(?:у|ой|ого)\\s+(?:машин${LETTER}*|авто${LETTER}*)|смени${LETTER}*\\s+(?:машин${LETTER}*|авто${LETTER}*)|" +
    "another\\s+car|different\\s+car|other\\s+car|бас(?:қ|к)а\\s+к(?:ө|o)лік)")
let CUBIC_CENTIMETRES = Regex("(\\d{3,5})\\s*(?:cc|см3|см³|куб)")
let DECIMAL_LITRES = Regex("(?:^|[^0-9])([0-9])(?:\\.|,)([0-9])(?:[^0-9]|$)")
let ENGINE_KEYS = ["engine", "engine_code", "enginecode", "engine_type", "enginetype", "engine_model", "enginemodel", "motor",
    "displacement", "engine_volume", "engine_capacity"]
let TRANSMISSION_KEYS = ["transmission", "transmission_type", "transmissiontype", "gearbox", "gear_box"]
let DRIVE_KEYS = ["drive", "drive_type", "drivetype", "driveline", "wheel_drive"]
let FUEL_KEYS = ["fuel", "fuel_type", "fueltype"]
let ENGINE_SERIAL_KEYS = ["engine_no", "engine_number", "enginenumber"]
let ENGINE_LABELS = ["двигат", "мотор", "объем", "объём"]
let TRANSMISSION_LABELS = ["коробк", "трансмисс", "кпп"]
let DRIVE_LABELS = ["привод"]
let FUEL_LABELS = ["топлив"]
const ENGINE_QUESTION_MARKER = "на эту модель ставили разные моторы"
public let VIN_REQUEST_MESSAGE = "Пришлите, пожалуйста, VIN-код автомобиля (17 символов) — тогда я подберу деталь именно для " +
    "вашей машины."
public let VIN_REQUEST_FOR_NEW_CAR_MESSAGE = "Хорошо, добавим новый автомобиль. Пришлите его VIN-код (17 символов), и я подберу " +
    "деталь для него."

public func activeCarTag(vin: String): String {
    match (normalizeVin(vin)) {
        case Some(valid) => "[SYSTEM_META: search_vin=\"${valid}\"]"
        case None => ""
    }
}

public func vendorTierTag(article: String): String {
    let normalized = normalizeArticle(article)
    if (normalized == "") { "" } else { "[SYSTEM_META: vendor_tier_all=\"${normalized}\"]" }
}

public func hasExpandedAllVendorTiers(stored: ArrayList<JsonObject>, article: String): Bool {
    let tag = vendorTierTag(article)
    tag != "" && (stored |> any { message: JsonObject =>
        jsonText(message, "role") == "assistant" && jsonText(message, "text").contains(tag)
    })
}

public func readActiveCarVin(stored: ArrayList<JsonObject>, now!: DateTime = DateTime.now()): ?String {
    for (i in stored.size - 1..=0 : -1) {
        let message = stored[i]
        if (jsonText(message, "role") != "assistant") {
            continue
        }
        let found = ACTIVE_CAR_TAG.find(jsonText(message, "text")) ?? continue
        let created = timestamp(jsonText(message, "created_at"))
        if (created != Int64.Max && now.toUnixTimeStamp().toMilliseconds() - created > ACTIVE_CAR_TTL.toMilliseconds()) {
            return None
        }
        let tag = found.matchString()
        let start = (tag.indexOf("=\"") ?? 0) + 2
        return normalizeVin(tag[start..min(tag.size, start + VIN_LENGTH)])
    }
    None
}

public func collectHistoryVins(stored: ArrayList<JsonObject>): Array<String> {
    let found = ArrayList<String>()
    for (i in stored.size - 1..=0 : -1) {
        if (jsonText(stored[i], "role") != "user") {
            continue
        }
        for (m in VIN_TOKEN.findAll(jsonText(stored[i], "text"))) {
            if (let Some(vin) <- normalizeVin(m.matchString())) {
                if (!found.contains(vin)) {
                    found.add(vin)
                }
            }
        }
    }
    found.toArray()
}

public func wantsDifferentCar(text: String): Bool {
    text.trimAscii() != "" && DIFFERENT_CAR.find(text.toLower()).isSome()
}

func vinTail(vin: String): String {
    match (normalizeVin(vin)) {
        case Some(valid) => "…${valid[valid.size - VIN_TAIL_CHARS..]}"
        case None => ""
    }
}

func carIdentity(car: JsonObject): String {
    String.join(["year", "make", "model"] |> map { key: String => jsonScalar(car.get(key)) } |> filter { v: String => v != "" } |>
        collectArray, delimiter: " ").trimAscii()
}

public func formatSearchCarLabel(car: ?JsonObject, vin: String): String {
    let named = match (car) {
        case Some(found) => String.join([carIdentity(found), jsonText(found, "license_plate").trimAscii()] |>
            filter { v: String => v != "" } |> collectArray, delimiter: " · ")
        case None => ""
    }
    let tail = vinTail(vin)
    if (named != "" && tail != "") {
        "${named} (VIN ${tail})"
    } else if (named != "") {
        named
    } else if (tail != "") {
        "автомобиля VIN ${tail}"
    } else {
        "вашего автомобиля"
    }
}

public func formatCarButtonLabel(car: JsonObject): String {
    let named = String.join([carIdentity(car), jsonText(car, "license_plate").trimAscii()] |> filter { v: String => v != "" } |>
        collectArray, delimiter: " · ")
    let vin = jsonText(car, "vin").trimAscii()
    let label = if (named != "") { named } else if (vin != "") { "VIN …${vin[max(0, vin.size - VIN_TAIL_CHARS)..]}" } else {
        "Автомобиль"
    }
    let runes = label.toRuneArray()
    if (runes.size > MAX_CAR_BUTTON_CHARS) { "${String(runes[..MAX_CAR_BUTTON_CHARS - 1])}…" } else { label }
}

public class SearchVinDecision {
    public SearchVinDecision(public let status: String, public let vin: String, public let source: String,
        public let reason: String) {}
}

public func resolveSearchVin(turnVin: String, activeVin: ?String, modelVin: String, historyVins: Array<String>,
    cars: Array<JsonObject>, differentCarRequested: Bool): SearchVinDecision {
    if (let Some(vin) <- normalizeVin(turnVin)) {
        return SearchVinDecision("resolved", vin, "turn_message", "")
    }
    let owned = ArrayList<String>()
    for (car in cars) {
        if (let Some(vin) <- normalizeVin(jsonText(car, "vin"))) {
            if (!owned.contains(vin)) {
                owned.add(vin)
            }
        }
    }
    if (differentCarRequested) {
        return SearchVinDecision(if (owned.isEmpty()) { "unknown" } else { "ambiguous" }, "", "", "different_car_requested")
    }
    if (let Some(vin) <- activeVin.flatMap { v: String => normalizeVin(v) }) {
        return SearchVinDecision("resolved", vin, "active_car_tag", "")
    }
    if (owned.size == 1) {
        return SearchVinDecision("resolved", owned[0], "only_car_on_file", "")
    }
    if (owned.size > 1) {
        return SearchVinDecision("ambiguous", "", "", "multiple_cars_on_file")
    }
    let fromHistory = ArrayList<String>()
    for (candidate in historyVins) {
        if (let Some(vin) <- normalizeVin(candidate)) {
            if (!fromHistory.contains(vin)) {
                fromHistory.add(vin)
            }
        }
    }
    if (fromHistory.size == 1) {
        return SearchVinDecision("resolved", fromHistory[0], "chat_history", "")
    }
    if (fromHistory.size > 1) {
        if (let Some(model) <- normalizeVin(modelVin)) {
            if (fromHistory.contains(model)) {
                return SearchVinDecision("resolved", model, "model_confirmed_by_history", "")
            }
        }
        return SearchVinDecision("ambiguous", "", "", "multiple_cars_in_history")
    }
    SearchVinDecision("unknown", "", "", "no_car_known")
}

public func loadClientCars(db: Db, userId: ?Int64): Array<JsonObject> {
    let id = userId ?? return []
    jsonObjects(db.json("select coalesce(jsonb_agg(to_jsonb(c) order by c.id), '[]')::text from cars c " +
        "where c.user_id = $1 and c.unbound_at is null", [id.toString()])).toArray()
}

func selectionNonce(): String {
    toHexString(SecureRandom().nextBytes(SELECTION_NONCE_BYTES))
}

public func openCarSelection(db: Db, chatExternalId: String, queryText: String, offeredCarIds: Array<Int64>,
    status: String): String {
    let nonce = selectionNonce()
    let listed = offeredCarIds[..min(offeredCarIds.size, MAX_OFFERED_CARS)] |> map { id: Int64 => id.toString() } |> collectArray
    let ids = "{${String.join(listed, delimiter: ",")}}"
    let runes = queryText.toRuneArray()
    db.transaction<Unit> {
        db.query("update pending_car_selections set status = 'expired', updated_at = now() where chat_source = 'website' " +
            "and chat_external_id = $1 and status in ('awaiting_choice', 'awaiting_vin')", [chatExternalId])
        db.query("insert into pending_car_selections (chat_source, chat_external_id, query_text, offered_car_ids, nonce, status, " +
            "expires_at) values ('website', $1, $2, $3::int[], $4, $5, now() + make_interval(mins => $6::int))",
            [chatExternalId, String(runes[..min(runes.size, MAX_SELECTION_QUERY)]), ids, nonce, status,
                CAR_SELECTION_MINUTES.toString()])
        ()
    }
    nonce
}

public func consumeCarSelectionChoice(db: Db, chatExternalId: String, carId: Int64, nonce: String): ?String {
    match (db.json("update pending_car_selections set status = 'consumed', updated_at = now() where chat_source = 'website' " +
        "and chat_external_id = $1 and status = 'awaiting_choice' and nonce = $2 and expires_at > now() " +
        "and $3::int = any(offered_car_ids) returning to_jsonb(query_text)::text", [chatExternalId, nonce, carId.toString()])) {
        case query: JsonString => query.getValue()
        case _ => None
    }
}

public func switchCarSelectionToAwaitingVin(db: Db, chatExternalId: String, nonce: String): ?String {
    match (db.json("update pending_car_selections set status = 'awaiting_vin', updated_at = now() where chat_source = 'website' " +
        "and chat_external_id = $1 and status = 'awaiting_choice' and nonce = $2 and expires_at > now() " +
        "returning to_jsonb(query_text)::text", [chatExternalId, nonce])) {
        case query: JsonString => query.getValue()
        case _ => None
    }
}

public func consumeAwaitingVinSelection(db: Db, chatExternalId: String): ?String {
    match (db.json("update pending_car_selections set status = 'consumed', updated_at = now() where chat_source = 'website' " +
        "and chat_external_id = $1 and status = 'awaiting_vin' and expires_at > now() returning to_jsonb(query_text)::text",
        [chatExternalId])) {
        case query: JsonString => query.getValue()
        case _ => None
    }
}

public func findOpenCarSelection(db: Db, chatExternalId: String): ?String {
    match (db.json("select to_jsonb(query_text)::text from pending_car_selections where chat_source = 'website' and " +
        "chat_external_id = $1 and status in ('awaiting_choice', 'awaiting_vin') and expires_at > now() order by id desc limit 1",
        [chatExternalId])) {
        case query: JsonString where query.getValue().trimAscii() != "" => query.getValue().trimAscii()
        case _ => None
    }
}

public func clearOpenCarSelection(db: Db, chatExternalId: String): Unit {
    db.query("update pending_car_selections set status = 'expired', updated_at = now() where chat_source = 'website' and " +
        "chat_external_id = $1 and status in ('awaiting_choice', 'awaiting_vin')", [chatExternalId])
    ()
}

public func openCarChoice(db: Db, chatExternalId: String): ?(String, Array<Int64>) {
    let row = objectAt(Some(db.json("select jsonb_build_object('nonce', nonce, 'cars', to_jsonb(offered_car_ids))::text from " +
        "pending_car_selections where chat_source = 'website' and chat_external_id = $1 and status = 'awaiting_choice' and " +
        "expires_at > now() order by id desc limit 1", [chatExternalId])))
    let nonce = jsonText(row, "nonce")
    if (nonce == "") {
        return None
    }
    let cars = match (row.get("cars")) {
        case Some(list: JsonArray) => list.getItems() |> filterMap { id: JsonValue => Int64.tryParse(jsonScalar(id)) } |> collectArray
        case _ => Array<Int64>()
    }
    (nonce, cars)
}

public class CarPrompt {
    public CarPrompt(public let kind: String, public let text: String, public let cars: Array<JsonObject>,
        public let nonce: String) {}

    public func payload(): JsonObject {
        let options = ArrayList<JsonValue>()
        for (car in cars) {
            options.add(jsonOf([("id", JsonString(jsonScalar(car.get("id")))), ("label", JsonString(formatCarButtonLabel(car)))]))
        }
        options.add(jsonOf([("id", JsonString(CAR_OPTION_OTHER)), ("label", JsonString("Другой автомобиль"))]))
        jsonOf([("kind", JsonString(PROMPT_CHOOSE_CAR)), ("nonce", JsonString(nonce)), ("text", JsonString(text)),
            ("options", JsonArray(options))])
    }
}

public let CAR_CHOICE_QUESTION_LEAD = "Уточните, пожалуйста, для какого автомобиля нужна деталь"
public let CAR_CHOICE_UNREAD_MESSAGE = "Не понял, для какого это автомобиля. Напишите марку и модель (например, «Subaru Forester»), " +
    "пришлите VIN-код (17 символов) или выберите машину кнопкой выше."

public func askedCarChoiceLast(stored: ArrayList<JsonObject>): Bool {
    lastAssistantText(stored).map { text: String => text.trimAscii().startsWith(CAR_CHOICE_QUESTION_LEAD) } ?? false
}

public func promptForCarSelection(db: Db, userId: ?Int64, chatExternalId: String, partQuery: String): CarPrompt {
    let offered = loadClientCars(db, userId) |> filter { car: JsonObject => jsonText(car, "vin").trimAscii() != "" } |>
        take(MAX_OFFERED_CARS) |> collectArray
    if (offered.isEmpty()) {
        openCarSelection(db, chatExternalId, partQuery, [], "awaiting_vin")
        return CarPrompt("need_vin", VIN_REQUEST_MESSAGE, [], "")
    }
    let nonce = openCarSelection(db, chatExternalId, partQuery, offered |> map { car: JsonObject =>
        (car.get("id").flatMap { v: JsonValue => (v as JsonInt)?.getValue() }) ?? 0 } |> collectArray, "awaiting_choice")
    var lines = ArrayList<String>()
    for (i in 0..offered.size) {
        lines.add("${i + 1}. ${formatCarButtonLabel(offered[i])}")
    }
    let list = String.join(lines.toArray(), delimiter: "\n")
    CarPrompt("choose_car", "${CAR_CHOICE_QUESTION_LEAD}:\n${list}\n\n" +
        "Напишите номер из списка или пришлите VIN-код нужного автомобиля.", offered, nonce)
}

public func resolveSelectedCar(db: Db, userId: Int64, carId: Int64): ?(String, JsonObject) {
    let car = (loadClientCars(db, userId) |> filter { c: JsonObject => jsonScalar(c.get("id")) == carId.toString() } |> first) ??
        return None
    let vin = normalizeVin(jsonText(car, "vin")) ?? return None
    (vin, car)
}

func vendorField(value: String): ?String {
    let trimmed = value.trimAscii()
    if (trimmed == "" || trimmed.toRuneArray().size > MAX_VENDOR_FIELD) { None } else { trimmed }
}

public class VehicleConfig {
    public VehicleConfig(public let make: String, public let model: String, public let year: ?Int64, public let engine: String,
        public let transmission: String, public let driveType: String, public let fuelType: String) {}
}

func attributeValue(attributes: ArrayList<JsonObject>, keys: Array<String>, labels: Array<String>): String {
    for (attr in attributes) {
        let key = jsonText(attr, "key").trimAscii().toAsciiLower()
        if (!ENGINE_SERIAL_KEYS.contains(key) && keys.contains(key) && jsonText(attr, "value").trimAscii() != "") {
            return jsonText(attr, "value").trimAscii()
        }
    }
    for (attr in attributes) {
        let key = jsonText(attr, "key").trimAscii().toAsciiLower()
        let label = jsonText(attr, "name").toLower()
        if (!ENGINE_SERIAL_KEYS.contains(key) && (labels |> any { l: String => label.contains(l) }) &&
            jsonText(attr, "value").trimAscii() != "") {
            return jsonText(attr, "value").trimAscii()
        }
    }
    ""
}

public func readVehicleConfig(vinCar: JsonObject): ?VehicleConfig {
    let make = jsonText(vinCar, "brand").trimAscii()
    let model = jsonText(vinCar, "name").trimAscii()
    if (make == "" || model == "") {
        return None
    }
    let attributes = jsonObjects(vinCar.get("attributes"))
    VehicleConfig(make, model, deriveVehicleYear(attributes, primaryKey: "model_year", fallbackKey: "date"),
        attributeValue(attributes, ENGINE_KEYS, ENGINE_LABELS), attributeValue(attributes, TRANSMISSION_KEYS, TRANSMISSION_LABELS),
        attributeValue(attributes, DRIVE_KEYS, DRIVE_LABELS), attributeValue(attributes, FUEL_KEYS, FUEL_LABELS))
}

public func normalizeSpec(value: String): String {
    let out = StringBuilder()
    var pendingSpace = false
    for (rune in value.trimAscii().toUpper().toRuneArray()) {
        let kept = rune.isAsciiNumber() || (rune >= r'A' && rune <= r'Z') || (rune >= r'А' && rune <= r'Я') || rune == r'Ё'
        if (kept) {
            if (pendingSpace && out.size > 0) {
                out.append(r' ')
            }
            pendingSpace = false
            out.append(rune)
        } else {
            pendingSpace = true
        }
    }
    out.toString()
}

public func vehicleFingerprint(config: VehicleConfig): (?String, Array<String>) {
    let make = normalizeSpec(config.make)
    let model = normalizeSpec(config.model)
    let specs = [("driveType", normalizeSpec(config.driveType)), ("engine", normalizeSpec(config.engine)),
        ("fuelType", normalizeSpec(config.fuelType)), ("transmission", normalizeSpec(config.transmission))]
    let missing = ArrayList<String>()
    if (make == "") {
        missing.add("make")
    }
    if (model == "") {
        missing.add("model")
    }
    if (config.year.isNone()) {
        missing.add("year")
    }
    if (specs[0][1] == "" && specs[1][1] == "" && specs[3][1] == "") {
        missing.add("engine|transmission|driveType")
    }
    if (!missing.isEmpty()) {
        return (None, missing.toArray())
    }
    let canonical = jsonOf([("driveType", JsonString(specs[0][1])), ("engine", JsonString(specs[1][1])),
        ("fuelType", JsonString(specs[2][1])), ("make", JsonString(make)), ("model", JsonString(model)),
        ("transmission", JsonString(specs[3][1])), ("v", JsonInt(1)), ("year", JsonInt(config.year.getOrThrow()))])
    (sha256(canonical.toString()), [])
}

public func recordReferenceVin(db: Db, vin: String, vinCar: JsonObject, catalog: String): Bool {
    let valid = normalizeVin(vin) ?? return false
    let config = readVehicleConfig(vinCar) ?? return false
    let fingerprint = vehicleFingerprint(config)[0] ?? return false
    try {
        db.query("insert into vehicle_reference_vins (fingerprint, vin, make, model, year, engine, transmission, drive_type, " +
            "fuel_type, catalog) values ($1, $2, $3, $4, $5::int, nullif($6, ''), nullif($7, ''), nullif($8, ''), nullif($9, ''), " +
            "nullif($10, '')) on conflict (fingerprint) do update set fail_count = 0",
            [fingerprint, valid, config.make, config.model, config.year.map { y: Int64 => y.toString() }, config.engine,
                config.transmission, config.driveType, config.fuelType, catalog])
        true
    } catch (e: PgError) {
        println("[VehicleReference] failed to record reference vin: ${e.message}")
        false
    }
}

public func lookupReferenceVin(db: Db, config: VehicleConfig): ?(Int64, String) {
    let fingerprint = vehicleFingerprint(config)[0] ?? return None
    match (db.json("select jsonb_build_object('id', id, 'vin', vin)::text from vehicle_reference_vins where fingerprint = $1 " +
        "and fail_count < $2", [fingerprint, MAX_REFERENCE_FAILURES.toString()])) {
        case row: JsonObject => (Int64.tryParse(jsonScalar(row.get("id"))) ?? 0, jsonText(row, "vin"))
        case _ => None
    }
}

public func markReferenceUsed(db: Db, referenceId: Int64): Unit {
    db.query("update vehicle_reference_vins set use_count = use_count + 1, last_used_at = now() where id = $1",
        [referenceId.toString()])
}

public func markReferenceFailed(db: Db, referenceId: Int64): Unit {
    db.query("update vehicle_reference_vins set fail_count = fail_count + 1 where id = $1", [referenceId.toString()])
}

public func persistSearchedCar(db: Db, userId: ?Int64, vin: String, vendorCar: ?JsonObject): Bool {
    let valid = normalizeVin(vin) ?? return false
    let owner = userId ?? return false
    if (loadClientCars(db, owner) |> any { car: JsonObject => jsonText(car, "vin").trimAscii().toAsciiUpper() == valid }) {
        return true
    }
    let car = vendorCar ?? JsonObject()
    let config = readVehicleConfig(car)
    try {
        db.query("insert into cars (user_id, vin, make, model, year, engine, transmission, drive_type, fuel_type) values " +
            "($1, $2, $3, $4, $5::int, $6, $7, $8, $9) on conflict (user_id, vin) do update set unbound_at = null",
            [owner.toString(), valid, vendorField(jsonText(car, "brand")), vendorField(jsonText(car, "name")),
                config.flatMap { c: VehicleConfig => c.year }.map { y: Int64 => y.toString() },
                config.flatMap { c: VehicleConfig => vendorField(c.engine) },
                config.flatMap { c: VehicleConfig => vendorField(c.transmission) },
                config.flatMap { c: VehicleConfig => vendorField(c.driveType) },
                config.flatMap { c: VehicleConfig => vendorField(c.fuelType) }])
        true
    } catch (e: PgError) {
        println("[CarSelection] failed to attach searched car: ${e.message}")
        false
    }
}

public func engineLitres(value: String): ?Float64 {
    let text = value.toLower()
    if (let Some(cc) <- CUBIC_CENTIMETRES.find(text)) {
        let litres = Float64(leadingNumber(cc.matchString())) / 1000.0
        if (litres >= MIN_LITRES && litres <= MAX_LITRES) {
            return Float64(Int64(litres * 10.0 + 0.5)) / 10.0
        }
    }
    if (let Some(dec) <- DECIMAL_LITRES.find(text)) {
        let digits = dec.matchString().toRuneArray() |> filter { r: Rune => r.isAsciiNumber() } |> collectArray
        let litres = Float64(UInt32(digits[0]) - UInt32(r'0')) + Float64(UInt32(digits[1]) - UInt32(r'0')) / 10.0
        if (litres >= MIN_LITRES && litres <= MAX_LITRES) {
            return litres
        }
    }
    None
}

func leadingNumber(text: String): Int64 {
    var value = 0
    for (rune in text.toRuneArray()) {
        if (!rune.isAsciiNumber()) {
            break
        }
        value = value * 10 + Int64(UInt32(rune) - UInt32(r'0'))
    }
    value
}

func litresText(litres: Float64): String {
    let tenths = Int64(litres * 10.0 + 0.5)
    if (tenths % 10 == 0) { "${tenths / 10}" } else { "${tenths / 10}.${tenths % 10}" }
}

public func specGapForContext(context: ?CarContext): Bool {
    let car = context ?? return false
    let (_, missing) = vehicleFingerprint(VehicleConfig(car.make, car.model, car.year, car.engine, "", "", ""))
    missing.size == 1 && missing[0] == "engine|transmission|driveType"
}

public func engineVolumeQuestion(context: ?CarContext): String {
    let label = context.map { car: CarContext => String.join([car.make, car.model, car.year.map { y: Int64 => y.toString() } ?? ""] |>
        filter { v: String => v.trimAscii() != "" } |> collectArray, delimiter: " ") } ?? ""
    let about = if (label == "") { "" } else { " вашего ${label}" }
    "Подскажите, пожалуйста, объём двигателя${about} — например 1.4 или 1.6. Он нужен, чтобы деталь точно подошла: " +
        "${ENGINE_QUESTION_MARKER}, и запчасти у них отличаются. Если под рукой есть VIN (17 символов), можно прислать его — " +
        "это тоже подойдёт."
}

func lastAssistantText(stored: ArrayList<JsonObject>): ?String {
    for (i in stored.size - 1..=0 : -1) {
        if (jsonText(stored[i], "role") == "assistant") {
            return jsonText(stored[i], "text")
        }
    }
    None
}

public func askedEngineVolumeLast(stored: ArrayList<JsonObject>): Bool {
    lastAssistantText(stored).map { text: String => text.contains(ENGINE_QUESTION_MARKER) } ?? false
}

public func engineAnswerFromHistory(stored: ArrayList<JsonObject>, userText: String): ?String {
    let value = userText.trimAscii()
    if (value == "" || VIN_TOKEN.find(value.toAsciiUpper()).isSome() || !askedEngineVolumeLast(stored)) {
        return None
    }
    engineLitres(value).map { litres: Float64 => litresText(litres) }
}

public class SearchCarChoice {
    public var status = "resolved"
    public var vin = ""
    public var kind = ""
    public var referenceId: ?Int64 = None
    public var car: ?JsonObject = None
    public var reply = ""
    public var prompt: ?JsonObject = None
    public var persist = true
    public var described: ?CarContext = None
    public var questionTag = ""
}

public func chooseSearchCar(db: Db, userId: ?Int64, chatExternalId: String, partName: String, turnVin: String,
    composerCarVin: String, modelVin: String, stored: ArrayList<JsonObject>, messages: ArrayList<JsonObject>, userText: String,
    agent: ?ChatAgent, model: String, pickSaved!: (Array<JsonObject>, Array<String>) -> ?Int64 = {
        cars: Array<JsonObject>, texts: Array<String> => jevPickSavedCar(cars, texts) }, selection!: ?VehicleOverride = None,
    telegram!: Bool = false): SearchCarChoice {
    let choice = SearchCarChoice()
    let cars = loadClientCars(db, userId)
    let different = wantsDifferentCar(userText)
    let active = if (different) {
        None<String>
    } else if (let Some(chosen) <- selection) {
        chosen.vin
    } else if (composerCarVin.trimAscii() != "") {
        composerCarVin
    } else {
        readActiveCarVin(stored)
    }
    let historyVins = if (selection.isSome()) { Array<String>() } else { collectHistoryVins(stored) }
    let decision = resolveSearchVin(turnVin, active, modelVin, historyVins, cars, different)
    if (decision.status == "resolved") {
        choice.vin = decision.vin
        choice.car = cars |> filter { car: JsonObject => jsonText(car, "vin").trimAscii().toAsciiUpper() == decision.vin } |> first
        choice.kind = if (choice.car.isSome()) { "owned_car" } else { "user_vin" }
        return choice
    }
    let described = describedCarFor(carFromConversation(stored, userText), { =>
        describeSearchCar(cars, messages, agent, model, pickSaved: pickSaved) }).map { car: VehicleSpec =>
        if (car.engine == "") {
            car.engine = engineAnswerFromHistory(stored, userText) ?? ""
        }
        car
    }
    let engineAsked = (described.map { car: VehicleSpec => car.engineUnknown } ?? false) || askedEngineVolumeLast(stored)
    if (let Some((id, vin)) <- described.flatMap { car: VehicleSpec => findReferenceForDescribedCar(db, car, engineAsked: engineAsked) }) {
        if (let Some(used) <- id) {
            markReferenceUsed(db, used)
        }
        choice.vin = vin
        choice.kind = "reference"
        choice.referenceId = id
        return choice
    }
    let context = described.map { car: VehicleSpec => car.context() }
    if (!engineAsked && specGapForContext(context)) {
        promptForCarSelection(db, userId, chatExternalId, partName)
        choice.status = "prompt"
        choice.reply = engineVolumeQuestion(context)
        choice.questionTag = buildCarQuestionTag(partName)
        return choice
    }
    if (describedCarComplete(described, engineAsked: engineAsked)) {
        choice.kind = "described"
        choice.described = context
        return choice
    }
    if (!telegram && askedCarChoiceLast(stored)) {
        choice.status = "prompt"
        choice.reply = CAR_CHOICE_UNREAD_MESSAGE
        return choice
    }
    let prompt = promptForCarSelection(db, userId, chatExternalId, partName)
    choice.status = "prompt"
    if (prompt.kind == "choose_car") {
        choice.reply = prompt.text
        choice.prompt = prompt.payload()
    } else {
        choice.reply = buildCarDetailsQuestion(carDetailsGap(described, engineAsked: engineAsked), car: described, partName: partName)
        choice.questionTag = buildCarQuestionTag(partName)
    }
    choice
}
