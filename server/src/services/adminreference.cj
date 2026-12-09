package carmax_server.services

import std.collection.*
import std.convert.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

public const REFERENCE_PAGE_SIZE = 50
const MAX_REFERENCE_PAGE = 200
const MIN_IDENTIFIER = 5
const MAX_ARCHIVE_REASON = 300
const MIN_YEAR = 1900
const MAX_YEAR = 2100
let REFERENCE_STATUSES = ["active", "ok", "needs_review", "archived", "all"]
let REFERENCE_FIELDS: Array<(String, String, Int64)> = [("identifier", "identifier", 40), ("name", "name", 200),
    ("make", "make", 60), ("model", "model", 120), ("yearText", "year_text", 40), ("engine", "engine", 60),
    ("transmission", "transmission", 60), ("drive", "drive", 30), ("body", "body", 60), ("market", "market", 80),
    ("notes", "notes", 500)]
let IDENTIFIER_REASON_CODES = ["cyrillic", "invalid_letters", "check_digit", "unexpected_hyphen", "nonstandard"]
let VIN_TRANSLIT = HashMap<Rune, Int64>([(r'A', 1), (r'B', 2), (r'C', 3), (r'D', 4), (r'E', 5), (r'F', 6), (r'G', 7),
    (r'H', 8), (r'J', 1), (r'K', 2), (r'L', 3), (r'M', 4), (r'N', 5), (r'P', 7), (r'R', 9), (r'S', 2), (r'T', 3), (r'U', 4),
    (r'V', 5), (r'W', 6), (r'X', 7), (r'Y', 8), (r'Z', 9)])
let VIN_WEIGHTS: Array<Int64> = [8, 7, 6, 5, 4, 3, 2, 10, 0, 9, 8, 7, 6, 5, 4, 3, 2]

func isCyrillicUpper(c: Rune): Bool {
    (c >= r'А' && c <= r'Я') || c == r'Ё'
}

public func compactIdentifier(value: String): String {
    String(value.trimAscii().toUpper().toRuneArray() |> filter { c: Rune =>
        c.isAsciiNumber() || (c >= r'A' && c <= r'Z') || isCyrillicUpper(c) } |> collectArray)
}

public func expectedCheckDigit(vin: String): ?String {
    let runes = vin.toRuneArray()
    if (runes.size != 17) {
        return None
    }
    var sum = 0
    for (i in 0..17) {
        let c = runes[i]
        let value = if (c.isAsciiNumber()) { Int64(UInt32(c) - UInt32(r'0')) } else { VIN_TRANSLIT.get(c) ?? return None }
        sum += value * VIN_WEIGHTS[i]
    }
    let remainder = sum % 11
    if (remainder == 10) { "X" } else { remainder.toString() }
}

public struct IdentifierClass {
    public IdentifierClass(public let identifier: String, public let compact: String, public let kind: String,
        public let vinCheck: ?String, public let reasons: JsonArray) {}
}

func reasonOf(code: String, message: String): JsonObject {
    jsonOf([("code", JsonString(code)), ("message", JsonString(message))])
}

func isFrameNumber(identifier: String): Bool {
    let parts = identifier.split("-")
    if (parts.size != 2) {
        return false
    }
    let head = parts[0]
    let tail = parts[1].trimStart(" ")
    let headOk = head.size >= 2 && head.size <= 8 && (head.toRuneArray() |> all { c: Rune => c.isAsciiNumber() ||
        (c >= r'A' && c <= r'Z') })
    let tailOk = tail.size >= 4 && tail.size <= 8 && (tail.toRuneArray() |> all { c: Rune => c.isAsciiNumber() }) &&
        (parts[1].size - tail.size) <= 1
    headOk && tailOk
}

public func classifyIdentifier(raw: String): IdentifierClass {
    let identifier = raw.trimAscii().toUpper()
    let compact = compactIdentifier(identifier)
    let reasons = JsonArray()
    let cyrillic = identifier.toRuneArray() |> filter(isCyrillicUpper) |> collectArray
    let hyphen = identifier.contains("-")
    if (!cyrillic.isEmpty()) {
        let letters = HashSet<String>(cyrillic |> map { c: Rune => "«${c}»" } |> collectArray)
        let ordered = ArrayList<String>()
        for (c in cyrillic) {
            let label = "«${c}»"
            if (!ordered.contains(label) && letters.contains(label)) {
                ordered.add(label)
            }
        }
        reasons.add(reasonOf("cyrillic", "В номере есть кириллические буквы (${String.join(ordered.toArray(), delimiter: ", ")}) — " +
            "в VIN допустимы только латинские. Номер сохранён как записан; исправьте после проверки."))
    }
    let latinSeventeen = identifier.size == 17 && (identifier.toRuneArray() |> all { c: Rune => c.isAsciiNumber() ||
        (c >= r'A' && c <= r'Z') })
    if (cyrillic.isEmpty() && !hyphen && latinSeventeen) {
        var vinCheck: ?String = "not_applicable"
        if (identifier.contains("I") || identifier.contains("O") || identifier.contains("Q")) {
            reasons.add(reasonOf("invalid_letters", "В VIN есть буквы I, O или Q — в VIN их не бывает. Проверьте номер."))
            vinCheck = None
        } else if (["1", "2", "3", "4", "5"].contains(identifier[0..1])) {
            let valid = expectedCheckDigit(identifier) == Some(identifier[8..9])
            vinCheck = if (valid) { "valid" } else { "invalid" }
            if (!valid) {
                reasons.add(reasonOf("check_digit",
                    "Контрольный символ VIN (9-й знак, стандарт Северной Америки) не сходится — возможна опечатка."))
            }
        }
        return IdentifierClass(identifier, compact, "vin", vinCheck, reasons)
    }
    if (cyrillic.isEmpty() && isFrameNumber(identifier)) {
        return IdentifierClass(identifier, compact, "frame", None, reasons)
    }
    if (cyrillic.isEmpty() && hyphen && compact.size == 17) {
        reasons.add(reasonOf("unexpected_hyphen", "Внутри номера стоит дефис; без него это 17 знаков — возможно, VIN с опечаткой. " +
            "Номер сохранён как записан."))
    } else if (cyrillic.isEmpty()) {
        reasons.add(reasonOf("nonstandard", "Нестандартный номер (${compact.toRuneArray().size} знаков): это не VIN из 17 знаков и " +
            "не номер кузова вида «JZX90-6568454»."))
    }
    IdentifierClass(identifier, compact, "other", None, reasons)
}

func digitsAt(runes: Array<Rune>, start: Int64): Bool {
    start >= 0 && start + 4 <= runes.size && (0..4 |> all { k: Int64 => runes[start + k].isAsciiNumber() })
}

public func parseYearText(text: String): ?(Int64, ?Int64) {
    let runes = text.toRuneArray()
    var i = 0
    while (i + 4 <= runes.size) {
        let isYear = digitsAt(runes, i) &&
            (i == 0 || !runes[i - 1].isAsciiNumber()) && (i + 4 == runes.size || !runes[i + 4].isAsciiNumber())
        if (!isYear) {
            i += 1
            continue
        }
        let first = Int64.parse(String(runes[i..i + 4]))
        if (first < MIN_YEAR || first > MAX_YEAR) {
            i += 1
            continue
        }
        var j = i + 4
        while (j < runes.size && runes[j] == r' ') {
            j += 1
        }
        if (j < runes.size && (runes[j] == r'-' || runes[j] == r'–' || runes[j] == r'—')) {
            j += 1
            while (j < runes.size && runes[j] == r' ') {
                j += 1
            }
            if (digitsAt(runes, j)) {
                let second = Int64.parse(String(runes[j..j + 4]))
                return if (second < first) { (second, first) } else { (first, second) }
            }
            return (first, None)
        }
        return (first, first)
    }
    None
}

func referenceSearchText(row: JsonObject): String {
    let values = ["identifier", "identifier_compact", "name", "make", "model", "year_text", "year_from", "year_to", "engine",
        "transmission", "drive", "body", "market", "notes"] |> map { field: String => jsonScalar(row.get(field)) } |>
        filter { value: String => value != "" } |> collectArray
    normalizeName(String.join(values, delimiter: " ")).toLower().replace("ё", "е")
}

public func referenceColumns(input: JsonObject, partial!: Bool = false): JsonObject {
    let columns = JsonObject()
    for ((key, column, limit) in REFERENCE_FIELDS) {
        if (input.get(key).isNone()) {
            continue
        }
        let text = normalizeName(jsonScalar(input.get(key)))
        if (text.toRuneArray().size > limit) {
            throw workspaceError(400, "invalid_input", "Слишком длинное значение (до ${limit} символов).")
        }
        columns.put(column, if (text == "") { JsonNull() } else { JsonString(text) })
    }
    if (let Some(status) <- input.get("status")) {
        let value = jsonScalar(Some(status))
        if (value != "ok" && value != "needs_review") {
            throw workspaceError(400, "invalid_input", "Неизвестный статус.")
        }
        columns.put("status", JsonString(value))
    }
    if (input.get("identifier").isSome()) {
        let text = jsonText(columns, "identifier")
        if (text == "") {
            throw workspaceError(400, "invalid_input", "Укажите VIN или номер кузова.", details: jsonOf([("field", JsonString("identifier"))]))
        }
        let classified = classifyIdentifier(text)
        if (classified.compact.toRuneArray().size < MIN_IDENTIFIER) {
            throw workspaceError(400, "invalid_input", "Номер слишком короткий для VIN или номера кузова.",
                details: jsonOf([("field", JsonString("identifier"))]))
        }
        columns.put("identifier", JsonString(classified.identifier))
        columns.put("identifier_raw", JsonString(jsonScalar(input.get("identifier")).trimAscii()))
        columns.put("identifier_compact", JsonString(classified.compact))
        columns.put("identifier_type", JsonString(classified.kind))
        columns.put("vin_check", jsonOrNull(classified.vinCheck))
        columns.put("_identifierReasons", classified.reasons)
    }
    if (input.get("yearText").isSome()) {
        let text = jsonText(columns, "year_text")
        let parsed = parseYearText(text)
        if (text != "" && parsed.isNone()) {
            throw workspaceError(400, "invalid_input", "Год: укажите, например, «2012» или «2010-2015».",
                details: jsonOf([("field", JsonString("yearText"))]))
        }
        columns.put("year_from", match (parsed) {
            case Some((from, _)) => JsonInt(from)
            case None => JsonNull()
        })
        columns.put("year_to", match (parsed) {
            case Some((_, Some(to))) => JsonInt(to)
            case _ => JsonNull()
        })
    }
    if (input.get("make").isSome()) {
        columns.put("make_basis", if (jsonText(columns, "make") == "") { JsonNull() } else { JsonString("manual") })
    }
    if (!partial && jsonText(columns, "identifier") == "") {
        throw workspaceError(400, "invalid_input", "Укажите VIN или номер кузова.", details: jsonOf([("field", JsonString("identifier"))]))
    }
    columns
}

func flagReferenceConflicts(db: Db, compact: String, actor: String): Unit {
    let rows = jsonObjects(db.json("select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'reasons', review_reasons, " +
        "'manual', manual_fields, 'status', status) order by id), '[]')::text from reference_vehicles where identifier_compact = $1 " +
        "and archived_at is null", [compact]))
    if (rows.size < 2) {
        return
    }
    for (row in rows) {
        let reasons = jsonObjects(row.get("reasons"))
        if (reasons |> any { reason: JsonObject => jsonText(reason, "code") == "conflict" }) {
            continue
        }
        let id = integer(row, "id") ?? 0
        let others = rows |> filter { other: JsonObject => integer(other, "id") != Some(id) } |> map { other: JsonObject =>
            "«${jsonText(other, "name").emptyToNone() ?? "без описания"}» (запись №${jsonScalar(other.get("id"))})" } |> collectArray
        let manualStatus = jsonStrings(row.get("manual") ?? JsonArray()).contains("status")
        db.query("update reference_vehicles set review_reasons = review_reasons || $2::jsonb, status = case when $3::boolean " +
            "then status else 'needs_review' end, updated_by = $4, updated_at = now() where id = $1::int", [id.toString(),
            JsonArray([reasonOf("conflict", "Этот номер записан и с другим описанием: ${String.join(others, delimiter: "; ")}.")])
                .toString(), manualStatus.toString(), actor])
    }
}

let REFERENCE_JSON = "jsonb_build_object('id', v.id, 'identifier', v.identifier, 'identifierType', v.identifier_type, " +
    "'vinCheck', v.vin_check, 'name', v.name, 'sourceName', v.source_name, 'make', v.make, 'makeBasis', v.make_basis, " +
    "'model', v.model, 'yearText', v.year_text, 'yearFrom', v.year_from, 'yearTo', v.year_to, 'engine', v.engine, " +
    "'transmission', v.transmission, 'drive', v.drive, 'body', v.body, 'market', v.market, 'notes', v.notes, " +
    "'status', v.status, 'reviewReasons', v.review_reasons, 'manualFields', v.manual_fields, 'origin', v.origin, " +
    "'archivedAt', v.archived_at, 'archiveReason', v.archive_reason, 'updatedAt', v.updated_at, 'source', (select " +
    "jsonb_build_object('sheetName', s.sheet_name, 'row', s.row_number, 'file', s.source_file, 'count', (select count(*) " +
    "from reference_vehicle_sources c where c.vehicle_id = v.id)) from reference_vehicle_sources s where s.vehicle_id = v.id " +
    "order by s.sheet_index, s.row_number limit 1))"

public func listReferenceVehicles(db: Db, request: Request, offset: Int64, limit: Int64): JsonObject {
    let params = SqlParams([])
    let clauses = ArrayList<String>()
    let status = choice(request.query("status"), REFERENCE_STATUSES)
    let q = clippedQuery(request, "q", MAX_STOCK_QUERY)
    let make = clippedQuery(request, "make", 60)
    let model = clippedQuery(request, "model", 120)
    let yearText = clippedQuery(request, "year", 20)
    if (status == "archived") {
        clauses.add("v.archived_at is not null")
    } else if (status != "all") {
        clauses.add("v.archived_at is null")
    }
    if (status == "ok" || status == "needs_review") {
        clauses.add("v.status = ${params.bind(status)}")
    }
    if (make != "") {
        clauses.add("lower(v.make) = lower(${params.bind(make)})")
    }
    if (model != "") {
        clauses.add("lower(v.model) = lower(${params.bind(model)})")
    }
    let year = if (yearText == "") { None<(Int64, ?Int64)> } else { parseYearText(yearText) }
    if (let Some((from, to)) <- year) {
        clauses.add("v.year_from is not null and v.year_from <= ${params.bind((to ?? MAX_YEAR).toString())}::int and " +
            "coalesce(v.year_to, ${MAX_YEAR}) >= ${params.bind(from.toString())}::int")
    }
    let tokens = q.toLower().replace("ё", "е").split(" ", removeEmpty: true)
    for (token in tokens[0..min(tokens.size, 8)]) {
        let like = params.bind("%${escapeLike(token)}%")
        let compact = compactIdentifier(token)
        clauses.add(if (compact.size >= 3) {
            "(v.search_text like ${like} or v.identifier_compact like ${params.bind("%${escapeLike(compact)}%")})"
        } else {
            "v.search_text like ${like}"
        })
    }
    let condition = whereOf(clauses)
    let order = "lower(coalesce(v.make, 'яяя')), lower(coalesce(v.model, v.name, '')), v.year_from nulls last, v.id"
    let makeParam = params.bind(make)
    let limitParam = params.bind(limit.toString())
    let offsetParam = params.bind(offset.toString())
    let page = db.json("select jsonb_build_object('records', (select coalesce(jsonb_agg(p.json order by p.n), '[]') from (" +
        "select ${REFERENCE_JSON} as json, row_number() over (order by ${order}) as n from reference_vehicles v ${condition} " +
        "order by ${order} limit ${limitParam}::int offset ${offsetParam}::int) p), 'total', (select count(*) from " +
        "reference_vehicles v ${condition}), 'summary', (select jsonb_build_object('total', count(*) filter (where archived_at " +
        "is null), 'makes', count(distinct lower(make)) filter (where archived_at is null and make is not null), " +
        "'needsReview', count(*) filter (where archived_at is null and status = 'needs_review'), 'archived', count(*) filter " +
        "(where archived_at is not null)) from reference_vehicles), 'facets', jsonb_build_object('makes', coalesce((select " +
        "jsonb_agg(jsonb_build_object('value', f.make, 'count', f.n) order by lower(f.make)) from (select min(make) as make, " +
        "count(*) as n from reference_vehicles where archived_at is null and make is not null group by lower(make)) f), '[]'), " +
        "'models', coalesce((select jsonb_agg(jsonb_build_object('value', f.model, 'count', f.n) order by lower(f.model)) " +
        "from (select min(model) as model, count(*) as n from reference_vehicles where archived_at is null and model is not null " +
        "and ${makeParam} <> '' and lower(make) = lower(${makeParam}) group by lower(model)) f), '[]')))::text",
        params.array()).asObject()
    page.put("offset", JsonInt(offset))
    page.put("limit", JsonInt(limit))
    page.put("filters", jsonOf([("q", JsonString(q)), ("make", JsonString(make)), ("model", JsonString(model)),
        ("year", JsonString(yearText)), ("status", JsonString(status))]))
    page.put("yearFilterInvalid", JsonBool(yearText != "" && year.isNone()))
    page
}

public func referenceVehicle(db: Db, id: Int64): ?JsonObject {
    match (db.json("select (${REFERENCE_JSON} || jsonb_build_object('identifierRaw', v.identifier_raw, " +
        "'identifierCompact', v.identifier_compact, 'createdAt', v.created_at, 'createdBy', v.created_by, 'updatedBy', " +
        "v.updated_by, 'archivedBy', v.archived_by, 'sources', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, " +
        "'file', s.source_file, 'sheetIndex', s.sheet_index, 'sheetName', s.sheet_name, 'row', s.row_number, 'cell', s.cell_ref, " +
        "'heading', s.heading, 'nameCell', s.name_cell, 'identifierCell', s.identifier_cell, 'extraCells', s.extra_cells, " +
        "'batchId', s.batch_id) order by s.sheet_index, s.row_number) from reference_vehicle_sources s where s.vehicle_id = v.id), " +
        "'[]'), 'sameIdentifier', coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'name', o.name, 'yearText', " +
        "o.year_text, 'archived', o.archived_at is not null) order by o.id) from (select * from reference_vehicles o " +
        "where o.identifier_compact = v.identifier_compact and o.id <> v.id order by o.id limit 20) o), '[]'), " +
        "'history', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'action', a.action, 'actorPhone', a.actor_phone, " +
        "'at', a.created_at, 'changes', a.result->'changes', 'reason', a.request->'reason') order by a.created_at desc, a.id desc) " +
        "from (select * from admin_audit_log a where a.entity_type = 'reference_vehicle' and a.entity_id = v.id::text " +
        "order by a.created_at desc, a.id desc limit 30) a), '[]')))::text from reference_vehicles v where v.id = $1::int",
        [id.toString()])) {
        case found: JsonObject => found
        case _ => None
    }
}

let REFERENCE_COLUMN_NAMES = ["identifier_raw", "identifier", "identifier_compact", "identifier_type", "vin_check", "name", "make",
    "make_basis", "model", "year_text", "year_from", "year_to", "engine", "transmission", "drive", "body", "market", "notes",
    "status"]

public func createReferenceVehicle(db: Db, input: JsonObject, actor: String): JsonObject {
    let columns = referenceColumns(input)
    let reasons = columns.get("_identifierReasons") ?? JsonArray()
    let fields = REFERENCE_COLUMN_NAMES |> filter { column: String => columns.get(column).isSome() } |> collectArray
    let compact = jsonText(columns, "identifier_compact")
    let same = db.query("select id::text from reference_vehicles where identifier_compact = $1 and upper(coalesce(name, '')) = " +
        "upper(coalesce($2, '')) and archived_at is null limit 1", [compact, jsonText(columns, "name").emptyToNone()])
    if (!same.isEmpty()) {
        throw workspaceError(409, "duplicate", "Такая запись уже есть в базе.",
            details: jsonOf([("existingId", JsonInt(Int64.parse(same[0].getOrThrow())))]))
    }
    if (columns.get("status").isNone()) {
        columns.put("status", JsonString(if (reasons.asArray().size() > 0) { "needs_review" } else { "ok" }))
    }
    let row = without(columns, ["_identifierReasons"])
    row.put("search_text", JsonString(referenceSearchText(row)))
    let manual = stringArray(fields)
    let id = db.query("insert into reference_vehicles (identifier_raw, identifier, identifier_compact, identifier_type, vin_check, " +
        "name, make, make_basis, model, year_text, year_from, year_to, engine, transmission, drive, body, market, notes, status, " +
        "review_reasons, manual_fields, origin, search_text, created_by, updated_by) select r.identifier_raw, r.identifier, " +
        "r.identifier_compact, r.identifier_type, r.vin_check, r.name, r.make, r.make_basis, r.model, r.year_text, r.year_from, " +
        "r.year_to, r.engine, r.transmission, r.drive, r.body, r.market, r.notes, r.status, $2::jsonb, $3::jsonb, 'manual', " +
        "r.search_text, $4, $4 from jsonb_populate_record(null::reference_vehicles, $1::jsonb) r returning id::text",
        [row.toString(), reasons.toString(), manual.toString(), actor])[0].getOrThrow()
    flagReferenceConflicts(db, compact, actor)
    jsonOf([("id", JsonInt(Int64.parse(id))), ("changes", row)])
}

public func updateReferenceVehicle(db: Db, id: Int64, input: JsonObject, actor: String): JsonObject {
    let row = match (db.json("select to_jsonb(v)::text from reference_vehicles v where id = $1::int for update", [id.toString()])) {
        case found: JsonObject => found
        case _ => throw workspaceError(404, "not_found", "Запись не найдена.")
    }
    if (!(row.get("archived_at").getOrThrow() is JsonNull)) {
        throw workspaceError(409, "archived", "Запись в архиве. Верните её из архива, чтобы исправить.")
    }
    let columns = referenceColumns(input, partial: true)
    let changes = JsonObject()
    for (column in REFERENCE_COLUMN_NAMES) {
        if (let Some(value) <- columns.get(column)) {
            let old = row.get(column) ?? JsonNull()
            if (old.toString() != value.toString()) {
                changes.put(column, jsonOf([("from", old), ("to", value)]))
            }
        }
    }
    if (changes.size() == 0) {
        return jsonOf([("id", JsonInt(id)), ("changes", changes)])
    }
    let manual = ArrayList<String>(jsonStrings(row.get("manual_fields") ?? JsonArray()))
    for ((column, _) in changes.getFields()) {
        if (!manual.contains(column)) {
            manual.add(column)
        }
    }
    var reasons = jsonObjects(row.get("review_reasons"))
    if (let Some(identifierReasons) <- columns.get("_identifierReasons")) {
        reasons = reasons |> filter { reason: JsonObject => !IDENTIFIER_REASON_CODES.contains(jsonText(reason, "code")) } |>
            collectArrayList
        reasons.add(all: jsonObjects(identifierReasons))
    }
    let merged = jsonCopy(row)
    for ((column, value) in without(columns, ["_identifierReasons"]).getFields()) {
        merged.put(column, value)
    }
    let reasonArray = JsonArray()
    for (reason in reasons) {
        reasonArray.add(reason)
    }
    db.query("update reference_vehicles v set identifier_raw = r.identifier_raw, identifier = r.identifier, " +
        "identifier_compact = r.identifier_compact, identifier_type = r.identifier_type, vin_check = r.vin_check, name = r.name, " +
        "make = r.make, make_basis = r.make_basis, model = r.model, year_text = r.year_text, year_from = r.year_from, " +
        "year_to = r.year_to, engine = r.engine, transmission = r.transmission, drive = r.drive, body = r.body, market = r.market, " +
        "notes = r.notes, status = r.status, review_reasons = $3::jsonb, manual_fields = $4::jsonb, search_text = $5, " +
        "updated_by = $6, updated_at = now() from jsonb_populate_record(null::reference_vehicles, $2::jsonb) r where v.id = $1::int",
        [id.toString(), merged.toString(), reasonArray.toString(), stringArray(manual.toArray()).toString(),
            referenceSearchText(merged), actor])
    if (columns.get("identifier_compact").isSome()) {
        flagReferenceConflicts(db, jsonText(columns, "identifier_compact"), actor)
    }
    jsonOf([("id", JsonInt(id)), ("changes", changes)])
}

public func setReferenceArchived(db: Db, id: Int64, archived: Bool, reason: ?String, actor: String): JsonObject {
    let row = match (db.json("select jsonb_build_object('archivedAt', archived_at)::text from reference_vehicles where id = $1::int " +
        "for update", [id.toString()])) {
        case found: JsonObject => found
        case _ => throw workspaceError(404, "not_found", "Запись не найдена.")
    }
    let note = reason.flatMap { text: String =>
        let clean = normalizeName(text)
        if (clean == "") { None<String> } else if (clean.toRuneArray().size > MAX_ARCHIVE_REASON) {
            throw workspaceError(400, "invalid_input", "Слишком длинное значение (до ${MAX_ARCHIVE_REASON} символов).")
        } else { Some(clean) }
    }
    let after = db.json("update reference_vehicles set archived_at = case when $2::boolean then coalesce(archived_at, now()) end, " +
        "archived_by = case when $2::boolean then $4 end, archive_reason = case when $2::boolean then $3 end, updated_by = $4, " +
        "updated_at = now() where id = $1::int returning to_jsonb(archived_at)::text", [id.toString(), archived.toString(), note,
        actor])
    jsonOf([("id", JsonInt(id)), ("changes", jsonOf([("archived_at", jsonOf([("from", row.get("archivedAt").getOrThrow()),
        ("to", after)]))]))])
}

public class AdminReference {
    public AdminReference(let db: Db, let auth: Auth) {}

    public func register(router: Router): Unit {
        router.get("/api/admin/workspace/reference-vehicles", list)
        router.post("/api/admin/workspace/reference-vehicles", create)
        router.get("/api/admin/workspace/reference-vehicles/:id", item)
        router.patch("/api/admin/workspace/reference-vehicles/:id", update)
        router.post("/api/admin/workspace/reference-vehicles/:id", archive)
    }

    func recordId(request: Request): Int64 {
        positiveId(request.param("id")) ?? throw workspaceError(404, "not_found", "Запись не найдена")
    }

    func list(request: Request): Response {
        auth.requireAdmin(request)
        let limit = match (Int64.tryParse(request.query("limit") ?? "")) {
            case Some(value) where value > 0 => min(value, MAX_REFERENCE_PAGE)
            case _ => REFERENCE_PAGE_SIZE
        }
        ok(listReferenceVehicles(db, request, pageOffset(request), limit))
    }

    func item(request: Request): Response {
        auth.requireAdmin(request)
        ok(jsonOf([("record", referenceVehicle(db, recordId(request)) ?? throw workspaceError(404, "not_found", "Запись не найдена"))]))
    }

    func create(request: Request): Response {
        let session = auth.requireAdmin(request)
        let body = request.json()
        let input = objectAt(body.get("input"))
        let (duplicate, result) = runAudited(db, AuditedMutation(adminActor(session), "reference_vehicle.create",
            "reference_vehicle", jsonText(body, "submissionKey"), jsonOf([("input", input)]))) {
            let created = createReferenceVehicle(db, input, adminActor(session))
            (jsonScalar(created.get("id")), created)
        }
        ok(jsonOf([("duplicate", JsonBool(duplicate)), ("id", objectAt(result).get("id") ?? JsonNull())]),
            status: if (duplicate) { 200 } else { 201 })
    }

    func update(request: Request): Response {
        let session = auth.requireAdmin(request)
        let id = recordId(request)
        let body = request.json()
        let input = objectAt(body.get("input"))
        let (duplicate, result) = runAudited(db, AuditedMutation(adminActor(session), "reference_vehicle.update",
            "reference_vehicle", jsonText(body, "submissionKey"), jsonOf([("id", JsonInt(id)), ("input", input)]))) {
            (id.toString(), updateReferenceVehicle(db, id, input, adminActor(session)))
        }
        ok(jsonOf([("duplicate", JsonBool(duplicate)), ("id", JsonInt(id)), ("changes", objectAt(result).get("changes") ??
            JsonObject()), ("record", referenceVehicle(db, id) ?? JsonObject())]))
    }

    func archive(request: Request): Response {
        let session = auth.requireAdmin(request)
        let id = recordId(request)
        let body = request.json()
        let action = jsonText(body, "action")
        if (action != "archive" && action != "restore") {
            throw workspaceError(400, "invalid_action", "Неизвестное действие")
        }
        let reason = jsonText(body, "reason").emptyToNone()
        runAudited(db, AuditedMutation(adminActor(session), "reference_vehicle.${action}", "reference_vehicle",
            jsonText(body, "submissionKey"), jsonOf([("id", JsonInt(id)), ("reason", jsonOrNull(reason))]))) {
            (id.toString(), setReferenceArchived(db, id, action == "archive", reason, adminActor(session)))
        }
        ok(jsonOf([("record", referenceVehicle(db, id) ?? JsonObject())]))
    }
}
