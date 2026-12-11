package carmax_server.services

import std.collection.*
import std.convert.*
import std.regex.*
import std.sort.*
import std.unicode.*
import stdx.encoding.hex.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

public let SESSION_EVENT_TYPES = ["text", "photo", "voice", "contact", "client_action", "unsupported", "session_started",
    "worker_assigned", "box_assigned", "parts_proposal_sent", "part_replace_requested", "part_keep_old_requested",
    "part_marked_reusable", "part_marked_must_buy", "part_analog_search_retried", "part_analogs_sent", "part_analog_selected",
    "part_analogs_declined", "part_manual_sourcing_noted", "part_must_buy_batch_sent", "part_must_buy_batch_confirmed",
    "part_must_buy_batch_declined", "repair_work_logged", "repair_work_notified", "repair_work_cost_corrected", "admin_note",
    "session_ended", "pickup_notification_sent", "part_order_attached", "part_order_detached", "shop_parts_needed",
    "worker_report"]
let ARRIVAL_STATUSES = "('scheduled', 'in-progress')"
const PLATE_LIKELY_THRESHOLD = 0.75
const MAX_CANDIDATE_ROWS = 10
const MAX_SESSION_PAGE = 100
const MAX_TIMELINE_PAGE = 200
const SESSION_GRACE_MINUTES = 180
const MAX_SHOP_PART_NAME = 200
const MAX_SHOP_PARTS = 10
const SHOP_PARTS_CARRY_DAYS = 30
const MAX_NOTE_TEXT = 2000
const MAX_WALK_IN_NAME = 120
const MIN_WALK_IN_NAME = 2
const MAX_MODEL_WORDS = 2
let BOX_WORDS = ["бокс", "бокc", "box"]
let BOX_NUMBER_PREFIXES = ["номер", "nomer", "no", "№", "#"]
let BOX_ORDINAL_SUFFIXES = ["-й", "-ый", "-ом", "й", "ый", "ом"]
let WALK_IN_MAKES: Array<(String, Array<String>)> = [("Toyota", ["toyota", "тойота", "тоёта"]), ("Lexus", ["lexus", "лексус"]),
    ("Nissan", ["nissan", "ниссан", "нисан"]), ("Infiniti", ["infiniti", "инфинити"]), ("Honda", ["honda", "хонда"]),
    ("Mazda", ["mazda", "мазда"]), ("Mitsubishi", ["mitsubishi", "мицубиси", "митсубиси", "митсубиши"]),
    ("Subaru", ["subaru", "субару"]), ("Suzuki", ["suzuki", "сузуки"]),
    ("Hyundai", ["hyundai", "хендай", "хёндай", "хюндай", "хундай"]), ("Kia", ["kia", "киа"]),
    ("Chevrolet", ["chevrolet", "шевроле", "шевролет"]), ("Daewoo", ["daewoo", "дэу", "деу"]), ("Ravon", ["ravon", "равон"]),
    ("Volkswagen", ["volkswagen", "vw", "фольксваген"]), ("Audi", ["audi", "ауди"]), ("BMW", ["bmw", "бмв"]),
    ("Mercedes-Benz", ["mercedes-benz", "mercedes", "мерседес", "мерс"]), ("Skoda", ["skoda", "шкода"]),
    ("Renault", ["renault", "рено"]), ("Peugeot", ["peugeot", "пежо"]), ("Citroen", ["citroen", "ситроен"]),
    ("Opel", ["opel", "опель"]), ("Ford", ["ford", "форд"]), ("Volvo", ["volvo", "вольво"]),
    ("Land Rover", ["land rover", "ленд ровер", "лэнд ровер"]), ("Porsche", ["porsche", "порше"]), ("Jeep", ["jeep", "джип"]),
    ("Lada", ["lada", "лада", "ваз"]), ("UAZ", ["uaz", "уаз"]), ("GAZ", ["gaz", "газ"]), ("Geely", ["geely", "джили"]),
    ("Chery", ["chery", "чери"]), ("Haval", ["haval", "хавал", "хавейл"]), ("Changan", ["changan", "чанган"]),
    ("JAC", ["jac", "джак"]), ("Exeed", ["exeed", "эксид"]), ("Tesla", ["tesla", "тесла"])]
let MODEL_STOP_WORDS = ["в", "во", "на", "и", "с", "со", "к", "по", "у", "бокс", "боксе", "бокса", "box", "номер", "госномер",
    "гос", "номером", "заехала", "заехал", "приехала", "приехал", "стоит", "встала", "встал", "машина", "машину",
    "автомобиль", "авто", "клиент", "клиента", "мастер", "arrived", "in"]

public func normalizeTokens(text: String): Array<String> {
    let tokens = ArrayList<String>()
    let current = StringBuilder()
    for (c in text.toLower().replace("ё", "е").toRuneArray()) {
        if (c.isLetter() || c.isNumber()) {
            current.append(c)
        } else if (current.size > 0) {
            tokens.add(current.toString())
            current.reset()
        }
    }
    if (current.size > 0) {
        tokens.add(current.toString())
    }
    tokens.toArray()
}

public func containsTokenSequence(haystack: Array<String>, needle: Array<String>): Bool {
    if (needle.isEmpty() || needle.size > haystack.size) {
        return false
    }
    for (start in 0..(haystack.size - needle.size + 1)) {
        var same = true
        for (offset in 0..needle.size) {
            if (haystack[start + offset] != needle[offset]) {
                same = false
                break
            }
        }
        if (same) {
            return true
        }
    }
    false
}

func boxDigit(text: String): ?Int64 {
    let runes = text.toRuneArray()
    if (runes.size == 1 && runes[0] >= r'1' && runes[0] <= r'4') {
        Some(Int64(UInt32(runes[0]) - UInt32(r'0')))
    } else {
        None
    }
}

func boxWordRest(word: String): ?String {
    for (root in BOX_WORDS) {
        if (word.startsWith(root)) {
            return word[root.size..]
        }
    }
    None
}

public func extractBoxNumber(text: String): ?Int64 {
    let words = text.toLower().split(" ", removeEmpty: true) |> map { w: String => trimChars(w.trimAscii(), "", ".,;:!?") } |>
        filter { w: String => w != "" } |> collectArray
    for (i in 0..words.size) {
        if (let Some(rest) <- boxWordRest(words[i])) {
            let inline = trimChars(rest, ".,:;-", "")
            if (let Some(digit) <- boxDigit(trimChars(inline, "№#", ""))) {
                return digit
            }
            var j = i + 1
            while (j < words.size && BOX_NUMBER_PREFIXES.contains(trimChars(words[j], "", ".,:;-"))) {
                j += 1
            }
            if (j < words.size) {
                if (let Some(digit) <- boxDigit(trimChars(words[j], "№#", ""))) {
                    return digit
                }
            }
        }
        if (i + 1 < words.size && boxWordRest(words[i + 1]).isSome() && words[i].size >= 1) {
            var head = words[i]
            for (suffix in BOX_ORDINAL_SUFFIXES where head.endsWith(suffix) && head.size > suffix.size) {
                head = head[..head.size - suffix.size]
                break
            }
            if (let Some(digit) <- boxDigit(head)) {
                return digit
            }
        }
    }
    None
}

func damerauLevenshtein(a: Array<Rune>, b: Array<Rune>): Int64 {
    if (a.isEmpty()) {
        return b.size
    }
    if (b.isEmpty()) {
        return a.size
    }
    let d = Array<Array<Int64>>(a.size + 1) { i => Array<Int64>(b.size + 1) { j => if (i == 0) { j } else if (j == 0) { i } else { 0 } } }
    for (i in 1..=a.size) {
        for (j in 1..=b.size) {
            let cost = if (a[i - 1] == b[j - 1]) { 0 } else { 1 }
            d[i][j] = min(min(d[i - 1][j] + 1, d[i][j - 1] + 1), d[i - 1][j - 1] + cost)
            if (i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1]) {
                d[i][j] = min(d[i][j], d[i - 2][j - 2] + cost)
            }
        }
    }
    d[a.size][b.size]
}

public func plateSimilarity(left: String, right: String): Float64 {
    let longest = max(left.toRuneArray().size, right.toRuneArray().size)
    if (longest == 0) {
        return 1.0
    }
    1.0 - Float64(damerauLevenshtein(left.toRuneArray(), right.toRuneArray())) / Float64(longest)
}

public class ArrivalCandidate {
    public ArrivalCandidate(public let reservationId: Int64, public let plate: String, public let carMake: String,
        public let appointmentAt: String, public let dayBucket: String) {}
    public var score = 0.0
    public var exact = false

    public func json(): JsonObject {
        jsonOf([("reservationId", JsonInt(reservationId)), ("plate", JsonString(plate)),
            ("appointmentAt", if (appointmentAt == "") { JsonNull() } else { JsonString(appointmentAt) })])
    }
}

public struct ArrivalRanking {
    public ArrivalRanking(public let status: String, public let candidates: Array<ArrivalCandidate>) {}

    public prop exactMatch: ?ArrivalCandidate {
        get() { if (status == "exact") { candidates[0] } else { None } }
    }
}

func candidateOrder(a: ArrivalCandidate, b: ArrivalCandidate): Ordering {
    if (a.score != b.score) {
        return b.score.compare(a.score)
    }
    if (a.appointmentAt != b.appointmentAt) {
        return a.appointmentAt.compare(b.appointmentAt)
    }
    a.reservationId.compare(b.reservationId)
}

public func rankPlateCandidates(inputPlate: String, candidates: Array<ArrivalCandidate>): ArrivalRanking {
    let (input, inputValid) = normalizeLicencePlate(inputPlate)
    for (candidate in candidates) {
        let (canonical, valid) = normalizeLicencePlate(candidate.plate)
        candidate.exact = inputValid && valid && canonical != "" && canonical == input
        candidate.score = plateSimilarity(input, canonical)
    }
    let exact = candidates |> filter { c: ArrivalCandidate => c.exact } |> collectArray
    if (exact.size == 1) {
        return ArrivalRanking("exact", exact)
    }
    if (exact.size > MAX_CANDIDATE_ROWS) {
        return ArrivalRanking("refine_required", [])
    }
    if (exact.size > 1) {
        let sorted = exact.clone()
        sort(sorted, by: candidateOrder, stable: true)
        return ArrivalRanking("collision", sorted)
    }
    let likely = candidates |> filter { c: ArrivalCandidate => c.score >= PLATE_LIKELY_THRESHOLD } |> collectArray
    sort(likely, by: candidateOrder, stable: true)
    if (likely.isEmpty()) {
        ArrivalRanking("no_match", [])
    } else {
        ArrivalRanking("likely", likely[0..min(likely.size, MAX_CANDIDATE_ROWS)])
    }
}

func loadArrivalCandidates(db: Db): Array<ArrivalCandidate> {
    let rows = db.json("select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'plate', r.client_car_license_plate, " +
        "'make', r.client_car_make, 'at', ${appointmentSql()}, 'bucket', case when ${appointmentSql()} < ${todayStartSql()} " +
        "then 'previous' when ${appointmentSql()} >= ${todayStartSql()} + interval '1 day' then 'next' else 'current' end)), " +
        "'[]')::text from reservations r where r.status in ${ARRIVAL_STATUSES} and btrim(coalesce(r.client_car_license_plate, " +
        "'')) <> '' and r.date >= ${todayStartSql()} - interval '1 day' and r.date < ${todayStartSql()} + interval '2 days'", [])
    jsonObjects(rows) |> map { row: JsonObject => ArrivalCandidate(integer(row, "id") ?? 0, jsonText(row, "plate"),
        jsonText(row, "make"), instantText(row.get("at")), jsonText(row, "bucket")) } |> collectArray
}

public func extractCarBrandToken(text: String, candidateMakes: Array<String>): ?String {
    let tokens = normalizeTokens(text)
    let makes = HashSet<String>(candidateMakes |> filter { m: String => m != "" } |> collectArray).toArray()
    sort(makes, by: { a: String, b: String => b.size.compare(a.size) }, stable: true)
    for (make in makes where containsTokenSequence(tokens, normalizeTokens(make))) {
        return make
    }
    None
}

public func classifyBrandMatch(text: String, candidateMakes: Array<String>, matchedMake: String): String {
    let stated = extractCarBrandToken(text, candidateMakes) ?? return "unstated"
    let matched = normalizeTokens(matchedMake)
    if (matched.isEmpty()) {
        return "unstated"
    }
    if (containsTokenSequence(matched, normalizeTokens(stated))) { "match" } else { "mismatch" }
}

public struct ArrivalResolution {
    public ArrivalResolution(public let ranking: ArrivalRanking, public let statedMake: ?String,
        public let candidateMakes: Array<String>) {}

    public prop autoStart: Bool {
        get() { ranking.status == "exact" }
    }
}

public func resolveArrivalCandidates(db: Db, text: String): ArrivalResolution {
    let candidates = loadArrivalCandidates(db)
    let ranked = rankPlateCandidates(extractPlateToken(text), candidates)
    let makes = candidates |> map { c: ArrivalCandidate => c.carMake } |> collectArray
    let stated = extractCarBrandToken(text, makes)
    if (let Some(found) <- ranked.exactMatch) {
        if (found.dayBucket != "current") {
            return ArrivalResolution(ArrivalRanking("exact_adjacent_day", ranked.candidates), stated, makes)
        }
    }
    if (let Some(make) <- stated) {
        if (ranked.status == "collision" || ranked.status == "likely") {
            let narrowed = ranked.candidates |> filter { c: ArrivalCandidate =>
                containsTokenSequence(normalizeTokens(c.carMake), normalizeTokens(make)) } |> collectArray
            if (narrowed.size > 0 && narrowed.size < ranked.candidates.size) {
                return ArrivalResolution(ArrivalRanking(ranked.status, narrowed), stated, makes)
            }
        }
    }
    ArrivalResolution(ranked, stated, makes)
}

public func resolveWorkerMention(db: Db, text: String): JsonObject {
    let tokens = normalizeTokens(text)
    if (tokens.isEmpty()) {
        return jsonOf([("outcome", JsonString("none"))])
    }
    let matches = jsonObjects(db.json("select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name) order by id), " +
        "'[]')::text from workers where archived_at is null", [])) |> filter { w: JsonObject =>
        containsTokenSequence(tokens, normalizeTokens(jsonText(w, "name"))) } |> collectArray
    match (matches.size) {
        case 0 => jsonOf([("outcome", JsonString("none"))])
        case 1 => jsonOf([("outcome", JsonString("resolved")), ("worker", matches[0])])
        case _ =>
            let list = JsonArray()
            for (worker in matches) {
                list.add(worker)
            }
            jsonOf([("outcome", JsonString("ambiguous")), ("workers", list)])
    }
}

public func extractWalkInPrefill(text: String): JsonObject {
    let (plate, valid) = normalizeLicencePlate(extractPlateToken(text))
    let words = normalizeTokens(text)
    var make: ?String = None
    var next = 0
    let aliases = ArrayList<(String, Array<String>)>()
    for ((canonical, names) in WALK_IN_MAKES) {
        for (name in names) {
            aliases.add((canonical, normalizeTokens(name)))
        }
    }
    sort(aliases, by: { a: (String, Array<String>), b: (String, Array<String>) => b[1].size.compare(a[1].size) }, stable: true)
    for (i in 0..words.size where make.isNone()) {
        for ((canonical, parts) in aliases where i + parts.size <= words.size) {
            if (words[i..i + parts.size] == parts) {
                make = canonical
                next = i + parts.size
                break
            }
        }
    }
    let model = ArrayList<String>()
    if (make.isSome()) {
        var i = next
        while (i < words.size && model.size < MAX_MODEL_WORDS) {
            let word = words[i]
            if (MODEL_STOP_WORDS.contains(word) || (valid && plate.contains(normalizeLicencePlate(word)[0]) && word.size > 1)) {
                break
            }
            if (model.isEmpty() && (word.toRuneArray() |> all { c: Rune => c.isAsciiNumber() })) {
                break
            }
            let runes = word.toRuneArray()
            model.add(if (runes.size <= 3 && !(runes |> any { c: Rune => c.isAsciiNumber() })) { word.toUpper() } else {
                "${String(runes[0..1]).toUpper()}${String(runes[1..])}" })
            i += 1
        }
    }
    jsonOf([("boxNumber", jsonIdOrNull(extractBoxNumber(text))), ("plate", if (valid) { JsonString(plate) } else { JsonNull() }),
        ("make", jsonOrNull(make)), ("model", jsonOrNull(if (model.isEmpty()) { None } else {
            String.join(model.toArray(), delimiter: " ") }))])
}

func occupiedBoxes(db: Db): JsonValue {
    db.json("select coalesce(jsonb_agg(distinct box_number order by box_number), '[]')::text from live_sessions " +
        "where status = 'active' and box_number is not null", [])
}

func activeWorkerChoices(db: Db): JsonValue {
    db.json("select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name) order by id), '[]')::text from workers " +
        "where archived_at is null", [])
}

func boxNumbersJson(): JsonArray {
    let out = JsonArray()
    for (number in REPAIR_BOX_NUMBERS) {
        out.add(JsonInt(number))
    }
    out
}

public func buildArrivalConfirmProps(db: Db, reservationId: Int64, text: String, candidateMakes: Array<String>,
    statedMake: ?String): ?JsonObject {
    let booking = match (db.json("select jsonb_build_object('name', r.client_name, 'make', r.client_car_make, 'model', " +
        "r.client_car_model, 'plate', r.client_car_license_plate, 'at', r.date)::text from reservations r where r.id = $1::int",
        [reservationId.toString()])) {
        case found: JsonObject => found
        case _ => return None
    }
    let make = jsonText(booking, "make")
    let label = joined([make, jsonText(booking, "model")], delimiter: " ")
    jsonOf([("reservationId", JsonInt(reservationId)), ("plate", JsonString(jsonText(booking, "plate"))),
        ("clientName", booking.get("name") ?? JsonNull()), ("carLabel", jsonOrNull(label.emptyToNone())),
        ("carMake", jsonOrNull(make.emptyToNone())), ("appointmentAt", booking.get("at") ?? JsonNull()),
        ("brandMatch", JsonString(classifyBrandMatch(text, if (candidateMakes.isEmpty()) { [make] } else { candidateMakes }, make))),
        ("statedMake", jsonOrNull(statedMake)), ("boxNumber", jsonIdOrNull(extractBoxNumber(text))),
        ("assignedWorkerId", JsonNull()), ("occupiedBoxes", occupiedBoxes(db)), ("boxNumbers", boxNumbersJson()),
        ("workers", activeWorkerChoices(db)), ("submissionKey", JsonString("arrival-${toHexString(mediaNames.nextBytes(MEDIA_NAME_BYTES))}"))])
}

let SHOP_PARTS_TAG = Regex("\\[SYSTEM_META:\\s*shop_parts=\"[0-9a-f]*\"\\]")

public func recordShopParts(db: Db, sessionId: Int64, partName: String, items: Array<String>): Unit {
    appendSessionEvent(db, sessionId, "system", "shop_parts_needed", jsonOf([("partName", JsonString(clipText(partName.trimAscii(),
        MAX_SHOP_PART_NAME))), ("items", stringArray(items |> map { item: String => clipText(item.trimAscii(), MAX_SHOP_PART_NAME) } |>
        filter { item: String => item != "" } |> take(MAX_SHOP_PARTS) |> collectArray))]))
    ()
}

public func activeSessionForCar(db: Db, userId: Int64, vin: String): ?Int64 {
    let rows = jsonObjects(db.json("select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'vin', upper(coalesce(c.vin, ''))) " +
        "order by s.created_at desc, s.id desc), '[]')::text from live_sessions s left join cars c on c.id = s.car_id where " +
        "s.user_id = $1::int and s.status = 'active'", [userId.toString()]))
    let wanted = vin.trimAscii().toAsciiUpper()
    if (wanted == "") {
        return if (rows.size == 1) { integer(rows[0], "id") } else { None }
    }
    let exact = rows |> filter { row: JsonObject => jsonText(row, "vin") == wanted } |> first
    let matching = if (exact.isSome()) { exact } else { rows |> filter { row: JsonObject => jsonText(row, "vin") == "" } |> first }
    matching.flatMap { row: JsonObject => integer(row, "id") }
}

public func carryPromisedShopParts(db: Db, sessionId: Int64): Int64 {
    try {
        let session = objectAt(db.json("select jsonb_build_object('user', s.user_id, 'vin', upper(coalesce(c.vin, '')))::text " +
            "from live_sessions s left join cars c on c.id = s.car_id where s.id = $1::int", [sessionId.toString()]))
        let userId = integer(session, "user") ?? return 0
        let chat = telegramChatOf(db, userId) ?? return 0
        let carVin = jsonText(session, "vin")
        let texts = db.query("select m.text from chat_messages m join chats c on c.id = m.chat_id where c.source = 'website' and " +
            "c.external_id = $1 and m.role = 'assistant' and m.text like '%shop_parts=%' and m.created_at > greatest(now() - " +
            "make_interval(days => $3::int), coalesce((select max(p.created_at) from live_sessions p join live_sessions s on " +
            "s.id = $2::int where p.user_id = s.user_id and p.id <> s.id and (s.car_id is null or p.car_id = s.car_id)), " +
            "'-infinity'::timestamptz))", ["${TELEGRAM_CHAT_PREFIX}${chat}", sessionId.toString(), SHOP_PARTS_CARRY_DAYS.toString()])
        var carried = 0
        for (text in texts) {
            for (found in SHOP_PARTS_TAG.findAll(text ?? "")) {
                let promise = objectAt(tagJson(found.matchString(), SHOP_PARTS_TAG))
                let promisedVin = jsonText(promise, "v").trimAscii().toAsciiUpper()
                let items = jsonStrings(promise.get("i"))
                if (jsonText(promise, "p") == "" || items.isEmpty() || (carVin != "" && promisedVin != "" && promisedVin != carVin)) {
                    continue
                }
                recordShopParts(db, sessionId, jsonText(promise, "p"), items)
                carried++
            }
        }
        carried
    } catch (e: Exception) {
        eprintln("[ShopParts] carry failed for session ${sessionId}: ${e.message}")
        0
    }
}

public func appendSessionEvent(db: Db, sessionId: Int64, direction: String, kind: String, payload: JsonObject,
    actorWorkerId!: ?Int64 = None, externalEventId!: ?String = None): Int64 {
    if (!SESSION_EVENT_TYPES.contains(kind)) {
        throw IllegalArgumentException("unknown session event type ${kind}")
    }
    let inserted = db.query("insert into session_events (session_id, direction, type, payload, actor_worker_id, external_event_id) " +
        "values ($1::int, $2, $3, $4::jsonb, $5::int, $6) on conflict (external_event_id) where external_event_id is not null " +
        "do nothing returning id::text", [sessionId.toString(), direction, kind, payload.toString(),
        actorWorkerId.map { id: Int64 => id.toString() }, externalEventId])
    if (!inserted.isEmpty()) {
        db.query("update live_sessions set updated_at = now() where id = $1::int", [sessionId.toString()])
        return Int64.parse(inserted[0].getOrThrow())
    }
    Int64.parse(db.query("select id::text from session_events where external_event_id = $1", [externalEventId])[0].getOrThrow())
}

func lockSession(db: Db, sessionId: Int64): JsonObject {
    match (db.json("select to_jsonb(s)::text from live_sessions s where id = $1::int for update", [sessionId.toString()])) {
        case found: JsonObject => found
        case _ => throw workspaceError(404, "not_found", "Ремонт не найден")
    }
}

func workerRow(db: Db, workerId: Int64): ?JsonObject {
    match (db.json("select jsonb_build_object('id', id, 'name', name, 'speciality', speciality, 'archived', " +
        "archived_at is not null)::text from workers where id = $1::int", [workerId.toString()])) {
        case found: JsonObject => found
        case _ => None
    }
}

func recordLead(db: Db, sessionId: Int64, worker: JsonObject, actor: ?String): Unit {
    let workerId = jsonScalar(worker.get("id"))
    db.query("update live_session_workers set released_at = now(), released_by = $3 where session_id = $1::int " +
        "and worker_id = $2::int and released_at is null", [sessionId.toString(), workerId, actor])
    db.query("insert into live_session_workers (session_id, worker_id, assigned_by) values ($1::int, $2::int, $3) " +
        "on conflict (session_id, worker_id) where released_at is null do nothing", [sessionId.toString(), workerId, actor])
    appendSessionEvent(db, sessionId, "system", "worker_assigned", jsonOf([("workerId", worker.get("id").getOrThrow()),
        ("workerName", worker.get("name").getOrThrow())]))
}

func assignWorkerIfChanged(db: Db, session: JsonObject, worker: ?JsonObject): Bool {
    let chosen = worker ?? return false
    let sessionId = integer(session, "id").getOrThrow()
    if (integer(session, "assigned_worker_id") == integer(chosen, "id")) {
        return false
    }
    db.query("update live_sessions set assigned_worker_id = $2::int, updated_at = now() where id = $1::int",
        [sessionId.toString(), jsonScalar(chosen.get("id"))])
    recordLead(db, sessionId, chosen, None)
    true
}

func boxIfChanged(db: Db, session: JsonObject, box: ?Int64): Bool {
    let number = box ?? return false
    let sessionId = integer(session, "id").getOrThrow()
    if (integer(session, "box_number") == Some(number)) {
        return false
    }
    let taken = db.query("select id::text from live_sessions where status = 'active' and box_number = $1::int and id <> $2::int",
        [number.toString(), sessionId.toString()])
    if (!taken.isEmpty()) {
        throw workspaceError(409, "box_occupied", "Бокс ${number} уже занят. Выберите свободный бокс.",
            details: jsonOf([("occupiedBoxes", occupiedBoxes(db))]))
    }
    db.query("update live_sessions set box_number = $2::int, updated_at = now() where id = $1::int",
        [sessionId.toString(), number.toString()])
    appendSessionEvent(db, sessionId, "system", "box_assigned", jsonOf([("boxNumber", JsonInt(number))]))
    true
}

func arrivalWorkerEffects(db: Db, reservationId: Int64, worker: ?JsonObject): Unit {
    let chosen = worker ?? return
    let workerId = jsonScalar(chosen.get("id"))
    db.query("update reservation_repair_works set assigned_worker_id = $2::int where reservation_id = $1::int " +
        "and assigned_worker_id is null", [reservationId.toString(), workerId])
    db.query("insert into calendar_slots (date, worker_id, worker_speciality, time_period_from, time_period_to, reservation_id) " +
        "select (${appointmentSql()} at time zone ${tzLiteral()})::date, $2::int, $3, ${appointmentSql()}, case when " +
        "r.end_time ~ '^[0-9]{1,2}:[0-9]{2}$' then ((r.date at time zone ${tzLiteral()})::date + r.end_time::time) at time zone " +
        "${tzLiteral()} end, r.id from reservations r where r.id = $1::int and not exists (select 1 from calendar_slots c " +
        "where c.reservation_id = r.id and c.worker_id = $2::int)", [reservationId.toString(), workerId,
        jsonText(chosen, "speciality")])
}

func validWorker(db: Db, workerId: ?Int64): ?JsonObject {
    let id = workerId ?? return None
    let worker = workerRow(db, id) ?? throw workspaceError(404, "worker_not_found", "Мастер не найден. Выберите другого.")
    if (jsonTruthy(worker.get("archived"))) {
        throw workspaceError(409, "worker_archived", "Мастер в архиве")
    }
    worker
}

func validBox(box: ?Int64): ?Int64 {
    if (let Some(number) <- box) {
        if (!REPAIR_BOX_NUMBERS.contains(number)) {
            throw workspaceError(400, "invalid_box", "Бокс: от 1 до ${REPAIR_BOX_NUMBERS.size}")
        }
    }
    box
}

public struct SessionStart {
    public SessionStart(public let sessionId: Int64, public let created: Bool) {}
}

func resolveReservationCar(db: Db, reservation: JsonObject): ?Int64 {
    let cars = jsonObjects(db.json("select coalesce(jsonb_agg(jsonb_build_object('id', id, 'vin', upper(vin), 'plate', " +
        "license_plate) order by id), '[]')::text from cars where user_id = $1::int and unbound_at is null",
        [jsonScalar(reservation.get("client_id"))]))
    let vin = jsonText(reservation, "client_car_vin").toAsciiUpper().trimAscii()
    if (vin != "") {
        if (let Some(found) <- (cars |> filter { car: JsonObject => jsonText(car, "vin") == vin } |> first)) {
            return integer(found, "id")
        }
    }
    let (plate, valid) = normalizeLicencePlate(jsonText(reservation, "client_car_license_plate"))
    if (valid) {
        let matches = cars |> filter { car: JsonObject => normalizeLicencePlate(jsonText(car, "plate"))[0] == plate } |> collectArray
        if (matches.size == 1) {
            return integer(matches[0], "id")
        }
    }
    if (cars.size == 1) { integer(cars[0], "id") } else { None }
}

public func startBookedSession(db: Db, reservationId: Int64, workerId: ?Int64, box: ?Int64, force!: Bool = false): SessionStart {
    validBox(box)
    db.transaction<SessionStart> {
        let worker = validWorker(db, workerId)
        let reservation = match (db.json("select jsonb_build_object('id', r.id, 'client_id', r.client_id, 'status', r.status, " +
            "'plate', r.client_car_license_plate, 'client_car_vin', r.client_car_vin, 'client_car_license_plate', " +
            "r.client_car_license_plate, 'today', ${appointmentSql()} >= ${todayStartSql()} and ${appointmentSql()} < " +
            "${todayStartSql()} + interval '1 day')::text from reservations r where r.id = $1::int for update",
            [reservationId.toString()])) {
            case found: JsonObject => found
            case _ => throw workspaceError(409, "not_found", "Запись не найдена")
        }
        if (!["scheduled", "in-progress"].contains(jsonText(reservation, "status"))) {
            throw workspaceError(409, "not_eligible", "Эту запись нельзя принять")
        }
        if (!force) {
            if (!jsonTruthy(reservation.get("today"))) {
                throw workspaceError(409, "not_eligible", "Запись не на сегодня")
            }
            if (!normalizeLicencePlate(jsonText(reservation, "plate"))[1]) {
                throw workspaceError(409, "missing_plate", "В записи нет гос. номера")
            }
        }
        let existing = db.json("select to_jsonb(s)::text from live_sessions s where s.reservation_id = $1::int and " +
            "s.status = 'active' order by s.id desc limit 1", [reservationId.toString()])
        if (let Some(session) <- (existing as JsonObject)) {
            assignWorkerIfChanged(db, session, worker)
            boxIfChanged(db, session, box)
            arrivalWorkerEffects(db, reservationId, worker)
            return SessionStart(integer(session, "id").getOrThrow(), false)
        }
        if (let Some(number) <- box) {
            if (!db.query("select id::text from live_sessions where status = 'active' and box_number = $1::int",
                [number.toString()]).isEmpty()) {
                throw workspaceError(409, "box_occupied", "Бокс ${number} уже занят. Выберите свободный бокс.",
                    details: jsonOf([("occupiedBoxes", occupiedBoxes(db))]))
            }
        }
        let carId = resolveReservationCar(db, reservation)
        let clientId = jsonScalar(reservation.get("client_id"))
        if (!db.query("select id::text from live_sessions where user_id = $1::int and status = 'active' and car_id is not " +
            "distinct from $2::int", [clientId, carId.map { id: Int64 => id.toString() }]).isEmpty()) {
            throw workspaceError(409, "client_session_conflict", "У клиента уже открыт ремонт на этот автомобиль")
        }
        let sessionId = Int64.parse(db.query("insert into live_sessions (user_id, reservation_id, car_id, source, " +
            "assigned_worker_id, box_number) values ($1::int, $2::int, $3::int, 'booking', $4::int, $5::int) returning id::text",
            [clientId, reservationId.toString(), carId.map { id: Int64 => id.toString() },
                worker.map { w: JsonObject => jsonScalar(w.get("id")) }, box.map { b: Int64 => b.toString() }])[0].getOrThrow())
        appendSessionEvent(db, sessionId, "system", "session_started", jsonOf([("source", JsonString("booking")),
            ("reservationId", JsonInt(reservationId))]))
        if (let Some(chosen) <- worker) {
            recordLead(db, sessionId, chosen, None)
        }
        if (let Some(number) <- box) {
            appendSessionEvent(db, sessionId, "system", "box_assigned", jsonOf([("boxNumber", JsonInt(number))]))
        }
        arrivalWorkerEffects(db, reservationId, worker)
        db.query("update reservations set status = 'in-progress', updated_at = now() where id = $1::int and status = 'scheduled'",
            [reservationId.toString()])
        carryPromisedShopParts(db, sessionId)
        SessionStart(sessionId, true)
    }
}

func notifySessionStatus(db: Db, events: Events, sessionId: Int64, status: String): Unit {
    let row = objectAt(db.json("select jsonb_build_object('user', s.user_id, 'car', nullif(concat_ws(' ', coalesce(r.client_car_make, " +
        "c.make), coalesce(r.client_car_model, c.model), coalesce(r.client_car_license_plate, c.license_plate)), ''))::text " +
        "from live_sessions s left join reservations r on r.id = s.reservation_id left join cars c on c.id = s.car_id " +
        "where s.id = $1::int", [sessionId.toString()]))
    if (let Some(userId) <- integer(row, "user")) {
        if (let Some(message) <- buildNotification("live_session", sessionId, status, jsonText(row, "car"))) {
            notifyCustomer(db, events, userId, message)
        }
    }
}

public struct WalkInForm {
    public WalkInForm(public let name: String, public let phone: String, public let plate: String, public let make: ?String,
        public let model: ?String, public let box: ?Int64, public let workerId: ?Int64, public let customerUserId: ?Int64) {}
}

func walkInError(code: String, message: String, field: String): ApiError {
    workspaceError(400, code, message, details: jsonOf([("field", JsonString(field))]))
}

public func parseWalkInForm(body: JsonObject): WalkInForm {
    let name = normalizeName(jsonText(body, "name"))
    let length = name.toRuneArray().size
    if (length < MIN_WALK_IN_NAME || length > MAX_WALK_IN_NAME) {
        throw walkInError("invalid_name", "Укажите имя клиента (от 2 символов)", "name")
    }
    let phone = normalizePhone(jsonText(body, "phone")) ??
        throw walkInError("invalid_phone", "Проверьте номер телефона, например +7 777 123 45 67", "phone")
    let plateText = jsonText(body, "plate").trimAscii()
    if (plateText == "") {
        throw walkInError("missing_plate", "Укажите гос. номер автомобиля", "plate")
    }
    let (plate, valid) = normalizeLicencePlate(plateText)
    if (!valid) {
        throw walkInError("invalid_plate", "Гос. номер: буквы и цифры, например 128ABC02", "plate")
    }
    WalkInForm(name, phone, plate, cleanText(body.get("make"), MAX_MAKE, "Марка"), cleanText(body.get("model"), MAX_MODEL, "Модель"),
        validBox(integer(body, "boxNumber")), integer(body, "assignedWorkerId"), integer(body, "customerUserId"))
}

func walkInCandidate(db: Db, phone: String): ?JsonObject {
    match (db.json("select jsonb_build_object('userId', u.id, 'name', u.name, 'phone', u.phone, 'vehicles', coalesce((select " +
        "jsonb_agg(jsonb_build_object('id', c.id, 'label', nullif(concat_ws(' ', c.make, c.model), ''), 'plate', c.license_plate, " +
        "'make', c.make, 'model', c.model, 'vin', c.vin, 'year', c.year, 'color', c.color) order by c.id) from cars c " +
        "where c.user_id = u.id and c.unbound_at is null), '[]'))::text from users u where u.phone = $1", [phone])) {
        case found: JsonObject => found
        case _ => None
    }
}

func sameName(a: String, b: String): Bool {
    normalizeName(a).toLower().replace("ё", "е") == normalizeName(b).toLower().replace("ё", "е")
}

public func lookupWalkInCustomer(db: Db, rawPhone: String, name: String): JsonObject {
    let phone = normalizePhone(rawPhone) ?? return jsonOf([("valid", JsonBool(false)), ("phone", JsonNull()),
        ("candidates", JsonArray()), ("match", JsonNull())])
    let candidate = walkInCandidate(db, phone)
    let list = JsonArray()
    if (let Some(found) <- candidate) {
        list.add(found)
    }
    jsonOf([("valid", JsonBool(true)), ("phone", JsonString(phone)), ("candidates", list),
        ("match", match (candidate) {
            case Some(found) where sameName(jsonText(found, "name"), name) => found
            case _ => JsonNull()
        })])
}

public func walkInOptions(db: Db): JsonObject {
    jsonOf([("boxNumbers", boxNumbersJson()), ("occupiedBoxes", occupiedBoxes(db)), ("workers", activeWorkerChoices(db))])
}

public func createDirectWalkIn(db: Db, form: WalkInForm, worker!: ?Int64 = None): JsonObject {
    db.query("select pg_advisory_xact_lock(hashtext($1))::text", ["crm-customer:${form.phone}"])
    let assigned = validWorker(db, worker ?? form.workerId)
    let candidate = walkInCandidate(db, form.phone)
    let existing = match (candidate) {
        case Some(found) =>
            let chosen = form.customerUserId == integer(found, "userId") || sameName(jsonText(found, "name"), form.name)
            if (!chosen && worker.isNone()) {
                let list = JsonArray()
                list.add(found)
                throw workspaceError(409, "customer_choice_required",
                    "С этим телефоном уже есть клиент с другим именем. Выберите его или исправьте телефон.",
                    details: jsonOf([("field", JsonString("phone")), ("candidates", list)]))
            }
            found
        case None =>
            if (let Some(id) <- form.customerUserId) {
                throw workspaceError(409, "customer_mismatch", "Выбранный клиент не относится к этому номеру телефона",
                    details: jsonOf([("field", JsonString("customerUserId")), ("customerUserId", JsonInt(id))]))
            }
            db.json("insert into users (phone, name, is_verified, chat_source, chat_external_id) values ($1, $2, false, 'manual', " +
                "'manual-' || gen_random_uuid()) returning jsonb_build_object('userId', id, 'name', name, 'phone', phone, " +
                "'vehicles', '[]'::jsonb, 'created', true)::text", [form.phone, form.name]).asObject()
    }
    let userId = integer(existing, "userId").getOrThrow()
    let car = jsonObjects(existing.get("vehicles")) |> filter { c: JsonObject =>
        normalizeLicencePlate(jsonText(c, "plate"))[0] == form.plate } |> first
    let carId = car.flatMap { c: JsonObject => integer(c, "id") }
    let open = db.json("select jsonb_build_object('id', s.id, 'worker', s.assigned_worker_id, 'plate', r.client_car_license_plate)::text " +
        "from live_sessions s left join reservations r on r.id = s.reservation_id where s.user_id = $1::int and s.status = 'active' " +
        "and s.car_id is not distinct from $2::int order by s.id desc limit 1", [userId.toString(), carId.map { id: Int64 => id.toString() }])
    if (let Some(session) <- (open as JsonObject)) {
        let sessionId = integer(session, "id").getOrThrow()
        if (carId.isNone() && normalizeLicencePlate(jsonText(session, "plate"))[0] != form.plate) {
            throw workspaceError(409, "client_session_conflict", if (worker.isSome()) {
                "У этого клиента уже открыт ремонт. Обратитесь к администратору."
            } else {
                "У этого клиента уже открыта сессия №${sessionId} на другой автомобиль без VIN. Завершите её или выберите автомобиль из карточки клиента."
            }, details: jsonOf([("sessionId", JsonInt(sessionId))]))
        }
        if (let Some(own) <- worker) {
            if (integer(session, "worker") != Some(own)) {
                throw workspaceError(409, "already_in_repair",
                    "Этот автомобиль уже в ремонте у другого мастера. Обратитесь к администратору.")
            }
        }
        return jsonOf([("sessionId", JsonInt(sessionId)), ("created", JsonBool(false)), ("alreadyActive", JsonBool(true))])
    }
    if (let Some(number) <- form.box) {
        if (!db.query("select id::text from live_sessions where status = 'active' and box_number = $1::int",
            [number.toString()]).isEmpty()) {
            throw workspaceError(409, "box_occupied", "Бокс ${number} уже занят. Выберите свободный бокс.",
                details: jsonOf([("field", JsonString("boxNumber")), ("occupiedBoxes", occupiedBoxes(db))]))
        }
    }
    let vehicle = car ?? jsonOf([("make", jsonOrNull(form.make)), ("model", jsonOrNull(form.model)), ("plate", JsonString(form.plate))])
    let sessionId = Int64.parse(db.query("insert into live_sessions (user_id, car_id, source, assigned_worker_id, box_number) " +
        "values ($1::int, $2::int, 'walk_in', $3::int, $4::int) returning id::text", [userId.toString(),
        carId.map { id: Int64 => id.toString() }, assigned.map { w: JsonObject => jsonScalar(w.get("id")) },
        form.box.map { b: Int64 => b.toString() }])[0].getOrThrow())
    let reservationId = Int64.parse(db.query("insert into reservations (reservation_id, date, start_time, client_id, client_phone, " +
        "client_name, client_email, client_car_vin, client_car_make, client_car_model, client_car_year, client_car_color, " +
        "client_car_license_plate, client_discount_percent, status) select 'walkin:' || $1, ${todayStartSql()}, " +
        "to_char(now() at time zone ${tzLiteral()}, 'HH24:MI'), u.id, coalesce(u.phone, ''), u.name, u.email, coalesce($3, ''), " +
        "$4, $5, $6::int, $7, $8, $9::numeric, 'in-progress' from users u where u.id = $2::int returning id::text",
        [sessionId.toString(), userId.toString(), jsonText(vehicle, "vin").emptyToNone(), jsonText(vehicle, "make").emptyToNone(),
            jsonText(vehicle, "model").emptyToNone(), integer(vehicle, "year").map { y: Int64 => y.toString() },
            jsonText(vehicle, "color").emptyToNone(), jsonText(vehicle, "plate").emptyToNone() ?? form.plate,
            loyaltyPercentOf(db, userId).toString()])[0].getOrThrow())
    db.query("update live_sessions set reservation_id = $2::int where id = $1::int", [sessionId.toString(), reservationId.toString()])
    appendSessionEvent(db, sessionId, "system", "session_started", jsonOf([("source", JsonString("walk_in")),
        ("reservationId", JsonInt(reservationId))]))
    if (let Some(chosen) <- assigned) {
        recordLead(db, sessionId, chosen, None)
        arrivalWorkerEffects(db, reservationId, assigned)
    }
    if (let Some(number) <- form.box) {
        appendSessionEvent(db, sessionId, "system", "box_assigned", jsonOf([("boxNumber", JsonInt(number))]))
    }
    carryPromisedShopParts(db, sessionId)
    jsonOf([("sessionId", JsonInt(sessionId)), ("created", JsonBool(true)), ("alreadyActive", JsonBool(false)),
        ("customer", jsonOf([("userId", JsonInt(userId)), ("name", existing.get("name") ?? JsonNull()),
            ("phone", existing.get("phone") ?? JsonNull()), ("created", JsonBool(jsonTruthy(existing.get("created"))))])),
        ("vehicle", jsonOf([("carId", jsonIdOrNull(carId)), ("make", vehicle.get("make") ?? JsonNull()),
            ("model", vehicle.get("model") ?? JsonNull()), ("plate", vehicle.get("plate") ?? JsonString(form.plate))])),
        ("boxNumber", jsonIdOrNull(form.box)), ("assignedWorkerId", jsonIdOrNull(assigned.flatMap { w: JsonObject => integer(w, "id") }))])
}

let SESSION_SUMMARY = "jsonb_build_object('id', s.id, 'userId', s.user_id, 'reservationId', s.reservation_id, 'status', s.status, " +
    "'source', s.source, 'boxNumber', s.box_number, 'createdAt', s.created_at, 'updatedAt', s.updated_at, 'endedAt', s.ended_at, " +
    "'unreadCount', (select count(*) from session_events e where e.session_id = s.id and e.direction = 'client' " +
    "and e.id > coalesce(s.last_admin_read_event_id, 0)), 'assignedWorker', case when w.id is not null then " +
    "jsonb_build_object('id', w.id, 'name', w.name) end, 'client', jsonb_build_object('name', coalesce(nullif(r.client_name, ''), " +
    "u.name), 'phone', coalesce(nullif(r.client_phone, ''), u.phone)), 'car', jsonb_build_object('vin', coalesce(nullif(r.client_car_vin, ''), " +
    "c.vin), 'make', coalesce(r.client_car_make, c.make), 'model', coalesce(r.client_car_model, c.model), 'year', " +
    "coalesce(r.client_car_year, c.year), 'color', coalesce(r.client_car_color, c.color), 'licensePlate', " +
    "coalesce(r.client_car_license_plate, c.license_plate)), 'booking', case when s.source = 'booking' and r.id is not null then " +
    "jsonb_build_object('id', r.id, 'appointmentAt', ${appointmentSql()}, 'status', r.status) end)"

let SESSION_FROM = "from live_sessions s left join reservations r on r.id = s.reservation_id left join cars c on c.id = s.car_id " +
    "left join users u on u.id = s.user_id left join workers w on w.id = s.assigned_worker_id"

public func listActiveSessions(db: Db, limit: Int64): JsonValue {
    db.json("select coalesce(jsonb_agg(x.json order by x.created_at, x.id), '[]')::text from (select ${SESSION_SUMMARY} as json, " +
        "s.created_at, s.id ${SESSION_FROM} where s.status = 'active' or (s.status = 'ended' and s.ended_at >= now() - interval " +
        "'${SESSION_GRACE_MINUTES} minutes' and exists (select 1 from session_events e where e.session_id = s.id and e.direction = " +
        "'client' and e.id > coalesce(s.last_admin_read_event_id, 0))) order by s.created_at, s.id limit $1::int) x",
        [min(max(limit, 1), MAX_SESSION_PAGE).toString()])
}

let VISIT_WORKS_DETAIL = "coalesce((select jsonb_agg(jsonb_build_object('id', wk.work_id, 'recordId', wk.id, 'name', wk.service_type, " +
    "'description', wk.description, 'status', wk.status, 'cost', wk.cost, 'costStatus', wk.cost_status, 'paymentMethod', " +
    "wk.payment_method, 'notificationStatus', wk.notification_status, 'assignedWorker', jsonb_build_object('id', aw.id, " +
    "'name', aw.name, 'phone', aw.phone), 'notes', wk.notes, 'parts', coalesce((select jsonb_agg(jsonb_build_object('id', " +
    "p.item_id, 'recordId', p.id, 'name', p.name, 'partNumber', p.part_number, 'quantity', p.quantity, 'unitPrice', p.unit_price, " +
    "'totalPrice', p.total_price, 'priceStatus', p.price_status, 'purchaseDate', p.purchase_date, 'arrivalDate', p.arrival_date, " +
    "'status', p.status, 'partOrderItemId', p.part_order_item_id) order by p.id) from reservation_repair_items p " +
    "where p.reservation_repair_work_id = wk.id), '[]')) order by wk.id) from reservation_repair_works wk left join workers aw " +
    "on aw.id = wk.assigned_worker_id where wk.reservation_id = r.id), '[]')"

let ORDER_FAMILY_JSON = "jsonb_build_object('id', 'part_order:' || o.id, 'recordId', o.id, 'reservationId', o.reservation_id, " +
    "'sourceId', o.order_id, 'sourceType', 'part_order', 'orderDate', o.purchase_date, 'status', case when bool_and(i.status = " +
    "'installed') then 'installed' else (array_agg(i.status order by i.id))[1] end, 'total', sum(i.price * i.quantity), " +
    "'items', jsonb_agg(jsonb_build_object('id', i.part_id, 'sourceItemId', i.id, 'name', i.name, 'brand', i.brand, 'article', " +
    "i.article, 'quantity', i.quantity, 'price', i.price, 'vendorPrice', i.vendor_price, 'source', i.source, 'deliveryLabel', " +
    "i.delivery_label, 'deliveryDate', i.delivery_date, 'status', i.status, 'arrivalDate', i.arrival_date, 'paid', i.paid, " +
    "'paymentMethod', i.payment_method) order by i.id))"

let VISIT_ORDERS_DETAIL = "coalesce((select jsonb_agg(g.json order by g.at desc nulls last, g.id desc) from (select o.id, " +
    "o.purchase_date as at, ${ORDER_FAMILY_JSON} as json from part_orders o join part_order_items i on i.part_order_id = " +
    "o.id where o.user_id = r.client_id and (o.reservation_id = r.id or i.status in ('ordered', 'shipped', 'received', " +
    "'installed')) group by o.id) g), '[]')"

let VISIT_PAST_REPAIRS = "coalesce((select jsonb_agg(jsonb_build_object('id', pw.work_id, 'name', pw.service_type, " +
    "'description', pw.description, 'cost', pw.cost, 'reservationId', pr.id, 'appointmentAt', pr.date) order by pr.date desc) " +
    "from reservation_repair_works pw join reservations pr on pr.id = pw.reservation_id where pr.client_id = r.client_id and " +
    "pr.id <> r.id and pw.status = 'completed'), '[]')"

let VISIT_ESTIMATE = "(select jsonb_build_object('knownParts', v.parts, 'knownRepair', v.labour, 'knownTotal', v.parts + v.labour, " +
    "'isPartial', v.pending_lines > 0, 'pendingCount', v.pending_lines, 'allFinal', v.pending_lines = 0) from visit_balances v " +
    "where v.id = r.id)"

let VISIT_PAYMENT = "(select jsonb_build_object('total', v.total, 'amountPaid', v.paid, 'outstanding', v.outstanding, " +
    "'paymentRequired', v.outstanding > 0, 'discount', case when v.discount_percent > 0 and v.labour > 0 then " +
    "jsonb_build_object('percent', v.discount_percent, 'saved', v.discount_saved) end, 'breakdown', jsonb_build_object(" +
    "'unspecified', v.unspecified_paid, 'marked', v.marked_paid)) from visit_balances v where v.id = r.id)"

let SESSION_DETAIL = "select (${SESSION_SUMMARY} || jsonb_build_object('assignedWorkers', coalesce((select jsonb_agg(" +
    "jsonb_build_object('id', cw.id, 'workerId', cw.worker_id, 'name', cw.name) order by cw.id) from workers cw where cw.id = " +
    "s.assigned_worker_id or cw.id in (select lsw.worker_id from live_session_workers lsw where lsw.session_id = s.id and " +
    "lsw.released_at is null) or cw.id in (select wk.assigned_worker_id from reservation_repair_works wk where wk.reservation_id = " +
    "r.id)), '[]'), 'schedule', case when r.id is not null then jsonb_build_object('date', r.date, 'startTime', r.start_time, " +
    "'endTime', r.end_time) end, 'currentWork', ${VISIT_WORKS_DETAIL}, 'pastRepairs', ${VISIT_PAST_REPAIRS}, " +
    "'purchasedParts', ${VISIT_ORDERS_DETAIL}, 'estimate', ${VISIT_ESTIMATE}, 'payment', ${VISIT_PAYMENT}, 'notes', " +
    "coalesce(to_jsonb(r.notes), '[]'::jsonb), 'pickup', jsonb_build_object('status', s.pickup_notification_status, " +
    "'notifiedAt', s.pickup_notified_at)))::text ${SESSION_FROM} where s.id = $1::int"

public func sessionDetail(db: Db, sessionId: Int64): ?JsonObject {
    match (db.json(SESSION_DETAIL, [sessionId.toString()])) {
        case found: JsonObject => found
        case _ => None
    }
}

public func sessionTimeline(db: Db, sessionId: Int64, after: Int64, limit: Int64): JsonObject {
    let page = db.json("select jsonb_build_object('events', coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'sessionId', " +
        "e.session_id, 'direction', e.direction, 'type', e.type, 'payload', e.payload, 'actorWorkerId', e.actor_worker_id, " +
        "'createdAt', e.created_at) order by e.id) from (select * from session_events where session_id = $1::int and id > $2::int " +
        "order by id limit $3::int) e), '[]'), 'more', (select count(*) > $3::int from session_events where session_id = $1::int " +
        "and id > $2::int), 'watermark', (select coalesce(last_admin_read_event_id, 0) from live_sessions where id = $1::int))::text",
        [sessionId.toString(), max(after, 0).toString(), min(max(limit, 1), MAX_TIMELINE_PAGE).toString()]).asObject()
    let events = jsonObjects(page.get("events"))
    let lastId = events |> fold(0) { top: Int64, e: JsonObject => max(top, integer(e, "id") ?? 0) }
    let clientTop = events |> filter { e: JsonObject => jsonText(e, "direction") == "client" } |>
        fold(0) { top: Int64, e: JsonObject => max(top, integer(e, "id") ?? 0) }
    jsonOf([("events", page.get("events").getOrThrow()),
        ("nextCursor", if (jsonTruthy(page.get("more"))) { JsonString(lastId.toString()) } else { JsonNull() }),
        ("resumeCursor", if (lastId > 0) { JsonString(lastId.toString()) } else { JsonNull() }),
        ("clientReadWatermark", JsonInt(max(clientTop, integer(page, "watermark") ?? 0)))])
}

public func acknowledgeSession(db: Db, sessionId: Int64, throughEventId: Int64): ?Int64 {
    let row = db.query("update live_sessions s set last_admin_read_event_id = greatest(coalesce(s.last_admin_read_event_id, 0), " +
        "$2::int), last_admin_read_at = now() from session_events e where s.id = $1::int and e.id = $2::int and e.session_id = s.id " +
        "and e.direction = 'client' returning s.last_admin_read_event_id::text", [sessionId.toString(), throughEventId.toString()])
    if (row.isEmpty()) { None } else { Int64.parse(row[0].getOrThrow()) }
}

public func addAdminNote(db: Db, sessionId: Int64, text: String): Int64 {
    let note = text.trimAscii()
    if (note == "" || note.toRuneArray().size > MAX_NOTE_TEXT) {
        throw workspaceError(400, "invalid_request", "Invalid request body")
    }
    db.transaction<Int64> {
        let session = lockSession(db, sessionId)
        if (jsonText(session, "status") != "active") {
            throw workspaceError(409, "not_active", "Session not found")
        }
        appendSessionEvent(db, sessionId, "admin", "admin_note", jsonOf([("text", JsonString(note))]))
    }
}

public func moveSessionBox(db: Db, sessionId: Int64, box: Int64): Bool {
    validBox(box)
    db.transaction<Bool> {
        let session = lockSession(db, sessionId)
        if (jsonText(session, "status") != "active") {
            throw workspaceError(409, "session_not_active", "Ремонт уже завершён")
        }
        boxIfChanged(db, session, box)
    }
}

public class LiveSessions {
    public LiveSessions(let db: Db, let auth: Auth, let events: Events) {}

    public func register(router: Router): Unit {
        router.get("/api/admin/sessions", list)
        router.post("/api/admin/sessions", action)
        router.get("/api/admin/sessions/:id", detail)
        router.post("/api/admin/sessions/:id/acknowledge", acknowledge)
    }

    func sessionId(request: Request): Int64 {
        positiveId(request.param("id")) ?? throw workspaceError(400, "invalid_request", "Invalid session id")
    }

    func changed(id: Int64): Unit {
        events.publish("session.updated", id)
    }

    func list(request: Request): Response {
        auth.requireAdmin(request)
        ok(jsonOf([("sessions", listActiveSessions(db, pageLimit(request, MAX_SESSION_PAGE))), ("nextCursor", JsonNull())]))
    }

    func detail(request: Request): Response {
        auth.requireAdmin(request)
        let id = sessionId(request)
        let session = sessionDetail(db, id) ?? throw workspaceError(404, "not_found", "Session not found")
        let timeline = sessionTimeline(db, id, Int64.tryParse(request.query("cursor") ?? "") ?? 0,
            pageLimit(request, MAX_TIMELINE_PAGE))
        let response = jsonOf([("session", session)])
        for ((key, value) in timeline.getFields()) {
            response.put(key, value)
        }
        for ((key, value) in sessionPartsState(db, id).getFields()) {
            response.put(key, value)
        }
        ok(response)
    }

    func acknowledge(request: Request): Response {
        auth.requireAdmin(request)
        let id = sessionId(request)
        let through = positiveId(jsonScalar(request.json().get("throughEventId"))) ??
            throw workspaceError(400, "invalid_request", "Invalid request")
        let watermark = acknowledgeSession(db, id, through) ?? throw workspaceError(404, "not_found", "Not found")
        changed(id)
        ok(jsonOf([("acknowledged", JsonBool(true)), ("watermark", JsonInt(watermark))]))
    }

    func started(start: SessionStart): Response {
        changed(start.sessionId)
        if (start.created) {
            notifySessionStatus(db, events, start.sessionId, "active")
        }
        ok(jsonOf([("outcome", JsonString("started")), ("sessionId", JsonInt(start.sessionId)),
            ("alreadyActive", JsonBool(!start.created))]))
    }

    func action(request: Request): Response {
        let session = auth.requireAdmin(request)
        let body = request.json()
        match (jsonText(body, "action")) {
            case "resolve_arrival" => resolveArrival(jsonText(body, "text"))
            case "prepare_arrival_confirm" =>
                let id = integer(body, "reservationId") ?? throw workspaceError(400, "invalid_request", "Invalid request body")
                let props = buildArrivalConfirmProps(db, id, jsonText(body, "text"), [], None) ??
                    throw workspaceError(404, "not_found", "Запись не найдена")
                props.put("outcome", JsonString("confirm_required"))
                ok(props)
            case "start_booking" =>
                let id = integer(body, "reservationId") ?? throw workspaceError(400, "invalid_request", "Invalid request body")
                started(startBookedSession(db, id, integer(body, "assignedWorkerId"), integer(body, "boxNumber"),
                    force: jsonTruthy(body.get("force"))))
            case "walk_in_options" =>
                let options = walkInOptions(db)
                options.put("outcome", JsonString("walk_in_options"))
                ok(options)
            case "lookup_walk_in_customer" =>
                let lookup = lookupWalkInCustomer(db, jsonText(body, "phone"), jsonText(body, "name"))
                lookup.put("outcome", JsonString("walk_in_customer_lookup"))
                ok(lookup)
            case "create_walk_in" =>
                let form = parseWalkInForm(body)
                let (duplicate, result) = runAudited(db, AuditedMutation(adminActor(session), "session.walk_in_create", "live_session",
                    jsonText(body, "submissionKey"), jsonOf([("name", JsonString(form.name)), ("phone", JsonString(form.phone)),
                    ("plate", JsonString(form.plate))]))) {
                    let created = createDirectWalkIn(db, form)
                    (jsonScalar(created.get("sessionId")), created)
                }
                let fields = objectAt(result)
                if (!duplicate && jsonTruthy(fields.get("created"))) {
                    let id = integer(fields, "sessionId").getOrThrow()
                    changed(id)
                    notifySessionStatus(db, events, id, "active")
                    events.publish("customer.updated", 0)
                }
                let response = jsonCopy(fields)
                response.put("outcome", JsonString("started"))
                response.put("duplicate", JsonBool(duplicate))
                ok(response)
            case "add_admin_note" =>
                let id = integer(body, "sessionId") ?? throw workspaceError(400, "invalid_request", "Invalid request body")
                addAdminNote(db, id, jsonText(body, "text"))
                changed(id)
                ok(jsonOf([("outcome", JsonString("note_added"))]))
            case "move_box" =>
                let id = integer(body, "sessionId") ?? throw workspaceError(400, "invalid_request", "Invalid request body")
                let box = integer(body, "boxNumber") ?? throw workspaceError(400, "invalid_box", "Бокс: от 1 до 4")
                moveSessionBox(db, id, box)
                changed(id)
                ok(jsonOf([("outcome", JsonString("box_moved"))]))
            case _ => throw workspaceError(400, "invalid_request", "Invalid request body")
        }
    }

    func resolveArrival(text: String): Response {
        if (text.trimAscii() == "" || text.toRuneArray().size > MAX_NOTE_TEXT) {
            throw workspaceError(400, "invalid_request", "Invalid request body")
        }
        ok(arrivalOutcome(db, text))
    }
}

public func arrivalOutcome(db: Db, text: String): JsonObject {
    let resolution = resolveArrivalCandidates(db, text)
    let mention = resolveWorkerMention(db, text)
    let workerId = if (jsonText(mention, "outcome") == "resolved") { integer(objectAt(mention.get("worker")), "id") } else {
        None<Int64> }
    let box = extractBoxNumber(text)
    if (let Some(exact) <- resolution.ranking.exactMatch) {
        if (resolution.autoStart) {
            let active = db.query("select id::text from live_sessions where reservation_id = $1::int and status = 'active'",
                [exact.reservationId.toString()])
            if (let Some(Some(sessionId)) <- active.get(0)) {
                return jsonOf([("outcome", JsonString("started")), ("sessionId", JsonInt(Int64.parse(sessionId))),
                    ("alreadyActive", JsonBool(true))])
            }
            let props = buildArrivalConfirmProps(db, exact.reservationId, text, resolution.candidateMakes,
                resolution.statedMake) ?? return jsonOf([("outcome", JsonString("stale")), ("reason", JsonString("not_found"))])
            props.put("outcome", JsonString("confirm_required"))
            if (let Some(number) <- box) {
                props.put("boxNumber", JsonInt(number))
            }
            props.put("assignedWorkerId", jsonIdOrNull(workerId))
            return props
        }
    }
    let candidates = JsonArray()
    let label = if (resolution.ranking.status == "exact_adjacent_day" || resolution.ranking.status == "collision") {
        resolution.ranking.status } else { "likely" }
    for (candidate in resolution.ranking.candidates) {
        let row = candidate.json()
        let display = objectAt(db.json("select jsonb_build_object('clientName', client_name, 'carLabel', nullif(concat_ws(' ', " +
            "client_car_make, client_car_model), ''))::text from reservations where id = $1::int",
            [candidate.reservationId.toString()]))
        row.put("clientName", display.get("clientName") ?? JsonNull())
        row.put("carLabel", display.get("carLabel") ?? JsonNull())
        row.put("label", JsonString(label))
        if (let Some(id) <- workerId) {
            row.put("assignedWorkerId", JsonInt(id))
        }
        candidates.add(row)
    }
    jsonOf([("outcome", JsonString("selection_required")), ("status", JsonString(resolution.ranking.status)),
        ("assignedWorkerId", jsonIdOrNull(workerId)), ("boxNumber", jsonIdOrNull(box)),
        ("walkIn", extractWalkInPrefill(text)), ("candidates", candidates)])
}

public func sessionPartsState(db: Db, sessionId: Int64): JsonObject {
    db.json("select jsonb_build_object('pendingDecisions', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, " +
        "'partName', p.part_name, 'status', p.status, 'pendingReason', p.pending_reason, 'since', p.decision_pending_at) " +
        "order by p.decision_pending_at, p.id) from session_part_proposals p where p.session_id = $1::int and " +
        "p.decision_pending_at is not null), '[]'), 'queuedMustBuyItems', coalesce((select jsonb_agg(jsonb_build_object('id', " +
        "p.id, 'partName', p.part_name, 'quantity', p.quantity) order by p.id) from session_part_proposals p where p.session_id = " +
        "$1::int and p.status = 'must_buy' and p.must_buy_batch_id is null), '[]'), 'pendingMustBuyBatch', (select " +
        "jsonb_build_object('id', b.id, 'createdAt', b.created_at) from session_part_must_buy_batches b where b.session_id = " +
        "$1::int and b.status = 'pending_confirmation'))::text", [sessionId.toString()]).asObject()
}
