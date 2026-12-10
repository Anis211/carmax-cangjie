package carmax_server.services

import std.collection.*
import std.convert.*
import std.env.*
import std.sync.*
import std.time.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.http.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

const MAX_REQUEST_ARTICLE = 64
const MAX_LINE_NAME = 200
const MAX_LINE_PLACEMENT = 80
const MAX_LINE_NOTES = 300
const MAX_BASKET_NOTE = 200
const MAX_REQUEST_LIST = 100
const MAX_SEARCH_CANDIDATES = 20
const MAX_ARTICLE_ENTRIES = 50
const MAX_RESOLVED_PRODUCTS = 20
const MAX_SEARCH_ERROR = 300
const SEARCH_LEASE_MINUTES = 5
const MAX_SEARCH_CONCURRENCY = 3
let SEARCH_POLL = Duration.second
let ACTIVE_JOBS = "('queued', 'running')"
let OPEN_REQUEST_STATUSES = "('submitted', 'in_progress')"
let BASKET_OPS = ["add", "remove", "clear", "add_unresolved", "note"]
let SETTABLE_REQUEST_STATUSES = ["in_progress", "resolved", "cancelled"]
let CANDIDATE_VERDICTS = ["original", "verified", "unverified", "rejected"]
let SEARCH_INTERRUPTED = "Поиск прерван (перезапуск сервера). Повторите."
let SEARCH_FAILED = "Не удалось выполнить поиск. Повторите."

let REQUEST_JSON = "jsonb_build_object('id', q.id, 'sessionId', q.session_id, 'draftId', q.draft_id, 'draftVersion', " +
    "q.draft_version, 'kind', case when q.part_order_id is not null then 'order' else 'repair' end, 'orderId', q.part_order_id, " +
    "'reservationId', q.reservation_id, 'customer', jsonb_build_object('userId', q.customer_user_id, 'name', q.customer_name, " +
    "'phone', q.customer_phone), 'vehicle', jsonb_build_object('carId', q.car_id, 'vin', q.vin, 'plate', q.license_plate, " +
    "'label', q.vehicle_label, 'vinKind', q.vin_kind, 'referenceId', q.reference_vehicle_id), 'worker', jsonb_build_object('id', " +
    "q.worker_id, 'name', q.worker_name), 'status', q.status, 'revision', q.revision, 'publishedAt', q.published_at, " +
    "'publishedBy', q.published_by, 'resolvedAt', q.resolved_at, 'updatedAt', q.updated_at)"

let JOB_JSON = "jsonb_build_object('id', j.id, 'batchId', j.batch_id, 'lineId', j.line_id, 'requestRevision', j.request_revision, " +
    "'lineRevision', j.line_revision, 'vin', j.vin, 'query', j.query, 'clarification', j.clarification, 'status', j.status, " +
    "'attempts', j.attempts, 'error', j.error, 'stale', j.stale, 'staleReason', j.stale_reason, 'meta', j.result_meta, " +
    "'startedAt', j.started_at, 'finishedAt', j.finished_at, 'createdAt', j.created_at)"

let JOB_STALENESS = "case when j.stale then coalesce(j.stale_reason, 'flagged') when l.removed_at is not null then 'line_removed' " +
    "when j.line_revision <> l.line_revision then 'line_changed' when j.vin is distinct from q.vin then 'vehicle_changed' end"

let REQUEST_LINE_JSON = "jsonb_build_object('id', l.id, 'localId', l.draft_local_id, 'sortOrder', l.sort_order, 'name', l.name, " +
    "'quantity', l.quantity, 'placement', l.placement, 'notes', l.notes, 'lineRevision', l.line_revision, 'removed', " +
    "l.removed_at is not null, 'article', l.article, 'articleSource', l.article_source, 'articleBrand', l.article_brand, " +
    "'articleName', l.article_name, 'articleProductGuid', l.article_product_guid, 'articleCandidateId', l.article_candidate_id, " +
    "'articleVerdict', l.article_verdict, 'articleResolution', l.article_resolution, 'articleUpdatedAt', l.article_updated_at, " +
    "'inBasket', l.in_basket, 'basketNote', l.basket_note, 'orderItemId', l.order_item_id, 'job', (select ${JOB_JSON} from " +
    "parts_search_jobs j where j.line_id = l.id order by j.id desc limit 1), 'activeJob', (select ${JOB_JSON} from " +
    "parts_search_jobs j where j.line_id = l.id and j.status in ${ACTIVE_JOBS} order by j.id desc limit 1), 'result', (select " +
    "jsonb_build_object('job', ${JOB_JSON}, 'stale', (${JOB_STALENESS}) is not null, 'staleReason', ${JOB_STALENESS}, " +
    "'candidates', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'jobId', c.job_id, 'lineId', c.line_id, 'rank', " +
    "c.rank, 'brand', c.brand, 'article', c.article, 'name', c.name, 'source', c.source, 'verdict', c.verdict, 'evidence', " +
    "c.evidence, 'pictures', c.pictures, 'vendorPrice', c.vendor_price, 'availability', c.availability, 'deliveryStart', " +
    "c.delivery_start) order by c.rank) from parts_search_candidates c where c.job_id = j.id), '[]')) from parts_search_jobs j " +
    "where j.line_id = l.id and j.status = 'found' order by j.id desc limit 1), 'searchCount', (select count(*) from " +
    "parts_search_jobs j where j.line_id = l.id))"

public struct LineFields {
    public LineFields(public let name: String, public let quantity: ?Int64, public let placement: ?String,
        public let notes: ?String) {}
}

func requestError(status: UInt16, code: String, message: String, details!: ?JsonValue = None): ApiError {
    workspaceError(status, code, message, details: details)
}

func boundedLine(value: String, maxLength: Int64): ?String {
    let text = normalizeName(value)
    if (text == "") {
        return None
    }
    let runes = text.toRuneArray()
    if (runes.size > maxLength) { String(runes[..maxLength]) } else { text }
}

func isArticleRune(c: Rune, first: Bool): Bool {
    c.isLetter() || c.isNumber() || (!first && (c == r' ' || c == r'.' || c == r'-' || c == r'/'))
}

public func requestArticle(value: String): ?String {
    let text = normalizeName(value)
    if (text == "") {
        return None
    }
    let runes = text.toRuneArray()
    var valid = runes.size <= MAX_REQUEST_ARTICLE
    for (i in 0..runes.size where valid) {
        valid = isArticleRune(runes[i], i == 0)
    }
    if (!valid) {
        throw requestError(400, "invalid_article",
            "Артикул может содержать только буквы, цифры, пробел, точку, дефис и косую черту (до 64 символов)")
    }
    text.toUpper()
}

public func lineFieldsOf(item: JsonObject): LineFields {
    LineFields(boundedLine(jsonText(item, "name"), MAX_LINE_NAME) ?? "Деталь",
        if (jsonTruthy(item.get("quantityUnspecified"))) { None } else { integer(item, "quantity") },
        boundedLine(jsonText(item, "position"), MAX_LINE_PLACEMENT), boundedLine(jsonText(item, "notes"), MAX_LINE_NOTES))
}

public func searchQueryFor(name: String, placement: ?String, clarification: ?String): String {
    let words = [name, placement ?? "", clarification ?? ""] |> filter { part: String => part != "" } |> collectArray
    boundedLine(String.join(words, delimiter: " "), MAX_LINE_NAME) ?? name
}

func requestIdentity(db: Db, sessionId: Int64): JsonObject {
    objectAt(db.json("select jsonb_build_object('reservationId', s.reservation_id, 'customerUserId', u.id, 'customerName', " +
        "left(coalesce(u.name, r.client_name), 160), 'customerPhone', left(coalesce(u.phone, r.client_phone), 32), 'carId', " +
        "coalesce(s.car_id, (select c2.id from cars c2 where c2.user_id = u.id and upper(c2.vin) = upper(r.client_car_vin) " +
        "limit 1)), 'vin', left(upper(nullif(coalesce(c.vin, r.client_car_vin), '')), 32), 'licensePlate', " +
        "left(nullif(coalesce(c.license_plate, r.client_car_license_plate), ''), 32), 'vehicleLabel', left(nullif(concat_ws(' ', " +
        "coalesce(c.make, r.client_car_make), coalesce(c.model, r.client_car_model), coalesce(c.year, r.client_car_year)), ''), " +
        "160), 'workerId', w.id, 'workerName', left(w.name, 160))::text from live_sessions s left join users u on u.id = " +
        "s.user_id left join reservations r on r.id = s.reservation_id left join cars c on c.id = s.car_id left join workers w " +
        "on w.id = s.assigned_worker_id where s.id = $1::int", [sessionId.toString()]))
}

let IDENTITY_COLUMNS: Array<(String, String, String)> = [("reservation_id", "reservationId", "int"),
    ("customer_user_id", "customerUserId", "int"), ("customer_name", "customerName", "text"),
    ("customer_phone", "customerPhone", "text"), ("car_id", "carId", "int"), ("vin", "vin", "text"),
    ("license_plate", "licensePlate", "text"), ("vehicle_label", "vehicleLabel", "text"), ("worker_id", "workerId", "int"),
    ("worker_name", "workerName", "text")]

func identityValues(identity: JsonObject): Array<?String> {
    IDENTITY_COLUMNS |> map { column: (String, String, String) =>
        let value = jsonScalar(identity.get(column[1]))
        if (value == "") { None<String> } else { value }
    } |> collectArray
}

func identityAssignments(offset: Int64): String {
    var index = offset
    let parts = ArrayList<String>()
    for ((column, _, kind) in IDENTITY_COLUMNS) {
        parts.add("${column} = $${index}::${kind}")
        index++
    }
    String.join(parts.toArray(), delimiter: ", ")
}

func sameLine(line: JsonObject, fields: LineFields): Bool {
    jsonText(line, "name") == fields.name && integer(line, "quantity") == fields.quantity &&
        jsonText(line, "placement").emptyToNone() == fields.placement && jsonText(line, "notes").emptyToNone() == fields.notes
}

func withParams(head: Array<String>, tail: Array<?String>): Array<?String> {
    (head |> map { value: String => Some(value) } |> collectArray).concat(tail)
}

func lineParams(fields: LineFields): Array<?String> {
    [fields.name, fields.quantity.map { q: Int64 => q.toString() }, fields.placement, fields.notes]
}

public func publishPartsRequest(db: Db, sessionId: Int64, draftId: Int64, expectedVersion: Int64, actor: String): JsonObject {
    if (db.query("select id::text from live_sessions where id = $1::int and status = 'active' for update",
        [sessionId.toString()]).isEmpty()) {
        throw requestError(409, "session_not_active", "Визит уже завершён")
    }
    let draft = objectAt(db.json("select jsonb_build_object('version', version, 'items', items)::text from session_part_drafts " +
        "where id = $1::int and session_id = $2::int for update", [draftId.toString(), sessionId.toString()]))
    let version = integer(draft, "version") ?? throw requestError(404, "not_found", "Список запчастей не найден")
    if (version != expectedVersion) {
        throw requestError(409, "stale_draft", "Список изменился, пока вы его проверяли. Проверьте его ещё раз и отправьте.",
            details: jsonOf([("version", JsonInt(version))]))
    }
    let items = jsonObjects(draft.get("items")) |> filter { item: JsonObject => !jsonTruthy(item.get("excluded")) } |>
        collectArray
    if (items.isEmpty()) {
        throw requestError(400, "empty_request", "Список запчастей пуст")
    }
    let identity = requestIdentity(db, sessionId)
    let existing = objectAt(db.json("select to_jsonb(q)::text from parts_requests q where q.draft_id = $1::int for update",
        [draftId.toString()]))
    let values = identityValues(identity)
    match (integer(existing, "id")) {
        case None =>
            let requestId = Int64.parse(db.query("insert into parts_requests (session_id, draft_id, draft_version, published_by) " +
                "values ($1::int, $2::int, $3::int, $4) returning id::text", [sessionId.toString(), draftId.toString(),
                version.toString(), actor])[0].getOrThrow())
            db.query("update parts_requests set ${identityAssignments(2)} where id = $1::int",
                withParams([requestId.toString()], values))
            for (i in 0..items.size) {
                db.query("insert into parts_request_lines (request_id, draft_local_id, sort_order, name, quantity, placement, notes) " +
                    "values ($1::int, $2, $3::int, $4, $5::int, $6, $7)", withParams([requestId.toString(), jsonText(items[i], "localId"),
                    i.toString()], lineParams(lineFieldsOf(items[i]))))
            }
            jsonOf([("outcome", JsonString("created")), ("requestId", JsonInt(requestId)), ("revision", JsonInt(1))])
        case Some(requestId) => republish(db, existing, requestId, items, version, identity, values, actor)
    }
}

func republish(db: Db, existing: JsonObject, requestId: Int64, items: Array<JsonObject>, version: Int64, identity: JsonObject,
    values: Array<?String>, actor: String): JsonObject {
    let lines = jsonObjects(db.json("select coalesce(jsonb_agg(to_jsonb(l)), '[]')::text from parts_request_lines l " +
        "where l.request_id = $1::int", [requestId.toString()]))
    let byLocal = HashMap<String, JsonObject>()
    for (line in lines) {
        byLocal[jsonText(line, "draft_local_id")] = line
    }
    let seen = HashSet<String>()
    var changed = false
    for (i in 0..items.size) {
        let localId = jsonText(items[i], "localId")
        let fields = lineFieldsOf(items[i])
        seen.add(localId)
        match (byLocal.get(localId)) {
            case None =>
                db.query("insert into parts_request_lines (request_id, draft_local_id, sort_order, name, quantity, placement, " +
                    "notes) values ($1::int, $2, $3::int, $4, $5::int, $6, $7)", withParams([requestId.toString(), localId, i.toString()],
                    lineParams(fields)))
                changed = true
            case Some(line) where jsonText(line, "removed_at") != "" || !sameLine(line, fields) =>
                db.query("update parts_request_lines set sort_order = $2::int, name = $3, quantity = $4::int, placement = $5, " +
                    "notes = $6, removed_at = null, line_revision = line_revision + 1, updated_at = now() where id = $1::int",
                    withParams([jsonScalar(line.get("id")), i.toString()], lineParams(fields)))
                changed = true
            case Some(line) where integer(line, "sort_order") != Some(i) =>
                db.query("update parts_request_lines set sort_order = $2::int where id = $1::int",
                    [jsonScalar(line.get("id")), i.toString()])
            case _ => ()
        }
    }
    let dropped = lines |> filter { line: JsonObject => !seen.contains(jsonText(line, "draft_local_id")) &&
        jsonText(line, "removed_at") == "" } |> map { line: JsonObject => integer(line, "id").getOrThrow() } |> collectArray
    if (!dropped.isEmpty()) {
        db.query("update parts_request_lines set removed_at = now(), in_basket = false, updated_at = now() where " +
            "id = any($1::int[])", [intArray(dropped)])
        db.query("update parts_search_jobs set status = 'cancelled', lease_owner = null, lease_until = null, finished_at = now(), " +
            "updated_at = now() where line_id = any($1::int[]) and status in ${ACTIVE_JOBS}", [intArray(dropped)])
        changed = true
    }
    let identityChanged = ["vin", "license_plate", "car_id", "customer_user_id", "worker_id"] |> any { column: String =>
        let key = (IDENTITY_COLUMNS |> filter { c: (String, String, String) => c[0] == column } |> first<(String, String, String)>
            ).getOrThrow()[1]
        jsonScalar(existing.get(column)) != jsonScalar(identity.get(key))
    }
    let revision = integer(existing, "revision") ?? 1
    if (!changed && !identityChanged) {
        db.query("update parts_requests set draft_version = $2::int where id = $1::int", [requestId.toString(), version.toString()])
        return jsonOf([("outcome", JsonString("unchanged")), ("requestId", JsonInt(requestId)), ("revision", JsonInt(revision))])
    }
    let status = jsonText(existing, "status")
    db.query("update parts_requests set ${identityAssignments(5)}, draft_version = $2::int, revision = revision + 1, status = $3, " +
        "published_at = now(), published_by = $4, resolved_at = null, resolved_by = null, updated_at = now() where id = $1::int",
        withParams([requestId.toString(), version.toString(), if (status == "in_progress" || status == "resolved") { "in_progress" } else {
            "submitted" }, actor], values))
    jsonOf([("outcome", JsonString("updated")), ("requestId", JsonInt(requestId)), ("revision", JsonInt(revision + 1))])
}

public func partsRequestDetail(db: Db, requestId: Int64): ?JsonObject {
    match (db.json("select jsonb_build_object('request', ${REQUEST_JSON}, 'lines', coalesce((select jsonb_agg(${REQUEST_LINE_JSON} " +
        "order by l.sort_order, l.id) from parts_request_lines l where l.request_id = q.id), '[]'), 'batches', coalesce((select " +
        "jsonb_agg(jsonb_build_object('id', b.id, 'requestRevision', b.request_revision, 'vin', b.vin, 'createdAt', b.created_at, " +
        "'createdBy', b.created_by, 'total', (select count(*) from parts_search_jobs j where j.batch_id = b.id), 'done', (select " +
        "count(*) from parts_search_jobs j where j.batch_id = b.id and j.status not in ${ACTIVE_JOBS}), 'running', (select " +
        "count(*) from parts_search_jobs j where j.batch_id = b.id and j.status = 'running'), 'queued', (select count(*) from " +
        "parts_search_jobs j where j.batch_id = b.id and j.status = 'queued'), 'found', (select count(*) from parts_search_jobs j " +
        "where j.batch_id = b.id and j.status = 'found'), 'failed', (select count(*) from parts_search_jobs j where j.batch_id = " +
        "b.id and j.status = 'error')) order by b.id desc) from (select * from parts_search_batches b where b.request_id = q.id " +
        "order by b.id desc limit 20) b), '[]'), 'summary', jsonb_build_object('lines', (select count(*) from parts_request_lines " +
        "l where l.request_id = q.id and l.removed_at is null), 'withArticle', (select count(*) from parts_request_lines l where " +
        "l.request_id = q.id and l.removed_at is null and l.article is not null), 'inBasket', (select count(*) from " +
        "parts_request_lines l where l.request_id = q.id and l.removed_at is null and l.in_basket), 'activeSearches', (select " +
        "count(*) from parts_search_jobs j where j.request_id = q.id and j.status in ${ACTIVE_JOBS})))::text from parts_requests q " +
        "where q.id = $1::int", [requestId.toString()])) {
        case found: JsonObject => found
        case _ => None
    }
}

public func listPartsRequests(db: Db, sessionId: ?Int64, all: Bool): JsonValue {
    db.json("select coalesce(jsonb_agg(${REQUEST_JSON} || jsonb_build_object('lineCount', (select count(*) from " +
        "parts_request_lines l where l.request_id = q.id and l.removed_at is null), 'withArticle', (select count(*) from " +
        "parts_request_lines l where l.request_id = q.id and l.removed_at is null and l.article is not null), 'activeSearches', " +
        "(select count(*) from parts_search_jobs j where j.request_id = q.id and j.status in ${ACTIVE_JOBS}), 'lineNames', " +
        "coalesce((select jsonb_agg(n.name order by n.sort_order) from (select l.name, l.sort_order from parts_request_lines l " +
        "where l.request_id = q.id and l.removed_at is null order by l.sort_order limit 6) n), '[]')) order by q.published_at " +
        "desc, q.id desc), '[]')::text from (select * from parts_requests q where q.draft_id is not null and ($1::int is null or " +
        "q.session_id = $1::int) and ($2::bool or q.status in ${OPEN_REQUEST_STATUSES}) order by q.published_at desc, q.id desc " +
        "limit ${MAX_REQUEST_LIST}) q", [sessionId.map { id: Int64 => id.toString() }, all.toString()])
}

public func sessionRequestStatus(db: Db, sessionId: Int64): JsonObject {
    let draft = db.json("select jsonb_build_object('id', id, 'version', version)::text from session_part_drafts where " +
        "session_id = $1::int and status = 'draft'", [sessionId.toString()])
    let draftId = integer(objectAt(draft), "id")
    let request = db.json("select (${REQUEST_JSON} || jsonb_build_object('lines', coalesce((select jsonb_agg(jsonb_build_object(" +
        "'id', l.id, 'localId', l.draft_local_id, 'name', l.name, 'quantity', l.quantity, 'placement', l.placement, 'notes', " +
        "l.notes, 'hasArticle', l.article is not null) order by l.sort_order) from parts_request_lines l where l.request_id = q.id " +
        "and l.removed_at is null), '[]')))::text from parts_requests q where q.session_id = $1::int and ($2::int is null or " +
        "q.draft_id = $2::int) order by q.published_at desc limit 1", [sessionId.toString(), draftId.map { id: Int64 =>
        id.toString() }])
    let requestDraft = integer(objectAt(request), "draftId")
    let unpublished = draftId.isSome() && requestDraft == draftId &&
        integer(objectAt(draft), "version") != integer(objectAt(request), "draftVersion")
    jsonOf([("request", request), ("draft", draft), ("unpublishedChanges", JsonBool(unpublished))])
}

func lockRequest(db: Db, requestId: Int64): JsonObject {
    let row = objectAt(db.json("select to_jsonb(q)::text from parts_requests q where q.id = $1::int for update",
        [requestId.toString()]))
    if (integer(row, "id").isNone()) {
        throw requestError(404, "not_found", "Заявка не найдена")
    }
    row
}

func lockEditable(db: Db, requestId: Int64): JsonObject {
    let row = lockRequest(db, requestId)
    if (jsonText(row, "status") == "cancelled") {
        throw requestError(409, "request_cancelled", "Заявка отменена")
    }
    row
}

func touchInProgress(db: Db, requestId: Int64): Unit {
    db.query("update parts_requests set status = 'in_progress', updated_at = now() where id = $1::int and status = 'submitted'",
        [requestId.toString()])
}

func liveLine(db: Db, requestId: Int64, lineId: Int64): JsonObject {
    let line = objectAt(db.json("select to_jsonb(l)::text from parts_request_lines l where l.id = $1::int and l.request_id = " +
        "$2::int and l.removed_at is null for update", [lineId.toString(), requestId.toString()]))
    if (integer(line, "id").isNone()) {
        throw requestError(404, "line_not_found", "Позиция заявки не найдена")
    }
    line
}

func idList(value: ?JsonValue): Array<Int64> {
    jsonArrayOf(value) |> map { v: JsonValue => positiveInt(v) ?? throw requestError(400, "invalid_request", "Invalid request") } |>
        collectArray
}

public func saveLineArticles(db: Db, requestId: Int64, entries: Array<JsonObject>, actor: String): JsonObject {
    if (entries.isEmpty() || entries.size > MAX_ARTICLE_ENTRIES) {
        throw requestError(400, "invalid_request", "Invalid request")
    }
    lockEditable(db, requestId)
    let saved = JsonArray()
    let unchanged = JsonArray()
    let conflicts = JsonArray()
    for (entry in entries) {
        let lineId = integer(entry, "lineId") ?? throw requestError(400, "invalid_request", "Invalid request")
        let line = liveLine(db, requestId, lineId)
        let article = requestArticle(jsonText(entry, "article"))
        let current = jsonText(line, "article").emptyToNone()
        if (entry.get("previous").isSome() && current != jsonText(entry, "previous").emptyToNone()) {
            conflicts.add(jsonOf([("lineId", JsonInt(lineId)), ("current", jsonOrNull(current)),
                ("source", line.get("article_source") ?? JsonNull())]))
            continue
        }
        if (current == article && (article.isNone() || jsonText(line, "article_source") == "manual")) {
            unchanged.add(JsonInt(lineId))
            continue
        }
        db.query("update parts_request_lines set article = $2::text, article_source = case when $2::text is null then null else " +
            "'manual' end, article_brand = null, article_name = null, article_product_guid = null, article_candidate_id = null, " +
            "article_verdict = null, article_resolution = null, article_updated_at = now(), article_updated_by = $3, updated_at = " +
            "now() where id = $1::int", [lineId.toString(), article, actor])
        saved.add(JsonInt(lineId))
    }
    if (saved.size() > 0) {
        touchInProgress(db, requestId)
    }
    jsonOf([("saved", saved), ("unchanged", unchanged), ("conflicts", conflicts)])
}

public func updateSearchBasket(db: Db, requestId: Int64, op: String, lineIds: Array<Int64>, note: String): JsonObject {
    if (!BASKET_OPS.contains(op)) {
        throw requestError(400, "invalid_request", "Неизвестное действие")
    }
    lockEditable(db, requestId)
    let id = requestId.toString()
    match (op) {
        case "add" =>
            for (lineId in lineIds) {
                liveLine(db, requestId, lineId)
            }
            db.query("update parts_request_lines set in_basket = true, updated_at = now() where request_id = $1::int and " +
                "id = any($2::int[])", [id, intArray(lineIds)])
        case "remove" =>
            db.query("update parts_request_lines set in_basket = false, updated_at = now() where request_id = $1::int and " +
                "id = any($2::int[])", [id, intArray(lineIds)])
        case "clear" =>
            db.query("update parts_request_lines set in_basket = false, updated_at = now() where request_id = $1::int", [id])
        case "add_unresolved" =>
            db.query("update parts_request_lines l set in_basket = true, updated_at = now() where l.request_id = $1::int and " +
                "l.removed_at is null and l.article is null and not exists (select 1 from parts_search_jobs j where j.line_id = " +
                "l.id and j.status in ${ACTIVE_JOBS})", [id])
        case _ =>
            let lineId = lineIds.get(0) ?? throw requestError(400, "invalid_request", "Invalid request")
            liveLine(db, requestId, lineId)
            db.query("update parts_request_lines set basket_note = $3, updated_at = now() where request_id = $1::int and id = " +
                "$2::int", [id, lineId.toString(), boundedLine(note, MAX_BASKET_NOTE)])
    }
    touchInProgress(db, requestId)
    jsonOf([("basket", db.json("select coalesce(jsonb_agg(id order by id), '[]')::text from parts_request_lines where " +
        "request_id = $1::int and in_basket", [id]))])
}

func queueJob(db: Db, batchId: Int64, request: JsonObject, line: JsonObject, clarification: ?String): ?Int64 {
    let query = searchQueryFor(jsonText(line, "name"), jsonText(line, "placement").emptyToNone(), clarification)
    db.query("insert into parts_search_jobs (batch_id, request_id, line_id, request_revision, line_revision, vin, query, " +
        "clarification) values ($1::int, $2::int, $3::int, $4::int, $5::int, $6, $7, $8) on conflict do nothing returning id::text",
        [batchId.toString(), jsonScalar(request.get("id")), jsonScalar(line.get("id")), jsonScalar(request.get("revision")),
            jsonScalar(line.get("line_revision")), jsonText(request, "vin").emptyToNone(), query, clarification]).get(0).flatMap {
        v: ?String => v }.map { v: String => Int64.parse(v) }
}

public func startSearchBatch(db: Db, requestId: Int64, submissionKey: String, actor: String): JsonObject {
    let request = lockEditable(db, requestId)
    let replayed = db.query("select id::text from parts_search_batches where request_id = $1::int and submission_key = $2",
        [requestId.toString(), submissionKey])
    if (!replayed.isEmpty()) {
        return jsonOf([("duplicate", JsonBool(true)), ("batchId", JsonInt(Int64.parse(replayed[0].getOrThrow()))),
            ("jobIds", JsonArray()), ("skipped", JsonArray())])
    }
    let lines = jsonObjects(db.json("select coalesce(jsonb_agg(to_jsonb(l) || jsonb_build_object('busy', exists (select 1 from " +
        "parts_search_jobs j where j.line_id = l.id and j.status in ${ACTIVE_JOBS})) order by l.sort_order, l.id), '[]')::text " +
        "from parts_request_lines l where l.request_id = $1::int and l.in_basket and l.removed_at is null",
        [requestId.toString()]))
    if (lines.isEmpty()) {
        throw requestError(400, "empty_basket", "Добавьте в подбор хотя бы одну деталь")
    }
    let skipped = JsonArray()
    let toSearch = ArrayList<JsonObject>()
    for (line in lines) {
        if (jsonTruthy(line.get("busy"))) {
            skipped.add(line.get("id").getOrThrow())
        } else {
            toSearch.add(line)
        }
    }
    if (toSearch.isEmpty()) {
        throw requestError(409, "already_searching", "Эти детали уже ищутся", details: jsonOf([("skipped", skipped)]))
    }
    let batchId = Int64.parse(db.query("insert into parts_search_batches (request_id, request_revision, vin, submission_key, " +
        "created_by) values ($1::int, $2::int, $3, $4, $5) returning id::text", [requestId.toString(),
        jsonScalar(request.get("revision")), jsonText(request, "vin").emptyToNone(), submissionKey, actor])[0].getOrThrow())
    let jobIds = JsonArray()
    for (line in toSearch) {
        match (queueJob(db, batchId, request, line, jsonText(line, "basket_note").emptyToNone())) {
            case Some(jobId) =>
                jobIds.add(JsonInt(jobId))
                db.query("update parts_request_lines set in_basket = false, updated_at = now() where id = $1::int",
                    [jsonScalar(line.get("id"))])
            case None => skipped.add(line.get("id").getOrThrow())
        }
    }
    touchInProgress(db, requestId)
    jsonOf([("duplicate", JsonBool(false)), ("batchId", JsonInt(batchId)), ("jobIds", jobIds), ("skipped", skipped)])
}

func lockJob(db: Db, requestId: Int64, jobId: Int64): JsonObject {
    let job = objectAt(db.json("select to_jsonb(j)::text from parts_search_jobs j where j.id = $1::int and j.request_id = $2::int " +
        "for update", [jobId.toString(), requestId.toString()]))
    if (integer(job, "id").isNone()) {
        throw requestError(404, "job_not_found", "Поиск не найден")
    }
    job
}

public func cancelSearchJob(db: Db, requestId: Int64, jobId: Int64): JsonObject {
    lockRequest(db, requestId)
    let job = lockJob(db, requestId, jobId)
    if (jsonText(job, "status") != "queued" && jsonText(job, "status") != "running") {
        return jsonOf([("outcome", JsonString("unchanged")), ("status", job.get("status").getOrThrow())])
    }
    db.query("update parts_search_jobs set status = 'cancelled', lease_owner = null, lease_until = null, finished_at = now(), " +
        "updated_at = now() where id = $1::int", [jobId.toString()])
    jsonOf([("outcome", JsonString("cancelled")), ("status", JsonString("cancelled"))])
}

public func retrySearchJob(db: Db, requestId: Int64, jobId: Int64): JsonObject {
    let request = lockEditable(db, requestId)
    let job = lockJob(db, requestId, jobId)
    if (jsonText(job, "status") == "queued" || jsonText(job, "status") == "running") {
        return jsonOf([("outcome", JsonString("unchanged")), ("jobId", JsonInt(jobId))])
    }
    let line = liveLine(db, requestId, integer(job, "line_id").getOrThrow())
    let note = jsonText(line, "basket_note").emptyToNone()
    let clarification = if (note.isSome()) { note } else { jsonText(job, "clarification").emptyToNone() }
    match (queueJob(db, integer(job, "batch_id").getOrThrow(), request, line, clarification)) {
        case Some(id) => jsonOf([("outcome", JsonString("queued")), ("jobId", JsonInt(id))])
        case None => jsonOf([("outcome", JsonString("unchanged"))])
    }
}

public func applySearchCandidate(db: Db, requestId: Int64, lineId: Int64, candidateId: Int64, replace: Bool,
    actor: String): JsonObject {
    lockEditable(db, requestId)
    let line = liveLine(db, requestId, lineId)
    let found = objectAt(db.json("select jsonb_build_object('article', c.article, 'brand', c.brand, 'name', c.name, 'verdict', " +
        "c.verdict, 'stale', ${JOB_STALENESS})::text from parts_search_candidates c join parts_search_jobs j on j.id = c.job_id " +
        "join parts_request_lines l on l.id = c.line_id join parts_requests q on q.id = j.request_id where c.id = $1::int and " +
        "c.line_id = $2::int and j.request_id = $3::int", [candidateId.toString(), lineId.toString(), requestId.toString()]))
    if (jsonText(found, "article") == "") {
        throw requestError(404, "candidate_not_found", "Вариант не найден для этой позиции")
    }
    if (jsonText(found, "stale") != "") {
        throw requestError(409, "stale_result",
            "Результат поиска устарел: позиция или автомобиль изменились. Запустите поиск снова.",
            details: jsonOf([("reason", found.get("stale").getOrThrow())]))
    }
    if (jsonText(line, "article") != "" && !replace) {
        throw requestError(409, "article_conflict", "У позиции уже есть артикул. Подтвердите замену.",
            details: jsonOf([("current", line.get("article").getOrThrow()), ("source", line.get("article_source") ?? JsonNull()),
                ("candidate", found.get("article").getOrThrow())]))
    }
    db.query("update parts_request_lines set article = left($2, 64), article_source = 'maxibot', article_brand = $3, " +
        "article_name = $4, article_product_guid = null, article_candidate_id = $5::int, article_verdict = $6, " +
        "article_resolution = null, article_updated_at = now(), article_updated_by = $7, updated_at = now() where id = $1::int",
        [lineId.toString(), jsonText(found, "article"), jsonText(found, "brand"), jsonText(found, "name"), candidateId.toString(),
            jsonText(found, "verdict"), actor])
    touchInProgress(db, requestId)
    jsonOf([("lineId", JsonInt(lineId)), ("article", found.get("article").getOrThrow()), ("candidateId", JsonInt(candidateId))])
}

public func recordArticleResolution(db: Db, requestId: Int64, lineId: Int64, article: String, products: JsonArray): JsonObject {
    lockRequest(db, requestId)
    let line = liveLine(db, requestId, lineId)
    if (jsonText(line, "article") != article) {
        throw requestError(409, "article_changed", "Артикул изменился, проверка устарела")
    }
    let list = JsonArray()
    for (product in jsonObjects(products)) {
        if (list.size() >= MAX_RESOLVED_PRODUCTS) {
            break
        }
        list.add(jsonOf([("guid", jsonOrNull(boundedLine(jsonText(product, "guid"), 128))),
            ("brand", jsonOrNull(boundedLine(jsonText(product, "brand"), 128))),
            ("article", jsonOrNull(boundedLine(jsonText(product, "article"), 128))),
            ("name", jsonOrNull(boundedLine(jsonText(product, "name"), 256))), ("exact", JsonBool(jsonTruthy(product.get("exact"))))]))
    }
    let status = match (list.size()) {
        case 0 => "not_found"
        case 1 => "resolved"
        case _ => "ambiguous"
    }
    let single = if (status == "resolved") { objectAt(Some(list[0])) } else { JsonObject() }
    db.query("update parts_request_lines set article_resolution = jsonb_build_object('status', $2::text, 'products', $3::jsonb, " +
        "'checkedAt', now()), article_brand = $4, article_name = $5, article_product_guid = $6, updated_at = now() where " +
        "id = $1::int", [lineId.toString(), status, list.toString(), jsonText(single, "brand").emptyToNone(),
        jsonText(single, "name").emptyToNone(), jsonText(single, "guid").emptyToNone()])
    jsonOf([("lineId", JsonInt(lineId)), ("status", JsonString(status)), ("products", list)])
}

public func selectArticleProduct(db: Db, requestId: Int64, lineId: Int64, guid: String): JsonObject {
    lockRequest(db, requestId)
    let line = liveLine(db, requestId, lineId)
    let resolution = objectAt(line.get("article_resolution"))
    let product = jsonObjects(resolution.get("products")) |> filter { p: JsonObject => jsonText(p, "guid") == guid } |>
        first<JsonObject>
    let chosen = product ?? throw requestError(404, "product_not_found", "Товар не найден среди вариантов")
    db.query("update parts_request_lines set article_brand = $2, article_name = $3, article_product_guid = $4::text, " +
        "article_resolution = article_resolution || jsonb_build_object('status', 'selected', 'selectedGuid', $4::text), " +
        "updated_at = now() where id = $1::int", [lineId.toString(), jsonText(chosen, "brand").emptyToNone(),
        jsonText(chosen, "name").emptyToNone(), guid])
    jsonOf([("lineId", JsonInt(lineId)), ("guid", JsonString(guid))])
}

public func setPartsRequestStatus(db: Db, requestId: Int64, status: String, actor: String): JsonObject {
    let request = lockRequest(db, requestId)
    if (!SETTABLE_REQUEST_STATUSES.contains(status)) {
        throw requestError(400, "invalid_status", "Недопустимый статус")
    }
    if (status == "resolved") {
        let missing = db.json("select coalesce(jsonb_agg(id order by id), '[]')::text from parts_request_lines where request_id = " +
            "$1::int and removed_at is null and article is null", [requestId.toString()])
        if (jsonArrayOf(missing).size > 0) {
            throw requestError(409, "lines_without_article", "Не у всех позиций есть артикул",
                details: jsonOf([("lineIds", missing)]))
        }
    }
    if (status == "cancelled") {
        db.query("update parts_search_jobs set status = 'cancelled', lease_owner = null, lease_until = null, finished_at = now(), " +
            "updated_at = now() where request_id = $1::int and status in ${ACTIVE_JOBS}", [requestId.toString()])
    }
    db.query("update parts_requests set status = $2::text, resolved_at = case when $2::text = 'resolved' then now() end, " +
        "resolved_by = case when $2::text = 'resolved' then $3 end, updated_at = now() where id = $1::int", [requestId.toString(), status, actor])
    jsonOf([("status", JsonString(status)), ("previous", request.get("status").getOrThrow())])
}

public struct SearchOutcome {
    public SearchOutcome(public let offers: Array<RankedOffer>, public let meta: JsonObject, public let error!: ?String = None) {}
}

public func claimSearchJobs(db: Db, owner: String, limit: Int64): Array<JsonObject> {
    if (limit <= 0) {
        return []
    }
    db.query("update parts_search_jobs set status = 'error', error = $1, lease_owner = null, lease_until = null, finished_at = " +
        "now(), updated_at = now() where status = 'running' and lease_until < now() and attempts >= max_attempts",
        [SEARCH_INTERRUPTED])
    jsonObjects(db.json("with claimed as (update parts_search_jobs set status = 'running', lease_owner = $1, lease_until = now() + " +
        "interval '${SEARCH_LEASE_MINUTES} minutes', attempts = attempts + 1, started_at = now(), updated_at = now() where id in " +
        "(select id from parts_search_jobs where (status = 'queued' or (status = 'running' and lease_until < now())) and attempts " +
        "< max_attempts order by id for update skip locked limit $2::int) returning *) select coalesce(jsonb_agg(to_jsonb(c) " +
        "order by c.id), '[]')::text from claimed c", [owner, limit.toString()])).toArray()
}

func candidateVerdict(offer: RankedOffer): String {
    let status = match (offer.compatibility) {
        case found: JsonObject => jsonText(found, "status")
        case _ => ""
    }
    if (CANDIDATE_VERDICTS.contains(status)) { status } else if (offer.isOriginal) { "original" } else { "unverified" }
}

public func completeSearchJob(db: Db, jobId: Int64, owner: String, outcome: SearchOutcome): JsonObject {
    db.transaction<JsonObject> {
        let job = objectAt(db.json("select (to_jsonb(j) || jsonb_build_object('session', q.session_id, 'staleness', " +
            "${JOB_STALENESS}))::text from parts_search_jobs j left join parts_request_lines l on l.id = j.line_id left join " +
            "parts_requests q on q.id = j.request_id where j.id = $1::int for update of j", [jobId.toString()]))
        if (integer(job, "id").isNone()) {
            return jsonOf([("applied", JsonBool(false)), ("reason", JsonString("missing"))])
        }
        let request = job.get("request_id").getOrThrow()
        let session = job.get("session") ?? JsonNull()
        if (jsonText(job, "status") != "running" || jsonText(job, "lease_owner") != owner) {
            return jsonOf([("applied", JsonBool(false)), ("requestId", request), ("sessionId", session)])
        }
        if (let Some(message) <- outcome.error) {
            db.query("update parts_search_jobs set status = 'error', error = $2, lease_owner = null, lease_until = null, " +
                "finished_at = now(), updated_at = now() where id = $1::int", [jobId.toString(), boundedLine(message,
                MAX_SEARCH_ERROR) ?? SEARCH_FAILED])
            return jsonOf([("applied", JsonBool(true)), ("requestId", request), ("sessionId", session),
                ("status", JsonString("error"))])
        }
        let offers = outcome.offers[..min(outcome.offers.size, MAX_SEARCH_CANDIDATES)]
        for (i in 0..offers.size) {
            let offer = offers[i]
            let evidence = match (offer.compatibility) {
                case found: JsonObject => found.toString()
                case _ => "{}"
            }
            db.query("insert into parts_search_candidates (job_id, line_id, rank, brand, article, name, source, verdict, evidence, " +
                "pictures, vendor_price, availability, delivery_start) values ($1::int, $2::int, $3::int, $4, $5, $6, $7, $8, " +
                "$9::jsonb, $10::jsonb, $11::numeric, $12::int, $13)", [jobId.toString(), jsonScalar(job.get("line_id")),
                (i + 1).toString(), boundedLine(offer.brand, 128) ?? "—", boundedLine(offer.article, 128) ?? "—",
                boundedLine(offer.name, 256) ?? "—", boundedLine(offer.source, 64) ?? "unknown", candidateVerdict(offer),
                evidence,
                stringArray(offer.pictures.toArray()[..min(offer.pictures.size, 6)]).toString(),
                if (offer.vendorPrice > 0.0) { offer.vendorPrice.toString() } else { None<String> },
                Int64(offer.availability).toString(), offer.deliveryStart])
        }
        let status = if (offers.isEmpty()) { "not_found" } else { "found" }
        let stale = jsonText(job, "staleness").emptyToNone()
        db.query("update parts_search_jobs set status = $2, error = null, stale = $3::bool, stale_reason = $4, result_meta = " +
            "$5::jsonb, lease_owner = null, lease_until = null, finished_at = now(), updated_at = now() where id = $1::int",
            [jobId.toString(), status, stale.isSome().toString(), stale, outcome.meta.toString()])
        jsonOf([("applied", JsonBool(true)), ("requestId", request), ("sessionId", session), ("status", JsonString(status))])
    }
}

public func searchConcurrency(): Int64 {
    let value = Int64.tryParse(getVariable("PARTS_SEARCH_CONCURRENCY") ?? "") ?? 1
    max(1, min(value, MAX_SEARCH_CONCURRENCY))
}

public func runSearchJob(db: Db, events: Events, job: JsonObject, owner: String, search: (String, String) -> SearchOutcome): Unit {
    let jobId = integer(job, "id").getOrThrow()
    let outcome = try {
        search(jsonText(job, "query"), jsonText(job, "vin"))
    } catch (e: PartSearchError) {
        let text = searchFailureText(e.code, e.explanation)
        SearchOutcome([], JsonObject(), error: if (text == "") { SEARCH_FAILED } else { text })
    } catch (e: Exception) {
        eprintln("[PartsSearch] job ${jobId} failed: ${e.message}")
        SearchOutcome([], JsonObject(), error: SEARCH_FAILED)
    }
    let written = completeSearchJob(db, jobId, owner, outcome)
    if (let Some(requestId) <- integer(written, "requestId")) {
        events.publish("parts_request.updated", requestId)
    }
    if (let Some(sessionId) <- integer(written, "sessionId")) {
        events.publish("session.updated", sessionId)
    }
}

public func liveSessionSearch(db: Db): (String, String) -> SearchOutcome {
    { partName: String, vin: String =>
        let result = PartSearch(db, chatAgent()).searchOffers(partName, vin)
        SearchOutcome(rankSessionAnalogOffers(result.offers, limit: MAX_SEARCH_CANDIDATES).toArray(), jsonOf([
            ("normalizedPartName", JsonString(partName)), ("oemArticle", jsonOrNull(result.original.article.emptyToNone()))]))
    }
}

var partsSearchRunning = false
let partsSearchLock = Mutex()

public func startPartsSearchWorker(db: Db, events: Events, search!: ?(String, String) -> SearchOutcome = None): Unit {
    synchronized(partsSearchLock) {
        if (partsSearchRunning) {
            return
        }
        partsSearchRunning = true
    }
    let owner = "server:${newKey("search")}"
    let run = search ?? liveSessionSearch(db)
    let slots = searchConcurrency()
    let busy = AtomicInt64(0)
    spawn {
        while (true) {
            try {
                for (job in claimSearchJobs(db, owner, slots - busy.load())) {
                    busy.fetchAdd(1)
                    if (let Some(requestId) <- integer(job, "request_id")) {
                        events.publish("parts_request.updated", requestId)
                    }
                    spawn {
                        try {
                            runSearchJob(db, events, job, owner, run)
                        } catch (e: Exception) {
                            eprintln("[PartsSearch] could not record a result: ${e.message}")
                        }
                        busy.fetchSub(1)
                    }
                }
            } catch (e: Exception) {
                eprintln("[PartsSearch] claim failed: ${e.message}")
            }
            sleep(SEARCH_POLL)
        }
    }
}

public class PartsRequestRoutes {
    let resolveLimiter = FixedWindowLimiter(20, Duration.minute)

    public PartsRequestRoutes(let db: Db, let auth: Auth, let events: Events,
        let lookupArticle!: ?(String) -> JsonArray = None) {}

    public func register(router: Router): Unit {
        router.get("/api/admin/sessions/:id/parts/request", sessionRequest)
        router.post("/api/admin/sessions/:id/parts/request", publish)
        router.get("/api/admin/workspace/parts-requests", list)
        router.get("/api/admin/workspace/parts-requests/:id", detail)
        router.post("/api/admin/workspace/parts-requests/:id", action)
    }

    func routeId(request: Request): Int64 {
        positiveId(request.param("id")) ?? throw workspaceError(400, "invalid_request", "Invalid request")
    }

    func sessionRequest(request: Request): Response {
        auth.requireAdmin(request)
        ok(sessionRequestStatus(db, routeId(request)))
    }

    func publish(request: Request): Response {
        let session = auth.requireAdmin(request)
        let sessionId = routeId(request)
        let body = request.json()
        let draftId = integer(body, "draftId") ?? throw workspaceError(400, "invalid_request", "Invalid request")
        let version = integer(body, "version") ?? throw workspaceError(400, "invalid_request", "Invalid request")
        let actor = adminActor(session)
        let (duplicate, result) = runAudited(db, AuditedMutation(actor, "parts_request.publish", "parts_request",
            jsonText(body, "submissionKey"), jsonOf([("sessionId", JsonInt(sessionId)), ("draftId", JsonInt(draftId)),
            ("version", JsonInt(version))]))) {
            let published = publishPartsRequest(db, sessionId, draftId, version, actor)
            (jsonScalar(published.get("requestId")), published)
        }
        let fields = jsonCopy(objectAt(result))
        if (!duplicate && jsonText(fields, "outcome") != "unchanged") {
            events.publish("parts_request.updated", integer(fields, "requestId") ?? 0)
            events.publish("session.updated", sessionId)
        }
        fields.put("duplicate", JsonBool(duplicate))
        fields.put("request", sessionRequestStatus(db, sessionId).get("request").getOrThrow())
        ok(fields, status: if (duplicate) { 200 } else { 201 })
    }

    func list(request: Request): Response {
        auth.requireAdmin(request)
        let sessionId = request.query("sessionId").flatMap { v: String => positiveId(v) }
        ok(jsonOf([("requests", listPartsRequests(db, sessionId, request.query("scope") == Some("all")))]))
    }

    func detail(request: Request): Response {
        auth.requireAdmin(request)
        ok(partsRequestDetail(db, routeId(request)) ?? throw workspaceError(404, "not_found", "Заявка не найдена"))
    }

    func lookup(session: Session, requestId: Int64, lineId: Int64): (String, JsonArray) {
        throttle(resolveLimiter, "admin:${adminActor(session)}")
        let line = objectAt(db.json("select to_jsonb(l)::text from parts_request_lines l where l.id = $1::int and l.request_id = " +
            "$2::int and l.removed_at is null", [lineId.toString(), requestId.toString()]))
        if (integer(line, "id").isNone()) {
            throw requestError(404, "line_not_found", "Позиция заявки не найдена")
        }
        let article = jsonText(line, "article")
        if (article == "") {
            throw requestError(400, "no_article", "Сначала введите и сохраните артикул")
        }
        try {
            let products = match (lookupArticle) {
                case Some(fake) => fake(article)
                case None => articleProducts(mapRosskoOffers(searchRosskoArticle(db, article), article), article)
            }
            (article, products)
        } catch (e: Exception) {
            throw requestError(502, "lookup_failed", "Не удалось проверить артикул в каталоге. Повторите.")
        }
    }

    func action(request: Request): Response {
        let session = auth.requireAdmin(request)
        let requestId = routeId(request)
        let body = request.json()
        let kind = jsonText(body, "action")
        let actor = adminActor(session)
        let found = if (kind == "resolve_article") {
            Some(lookup(session, requestId, integer(body, "lineId") ?? throw workspaceError(400, "invalid_request",
                "Invalid request")))
        } else {
            None<(String, JsonArray)>
        }
        let record = jsonCopy(body)
        record.put("requestId", JsonInt(requestId))
        let (duplicate, result) = runAudited(db, AuditedMutation(actor, "parts_request.${kind}", "parts_request",
            jsonText(body, "submissionKey"), record)) {
            (requestId.toString(), mutate(kind, body, requestId, actor, found))
        }
        if (!duplicate) {
            events.publish("parts_request.updated", requestId)
        }
        ok(jsonOf([("result", result), ("duplicate", JsonBool(duplicate)), ("detail", partsRequestDetail(db, requestId) ??
            JsonNull())]))
    }

    func required(body: JsonObject, key: String): Int64 {
        integer(body, key) ?? throw workspaceError(400, "invalid_request", "Invalid request")
    }

    func mutate(kind: String, body: JsonObject, requestId: Int64, actor: String, found: ?(String, JsonArray)): JsonObject {
        match (kind) {
            case "save_articles" => saveLineArticles(db, requestId, jsonObjects(body.get("entries")).toArray(), actor)
            case "basket" => updateSearchBasket(db, requestId, jsonText(body, "op"), idList(body.get("lineIds")),
                jsonText(body, "note"))
            case "start_search" => startSearchBatch(db, requestId, jsonText(body, "submissionKey"), actor)
            case "cancel_job" => cancelSearchJob(db, requestId, required(body, "jobId"))
            case "retry_job" => retrySearchJob(db, requestId, required(body, "jobId"))
            case "use_candidate" => applySearchCandidate(db, requestId, required(body, "lineId"), required(body, "candidateId"),
                jsonTruthy(body.get("replace")), actor)
            case "resolve_article" =>
                let (article, products) = found.getOrThrow()
                recordArticleResolution(db, requestId, required(body, "lineId"), article, products)
            case "select_product" => selectArticleProduct(db, requestId, required(body, "lineId"), jsonText(body, "guid"))
            case "set_status" => setPartsRequestStatus(db, requestId, jsonText(body, "status"), actor)
            case _ => throw workspaceError(400, "invalid_request", "Invalid request")
        }
    }
}
