package carmax_server.services

import std.collection.*
import std.convert.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

public const WORKER_STREAM = "/api/worker/events"
const MAX_WORKER_REPAIRS = 100
const MAX_WORKER_REPORTS = 200
const MAX_WORKER_REPORT_TEXT = 2000
const MAX_WORKER_TITLE = 200
const MAX_WORKER_PART_LINES = 30
const MIN_WORKER_PART_NAME = 2
let WORKER_STAGES: Array<(String, String)> = [("diagnostics", "Диагностика"), ("in_repair", "В ремонте"),
    ("waiting_parts", "Ждём запчасти"), ("testing", "Проверка"), ("ready", "Готово к выдаче")]

public func activeWorkerFor(db: Db, userId: Int64): ?JsonObject {
    match (db.json("select jsonb_build_object('id', id, 'businessId', worker_id, 'name', name, 'speciality', nullif(speciality, " +
        "''))::text from workers where user_id = $1::int and account_status = 'active' and archived_at is null",
        [userId.toString()])) {
        case found: JsonObject => found
        case _ => None
    }
}

public func requireWorker(auth: Auth, db: Db, request: Request): JsonObject {
    let session = auth.session(request) ?? throw ApiError(401, "Войдите, чтобы продолжить",
        data: jsonOf([("code", JsonString("no_session"))]))
    if (let Some(worker) <- activeWorkerFor(db, session.user.id)) {
        return worker
    }
    let linked = !db.query("select id::text from workers where user_id = $1::int", [session.user.id.toString()]).isEmpty()
    if (linked) {
        throw ApiError(403, "Учётная запись мастера отключена. Обратитесь к администратору.",
            data: jsonOf([("code", JsonString("deactivated"))]))
    }
    throw ApiError(403, "Доступ только для мастеров", data: jsonOf([("code", JsonString("not_worker"))]))
}

func workerAccess(workerParam: String): String {
    "(ls.assigned_worker_id = ${workerParam}::int or exists (select 1 from live_session_workers lsw where lsw.session_id = ls.id " +
        "and lsw.worker_id = ${workerParam}::int and lsw.released_at is null))"
}

public func canWorkerAccess(db: Db, workerId: Int64, sessionId: Int64): Bool {
    !db.query("select ls.id::text from live_sessions ls where ls.id = $2::int and ${workerAccess("$1")}",
        [workerId.toString(), sessionId.toString()]).isEmpty()
}

func lockWorkerSession(db: Db, workerId: Int64, sessionId: Int64): JsonObject {
    let session = objectAt(db.json("select to_jsonb(ls)::text from live_sessions ls where ls.id = $2::int and " +
        "${workerAccess("$1")} for update of ls", [workerId.toString(), sessionId.toString()]))
    if (integer(session, "id").isNone()) {
        throw workspaceError(404, "not_found", "Ремонт не найден")
    }
    if (jsonText(session, "status") != "active") {
        throw workspaceError(409, "session_not_active", "Ремонт уже завершён")
    }
    session
}

func stageLabels(): String {
    let cases = WORKER_STAGES |> map { s: (String, String) => "when '${s[0]}' then '${s[1]}'" } |> collectArray
    "case st.stage ${String.join(cases, delimiter: " ")} else st.stage end"
}

let LATEST_STAGE = "left join lateral (select ev.payload->>'stage' as stage, ev.created_at as at from session_events ev where " +
    "ev.session_id = ls.id and ev.type = 'worker_report' and ev.payload->>'kind' = 'stage' order by ev.id desc limit 1) st on true"

func stageJson(): String {
    "case when st.stage is not null then jsonb_build_object('key', st.stage, 'label', ${stageLabels()}, 'at', st.at) end"
}

let WORKER_VEHICLE = "jsonb_build_object('make', nullif(r.client_car_make, ''), 'model', nullif(r.client_car_model, ''), 'year', " +
    "r.client_car_year, 'plate', nullif(r.client_car_license_plate, ''), 'vin', nullif(r.client_car_vin, ''))"

public func listWorkerRepairs(db: Db, workerId: Int64): JsonValue {
    db.json("select coalesce(jsonb_agg(x.json order by x.active desc, x.created desc, x.id desc), '[]')::text from (select " +
        "ls.id, ls.status = 'active' as active, ls.created_at as created, jsonb_build_object('id', ls.id, 'status', ls.status, " +
        "'boxNumber', ls.box_number, 'source', ls.source, 'role', case when ls.assigned_worker_id = $1::int then 'lead' else " +
        "'shared' end, 'createdAt', ls.created_at, 'endedAt', ls.ended_at, 'customerName', nullif(r.client_name, ''), 'vehicle', " +
        "${WORKER_VEHICLE}, 'stage', ${stageJson()}) as json from live_sessions ls left join reservations r on r.id = " +
        "ls.reservation_id ${LATEST_STAGE} where ${workerAccess("$1")} order by (ls.status = 'active') desc, ls.created_at desc, " +
        "ls.id desc limit ${MAX_WORKER_REPAIRS}) x", [workerId.toString()])
}

public func workerRepair(db: Db, workerId: Int64, sessionId: Int64): JsonObject {
    if (!canWorkerAccess(db, workerId, sessionId)) {
        throw workspaceError(404, "not_found", "Ремонт не найден")
    }
    let stageCase = stageLabels().replace("st.stage", "ev.payload->>'stage'")
    db.json("select jsonb_build_object('id', ls.id, 'status', ls.status, 'source', ls.source, 'role', case when " +
        "ls.assigned_worker_id = $1::int then 'lead' else 'shared' end, 'boxNumber', ls.box_number, 'createdAt', ls.created_at, " +
        "'endedAt', ls.ended_at, 'lead', case when lead.id is not null then jsonb_build_object('name', lead.name, 'isMe', " +
        "lead.id = $1::int) end, 'customer', jsonb_build_object('name', nullif(r.client_name, ''), 'phone', " +
        "nullif(r.client_phone, '')), 'vehicle', ${WORKER_VEHICLE}, 'stage', ${stageJson()}, 'reports', coalesce((select " +
        "jsonb_agg(jsonb_build_object('id', ev.id, 'kind', coalesce(ev.payload->>'kind', 'note'), 'title', ev.payload->>'title', " +
        "'text', ev.payload->>'text', 'stage', case when ev.payload->>'stage' is not null then jsonb_build_object('key', " +
        "ev.payload->>'stage', 'label', ${stageCase}) end, 'author', coalesce(aw.name, ev.payload->>'workerName'), 'mine', " +
        "ev.actor_worker_id = $1::int, 'createdAt', ev.created_at) order by ev.id desc) from (select * from session_events e " +
        "where e.session_id = ls.id and e.type = 'worker_report' order by e.id desc limit ${MAX_WORKER_REPORTS}) ev left join " +
        "workers aw on aw.id = ev.actor_worker_id), '[]'), 'works', coalesce((select jsonb_agg(jsonb_build_object('id', w.id, " +
        "'title', coalesce(nullif(w.service_type, ''), nullif(w.description, ''), 'Работа'), 'status', w.status, 'worker', " +
        "ww.name) order by w.id) from reservation_repair_works w left join workers ww on ww.id = w.assigned_worker_id where " +
        "w.reservation_id = ls.reservation_id), '[]'), 'partsRequests', coalesce((select jsonb_agg(jsonb_build_object('id', q.id, " +
        "'status', q.status, 'publishedAt', q.published_at, 'requestedBy', rw.name, 'lines', coalesce((select jsonb_agg(" +
        "jsonb_build_object('id', l.id, 'name', l.name, 'quantity', l.quantity, 'notes', l.notes) order by l.sort_order) from " +
        "parts_request_lines l where l.request_id = q.id and l.removed_at is null), '[]')) order by q.published_at desc nulls " +
        "last, q.id desc) from parts_requests q left join workers rw on rw.id = q.requested_by_worker_id where q.session_id = " +
        "ls.id), '[]'), 'team', coalesce((select jsonb_agg(jsonb_build_object('name', tw.name, 'kind', case when t.worker_id = " +
        "ls.assigned_worker_id then 'lead' else 'shared' end, 'assignedAt', t.created_at, 'releasedAt', t.released_at) order " +
        "by t.created_at, t.id) from live_session_workers t join workers tw on tw.id = t.worker_id where t.session_id = ls.id), " +
        "'[]'))::text from live_sessions ls left join reservations r on r.id = ls.reservation_id left join workers lead on " +
        "lead.id = ls.assigned_worker_id ${LATEST_STAGE} where ls.id = $2::int", [workerId.toString(), sessionId.toString()])
        .asObject()
}

public func workerBays(db: Db): JsonObject {
    jsonOf([("boxNumbers", boxNumbersJson()), ("occupiedBoxes", occupiedBoxes(db))])
}

public func addWorkerReport(db: Db, worker: JsonObject, sessionId: Int64, report: JsonObject): JsonObject {
    let workerId = integer(worker, "id").getOrThrow()
    lockWorkerSession(db, workerId, sessionId)
    let payload = jsonCopy(report)
    payload.put("workerName", worker.get("name").getOrThrow())
    let eventId = appendSessionEvent(db, sessionId, "system", "worker_report", payload, actorWorkerId: workerId)
    jsonOf([("eventId", JsonInt(eventId))])
}

public func workerReportOf(body: JsonObject): JsonObject {
    let text = jsonScalar(body.get("text"))
    if (text.toRuneArray().size > MAX_WORKER_REPORT_TEXT) {
        throw workspaceError(400, "invalid_request", "Проверьте введённые данные")
    }
    match (jsonText(body, "action")) {
        case "note" =>
            if (text == "") {
                throw workspaceError(400, "invalid_request", "Проверьте введённые данные")
            }
            jsonOf([("kind", JsonString("note")), ("text", JsonString(text))])
        case "work_done" =>
            let title = jsonScalar(body.get("title"))
            if (title == "" || title.toRuneArray().size > MAX_WORKER_TITLE) {
                throw workspaceError(400, "invalid_request", "Проверьте введённые данные")
            }
            jsonOf([("kind", JsonString("work_done")), ("title", JsonString(title)), ("text", JsonString(text))])
        case _ =>
            let stage = jsonText(body, "stage")
            if (!(WORKER_STAGES |> any { s: (String, String) => s[0] == stage })) {
                throw workspaceError(400, "invalid_request", "Проверьте введённые данные")
            }
            jsonOf([("kind", JsonString("stage")), ("stage", JsonString(stage))])
    }
}

public func moveWorkerRepairBox(db: Db, workerId: Int64, sessionId: Int64, box: ?Int64): JsonObject {
    let number = validBox(box) ?? throw workspaceError(400, "invalid_request", "Проверьте введённые данные")
    let session = lockWorkerSession(db, workerId, sessionId)
    let changed = boxIfChanged(db, session, number)
    jsonOf([("sessionId", JsonInt(sessionId)), ("boxNumber", JsonInt(number)), ("changed", JsonBool(changed))])
}

public func submitWorkerPartsRequest(db: Db, workerId: Int64, sessionId: Int64, lines: Array<JsonObject>): JsonObject {
    if (lines.isEmpty() || lines.size > MAX_WORKER_PART_LINES) {
        throw workspaceError(400, "invalid_request", "Проверьте введённые данные")
    }
    lockWorkerSession(db, workerId, sessionId)
    let draft = openDraft(db, sessionId)
    let items = ArrayList<JsonObject>(jsonObjects(draft.get("items")))
    for (line in lines) {
        if (jsonScalar(line.get("name")).toRuneArray().size < MIN_WORKER_PART_NAME) {
            throw workspaceError(400, "invalid_request", "Проверьте введённые данные")
        }
        let quantity = integer(line, "quantity")
        let item = jsonOf([("name", line.get("name").getOrThrow()), ("quantity", JsonInt(quantity ?? 1))])
        if (quantity.isNone()) {
            item.put("quantityUnspecified", JsonBool(true))
        }
        if (let Some(notes) <- line.get("notes")) {
            item.put("notes", notes)
        }
        if (items.size >= MAX_DRAFT_ITEMS) {
            throw draftError("В списке не больше ${MAX_DRAFT_ITEMS} деталей")
        }
        items.add(newDraftItem(item))
    }
    let list = JsonArray()
    for (item in items) {
        list.add(item)
    }
    let draftId = integer(draft, "id").getOrThrow()
    let version = db.query("update session_part_drafts set items = $3::jsonb, version = version + 1, last_mutation_key = $4, " +
        "updated_at = now() where id = $1::int and version = $2::int and status = 'draft' returning version::text",
        [draftId.toString(), jsonScalar(draft.get("version")), list.toString(), "worker-${workerId}-${newKey("parts")}"])
    let next = version.get(0).flatMap { v: ?String => v } ?? throw workspaceError(409, "stale_draft",
        "Список запчастей изменился. Повторите отправку.")
    let published = publishPartsRequest(db, sessionId, draftId, Int64.parse(next), "worker:${workerId}")
    db.query("update parts_requests set requested_by_worker_id = $2::int where id = $1::int and requested_by_worker_id is null",
        [jsonScalar(published.get("requestId")), workerId.toString()])
    jsonOf([("requestId", published.get("requestId").getOrThrow()), ("outcome", published.get("outcome").getOrThrow())])
}

public func activatePendingWorker(db: Db, phone: String): JsonObject {
    let worker = objectAt(db.json("select jsonb_build_object('id', id, 'name', name)::text from workers where phone = $1 and " +
        "account_status = 'pending' and archived_at is null order by id limit 1 for update", [phone]))
    let workerId = integer(worker, "id") ?? throw workspaceError(400, "activation_unavailable",
        "Приглашение мастера не найдено. Обратитесь к администратору.")
    if (!db.query("select id::text from users where phone = $1", [phone]).isEmpty()) {
        throw workspaceError(400, "identity_conflict",
            "Этот номер уже используется другой учётной записью. Обратитесь к администратору.")
    }
    let user = db.json("insert into users (phone, is_verified, name, chat_source, chat_external_id) values ($1, true, $2, " +
        "'website', $3) returning row_to_json(users)::text", [phone, jsonText(worker, "name"), "web:${phone}"]).asObject()
    db.query("update workers set account_status = 'active', user_id = $2::int, activated_at = now(), updated_at = now() where " +
        "id = $1::int", [workerId.toString(), jsonScalar(user.get("id"))])
    user
}

public class WorkerPortalRoutes {
    public WorkerPortalRoutes(let db: Db, let auth: Auth, let events: Events) {}

    public func register(router: Router): Unit {
        router.get("/api/worker/repairs", repairs)
        router.post("/api/worker/repairs", walkIn)
        router.get("/api/worker/repairs/:id", repair)
        router.post("/api/worker/repairs/:id", action)
    }

    func sessionId(request: Request): Int64 {
        positiveId(request.param("id")) ?? throw workspaceError(404, "not_found", "Ремонт не найден")
    }

    func repairs(request: Request): Response {
        let worker = requireWorker(auth, db, request)
        ok(jsonOf([("worker", worker), ("repairs", listWorkerRepairs(db, integer(worker, "id").getOrThrow())),
            ("bays", workerBays(db))]))
    }

    func walkIn(request: Request): Response {
        let worker = requireWorker(auth, db, request)
        let workerId = integer(worker, "id").getOrThrow()
        let body = request.json()
        let customer = objectAt(body.get("customer"))
        let vehicle = objectAt(body.get("vehicle"))
        let form = parseWalkInForm(jsonOf([("name", customer.get("name") ?? JsonString("")), ("phone", customer.get("phone") ??
            JsonString("")), ("plate", vehicle.get("plate") ?? JsonString("")), ("make", vehicle.get("make") ?? JsonNull()),
            ("model", vehicle.get("model") ?? JsonNull()), ("boxNumber", body.get("boxNumber") ?? JsonNull())]))
        let (duplicate, result) = runAudited(db, AuditedMutation("worker:${workerId}", "worker.${workerId}.walk_in",
            "live_session", jsonText(body, "submissionKey"), jsonOf([("name", JsonString(form.name)), ("phone",
            JsonString(form.phone)), ("plate", JsonString(form.plate))]))) {
            let created = createDirectWalkIn(db, form, worker: workerId)
            (jsonScalar(created.get("sessionId")), created)
        }
        let fields = objectAt(result)
        let id = integer(fields, "sessionId").getOrThrow()
        if (!canWorkerAccess(db, workerId, id)) {
            throw workspaceError(404, "not_found", "Ремонт не найден")
        }
        if (!duplicate && jsonTruthy(fields.get("created"))) {
            events.publish("session.updated", id)
            notifySessionStatus(db, events, id, "active")
        }
        ok(jsonOf([("duplicate", JsonBool(duplicate)), ("repair", jsonOf([("id", JsonInt(id)), ("created",
            JsonBool(jsonTruthy(fields.get("created")))), ("boxNumber", fields.get("boxNumber") ?? JsonNull())]))]),
            status: if (duplicate) { 200 } else { 201 })
    }

    func repair(request: Request): Response {
        let worker = requireWorker(auth, db, request)
        ok(jsonOf([("repair", workerRepair(db, integer(worker, "id").getOrThrow(), sessionId(request))), ("bays",
            workerBays(db))]))
    }

    func action(request: Request): Response {
        let worker = requireWorker(auth, db, request)
        let workerId = integer(worker, "id").getOrThrow()
        let id = sessionId(request)
        let body = request.json()
        let kind = jsonText(body, "action")
        let record = jsonCopy(body)
        record.put("sessionId", JsonInt(id))
        let (duplicate, result) = runAudited(db, AuditedMutation("worker:${workerId}", "worker.${workerId}.${kind}",
            "live_session", jsonText(body, "submissionKey"), record)) {
            let outcome = match (kind) {
                case "note" | "work_done" | "stage" => addWorkerReport(db, worker, id, workerReportOf(body))
                case "move_box" => moveWorkerRepairBox(db, workerId, id, integer(body, "boxNumber"))
                case "parts_request" => submitWorkerPartsRequest(db, workerId, id, jsonObjects(body.get("lines")).toArray())
                case _ => throw workspaceError(400, "invalid_request", "Проверьте введённые данные")
            }
            outcome.put("sessionId", JsonInt(id))
            (id.toString(), outcome)
        }
        if (!duplicate) {
            events.publish("session.updated", id)
            if (let Some(requestId) <- integer(objectAt(result), "requestId")) {
                events.publish("parts_request.updated", requestId)
            }
        }
        ok(jsonOf([("duplicate", JsonBool(duplicate)), ("result", result), ("repair", workerRepair(db, workerId, id))]))
    }
}

public func workerFrame(frame: String, workerId: Int64, known: HashSet<Int64>, db: Db): String {
    let event = JsonValue.fromStr(frame).asObject()
    if (jsonText(event, "type") != "session.updated") {
        return ""
    }
    let sessionId = integer(event, "entityId") ?? return ""
    if (canWorkerAccess(db, workerId, sessionId)) {
        let fresh = known.add(sessionId)
        return "event: ${if (fresh) { "repairs.updated" } else { "repair.updated" }}\ndata: {\"id\":${sessionId}}\n\n"
    }
    if (known.remove(sessionId)) { "event: repairs.updated\ndata: {}\n\n" } else { "" }
}
