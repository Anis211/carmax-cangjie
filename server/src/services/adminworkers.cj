package carmax_server.services

import std.collection.*
import std.convert.*
import std.sort.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

public let ENTRY_STATUSES = ["assigned", "in_progress", "paused", "completed"]
let ENTRY_STATUS_RU = HashMap<String, String>([("assigned", "Назначено"), ("in_progress", "В работе"),
    ("paused", "Приостановлено"), ("completed", "Завершено")])
let WORKER_LIST_STATUSES = ["active", "archived", "all"]
let JOURNAL_STATUSES = ["all", "assigned", "in_progress", "paused", "completed"]
const MAX_RANGE_DAYS = 370
const MAX_WORKER_NAME = 120
const MAX_SPECIALITY = 120
const MAX_ENTRY_TEXT = 500
const MAX_UNIT = 16
const MAX_VOID_REASON = 300
const MIN_VOID_REASON = 3
const MAX_ENTRY_MINUTES = 1440
const MAX_ENTRY_QUANTITY = 100000.0
const MAX_WORKER_PAYMENT = 100000000.0
const MAX_ASSIGNABLE = 40
const IIN_DIGITS = 12
const MIN_WORKER_PHONE_DIGITS = 3
let IIN_FIRST_WEIGHTS: Array<Int64> = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
let IIN_SECOND_WEIGHTS: Array<Int64> = [3, 4, 5, 6, 7, 8, 9, 10, 11, 1, 2]
let WORK_STATUS_TO_ENTRY = "case w.status when 'in-progress' then 'in_progress' when 'completed' then 'completed' else 'assigned' end"
let ACCRUAL_RULES = jsonOf([
    ("accrual", JsonString("Начисление мастеру записывается один раз — при завершении работы в ремонте: половина стоимости работ, округление до тиына вверх.")),
    ("entries", JsonString("Записи журнала не меняют статус работы и не начисляют оплату.")),
    ("payments", JsonString("Выплаты — это записи о деньгах, переданных мастеру вне системы."))])

public func validateIin(input: String): (?String, String) {
    let value = input.replace(" ", "").replace("-", "")
    if (value == "") {
        return (None, "Укажите ИИН")
    }
    if (!(value.toRuneArray() |> all { c: Rune => c.isAsciiNumber() })) {
        return (None, "ИИН состоит только из цифр")
    }
    if (value.size != IIN_DIGITS) {
        return (None, "ИИН должен содержать 12 цифр")
    }
    let digits = value.toRuneArray() |> map { c: Rune => Int64(UInt32(c) - UInt32(r'0')) } |> collectArray
    let month = digits[2] * 10 + digits[3]
    let day = digits[4] * 10 + digits[5]
    if (month < 1 || month > 12 || day < 1 || day > 31) {
        return (None, "ИИН: первые 6 цифр — дата рождения ГГММДД")
    }
    if (digits[6] > 6) {
        return (None, "Проверьте ИИН: 7-я цифра должна быть от 0 до 6")
    }
    let weighted = { weights: Array<Int64> =>
        var sum = 0
        for (i in 0..weights.size) {
            sum += digits[i] * weights[i]
        }
        sum % 11
    }
    var check = weighted(IIN_FIRST_WEIGHTS)
    if (check == 10) {
        check = weighted(IIN_SECOND_WEIGHTS)
    }
    if (check == 10 || check != digits[11]) {
        return (None, "ИИН не прошёл проверку контрольной цифры")
    }
    (value, "")
}

public func maskIin(iin: String): ?String {
    let value = iin.replace(" ", "").replace("-", "")
    if (value.size < 4) { None } else { "•••• •••• ${value[value.size - 4..]}" }
}

func workerError(message: String, field!: String = "", code!: String = "invalid_input", status!: UInt16 = 400): ApiError {
    inputError(message, field: field, code: code, status: status)
}

public func parseWorkerInput(input: JsonObject, partial!: Bool = false): JsonObject {
    let out = JsonObject()
    let has = { field: String => !partial || input.get(field).isSome() }
    if (has("name")) {
        out.put("name", JsonString(cleanText(input.get("name"), MAX_WORKER_NAME, "Имя", required: true, minLength: MIN_NAME)
            .getOrThrow()))
    }
    if (has("phone")) {
        let phone = normalizePhone(jsonScalar(input.get("phone"))) ??
            throw workerError("Укажите корректный номер телефона", field: "phone", code: "invalid_phone")
        out.put("phone", JsonString(phone))
    }
    if (has("speciality")) {
        out.put("speciality", JsonString(cleanText(input.get("speciality"), MAX_SPECIALITY, "Специализация") ?? ""))
    }
    if (has("email")) {
        out.put("email", jsonOrNull(cleanEmail(input.get("email"))))
    }
    if (has("notes")) {
        out.put("notes", jsonOrNull(cleanNote(input.get("notes"))))
    }
    if (has("iin")) {
        let (iin, message) = validateIin(jsonScalar(input.get("iin")))
        out.put("iin", JsonString(iin ?? throw workerError(message, field: "iin", code: "invalid_iin")))
    }
    if (jsonTruthy(input.get("linkAccount"))) {
        throw workerError("Учётная запись мастера связывается только через активацию по SMS-коду", field: "phone")
    }
    out
}

func redactWorker(input: JsonObject): JsonObject {
    let out = without(input, ["iin"])
    if (let Some(iin) <- input.get("iin")) {
        out.put("iin", jsonOrNull(maskIin(jsonScalar(Some(iin)))))
    }
    out
}

func assertWorkerIdentityFree(db: Db, auth: Auth, phone: ?String, iin: ?String, workerId: Int64): Unit {
    if (let Some(number) <- phone) {
        db.query("select pg_advisory_xact_lock(hashtext($1))::text", ["worker-phone:${number}"])
        if (auth.isAdminPhone(number)) {
            throw workerError("Этот телефон принадлежит администратору. Мастер с ним не может быть создан.", field: "phone",
                code: "identity_conflict", status: 409)
        }
        let account = db.json("select jsonb_build_object('id', u.id, 'worker', (select w.id from workers w where w.user_id = u.id " +
            "limit 1))::text from users u where u.phone = $1", [number])
        if (let Some(found) <- (account as JsonObject)) {
            if (integer(found, "worker") != Some(workerId)) {
                throw workerError(if (integer(found, "worker").isSome()) {
                    "Этот телефон уже привязан к учётной записи другого мастера."
                } else {
                    "С этим телефоном уже зарегистрирован клиент. Укажите другой номер — учётные записи не объединяются автоматически."
                }, field: "phone", code: "identity_conflict", status: 409)
            }
        }
        let clash = db.json("select jsonb_build_object('id', id, 'name', name, 'archived', archived_at is not null)::text " +
            "from workers where phone = $1 and id <> $2::int limit 1", [number, workerId.toString()])
        if (let Some(found) <- (clash as JsonObject)) {
            throw workspaceError(409, "duplicate_worker", if (jsonTruthy(found.get("archived"))) {
                "Мастер с этим телефоном есть в архиве: «${jsonText(found, "name")}»"
            } else {
                "Мастер с этим телефоном уже есть: «${jsonText(found, "name")}»"
            }, details: jsonOf([("field", JsonString("phone")), ("workerId", found.get("id").getOrThrow())]))
        }
    }
    if (let Some(value) <- iin) {
        db.query("select pg_advisory_xact_lock(hashtext($1))::text", ["worker-iin:${value}"])
        let clash = db.query("select id::text from workers where iin = $1 and id <> $2::int limit 1", [value, workerId.toString()])
        if (!clash.isEmpty()) {
            throw workspaceError(409, "duplicate_iin", "Мастер с таким ИИН уже есть",
                details: jsonOf([("field", JsonString("iin")), ("workerId", JsonInt(Int64.parse(clash[0].getOrThrow())))]))
        }
    }
}

public func createWorker(db: Db, auth: Auth, input: JsonObject): JsonObject {
    let phone = jsonText(input, "phone")
    let iin = jsonText(input, "iin")
    if (jsonText(input, "name") == "" || phone == "") {
        throw workerError("Имя и телефон обязательны")
    }
    if (iin == "") {
        throw workerError("Укажите ИИН", field: "iin", code: "invalid_iin")
    }
    assertWorkerIdentityFree(db, auth, phone, iin, 0)
    db.json("insert into workers (worker_id, name, phone, speciality, email, notes, iin, account_status, invited_at) " +
        "values ('w-' || gen_random_uuid(), $1, $2, $3, $4, $5, $6, 'pending', now()) returning jsonb_build_object('id', id, " +
        "'businessId', worker_id, 'accountStatus', account_status)::text", [jsonText(input, "name"), phone,
        jsonText(input, "speciality"), jsonText(input, "email").emptyToNone(), jsonText(input, "notes").emptyToNone(), iin]).asObject()
}

extend String {
    func emptyToNone(): ?String {
        if (this == "") { None } else { this }
    }
}

func lockedWorker(db: Db, id: Int64, lock!: Bool = false): JsonObject {
    match (db.json("select to_jsonb(w)::text from workers w where id = $1::int${if (lock) { " for update" } else { "" }}",
        [id.toString()])) {
        case found: JsonObject => found
        case _ => throw workspaceError(404, "not_found", "Мастер не найден")
    }
}

let WORKER_FIELDS = ["name", "phone", "speciality", "email", "notes", "iin"]

public func updateWorker(db: Db, auth: Auth, id: Int64, action: String, patch: JsonObject): JsonObject {
    let worker = lockedWorker(db, id, lock: true)
    let archived = !(worker.get("archived_at").getOrThrow() is JsonNull)
    let set = JsonObject()
    var archive: ?Bool = None
    match (action) {
        case "archive" =>
            if (archived) {
                throw workspaceError(409, "already_archived", "Мастер уже в архиве")
            }
            archive = true
        case "reactivate" =>
            if (!archived) {
                throw workspaceError(409, "not_archived", "Мастер не в архиве")
            }
            archive = false
        case "" => ()
        case _ => throw workerError("Неизвестное действие")
    }
    for (field in WORKER_FIELDS) {
        if (let Some(value) <- patch.get(field)) {
            set.put(field, value)
        }
    }
    if (jsonScalar(set.get("iin")) != "" && jsonScalar(set.get("iin")) == jsonText(worker, "iin")) {
        set.put("iin", JsonNull())
    }
    let phoneChange = jsonText(set, "phone") != "" && jsonText(set, "phone") != jsonText(worker, "phone")
    let iinChange = jsonText(set, "iin") != ""
    if (phoneChange && jsonText(worker, "account_status") == "active") {
        throw workerError("Телефон активированной учётной записи не меняется. Архивируйте мастера и создайте новое приглашение.",
            field: "phone", code: "phone_locked", status: 409)
    }
    let fields = WORKER_FIELDS |> filter { field: String =>
        match (field) {
            case "phone" => phoneChange
            case "iin" => iinChange
            case _ => set.get(field).isSome()
        }
    } |> collectArray
    if (fields.isEmpty() && archive.isNone()) {
        throw workerError("Нечего сохранять")
    }
    if (phoneChange || iinChange) {
        assertWorkerIdentityFree(db, auth, if (phoneChange) { jsonText(set, "phone") } else { None },
            if (iinChange) { jsonText(set, "iin") } else { None }, id)
    }
    if (phoneChange) {
        db.query("delete from otp_codes where phone = $1", [jsonText(worker, "phone")])
    }
    let before = JsonObject()
    let after = JsonObject()
    for (field in fields) {
        before.put(field, worker.get(field) ?? JsonNull())
        after.put(field, set.get(field).getOrThrow())
        db.query("update workers set ${field} = $2, updated_at = now() where id = $1::int",
            [id.toString(), match (set.get(field)) {
                case Some(v: JsonString) => Some(v.getValue())
                case _ => None<String>
            }])
    }
    if (let Some(archiving) <- archive) {
        before.put("archived_at", worker.get("archived_at").getOrThrow())
        let stamp = db.json("update workers set archived_at = case when $2 then now() end, updated_at = now() where id = $1::int " +
            "returning to_jsonb(archived_at)::text", [id.toString(), archiving.toString()])
        after.put("archived_at", stamp)
        if (archiving) {
            db.query("delete from otp_codes where phone = $1", [jsonText(worker, "phone")])
            db.query("update live_session_workers set released_at = now(), released_by = 'worker.archive' where worker_id = $1::int " +
                "and released_at is null", [id.toString()])
        }
    }
    jsonOf([("before", redactWorker(before)), ("after", redactWorker(after))])
}

func openWorksSql(workerCondition: String): String {
    "select coalesce(jsonb_agg(jsonb_build_object('workId', w.id, 'workBusinessId', w.work_id, 'workerId', w.assigned_worker_id, " +
        "'title', coalesce(nullif(w.service_type, ''), nullif(w.description, ''), 'Работа'), 'description', nullif(w.description, ''), " +
        "'status', ${WORK_STATUS_TO_ENTRY}, 'laborPrice', w.cost, 'repair', jsonb_build_object('reservationId', r.id, " +
        "'ref', '#' || r.id, 'status', r.status, 'sessionId', (select s.id from live_sessions s where s.reservation_id = r.id " +
        "and s.status = 'active' order by s.id desc limit 1)), 'scheduledAt', ${appointmentSql()}, " +
        "'customer', jsonb_build_object('id', r.client_id, 'name', nullif(r.client_name, ''), 'phone', nullif(r.client_phone, '')), " +
        "'vehicle', jsonb_build_object('label', nullif(concat_ws(' ', r.client_car_make, r.client_car_model, r.client_car_year), ''), " +
        "'plate', nullif(r.client_car_license_plate, ''), 'vin', nullif(r.client_car_vin, ''))) " +
        "order by (w.status = 'in-progress') desc, r.date asc nulls last, w.id), '[]')::text " +
        "from reservation_repair_works w join reservations r on r.id = w.reservation_id where ${workerCondition} " +
        "and w.status <> 'completed' and r.status in ${OPEN_VISIT_STATUSES}"
}

func monthStartSql(): String {
    "(date_trunc('month', now() at time zone ${tzLiteral()}) at time zone ${tzLiteral()})"
}

public func listWorkers(db: Db, status: String, q: String): JsonObject {
    let params = SqlParams([])
    let clauses = ArrayList<String>()
    match (status) {
        case "active" => clauses.add("w.archived_at is null")
        case "archived" => clauses.add("w.archived_at is not null")
        case _ => ()
    }
    if (q != "") {
        let like = params.bind("%${q}%")
        let digits = digitsOf(q)
        clauses.add("(w.name ilike ${like} or w.speciality ilike ${like} or coalesce(w.email, '') ilike ${like}" +
            if (digits.size >= MIN_WORKER_PHONE_DIGITS) {
                " or regexp_replace(w.phone, '[^0-9]', '', 'g') like ${params.bind("%${digits}%")})"
            } else { ")" })
    }
    let month = "l.status = 'completed' and l.complete_date >= ${monthStartSql()} and l.complete_date < ${monthStartSql()} " +
        "+ interval '1 month'"
    let list = db.json("select coalesce(jsonb_agg(jsonb_build_object('id', w.id, 'businessId', w.worker_id, 'name', w.name, " +
        "'phone', nullif(w.phone, ''), 'email', w.email, 'speciality', nullif(w.speciality, ''), 'notes', w.notes, " +
        "'archivedAt', w.archived_at, 'iin', w.iin, 'accountStatus', w.account_status, 'invitedAt', w.invited_at, " +
        "'inviteSentAt', w.invite_sent_at, 'activatedAt', w.activated_at, 'account', case when a.id is not null then " +
        "jsonb_build_object('id', a.id, 'name', a.name, 'phone', a.phone) end, " +
        "'completedThisMonth', (select count(*) from worker_current_month_works l where l.worker_id = w.id and ${month}), " +
        "'accruedThisMonth', (select coalesce(sum(l.labor_cost), 0) from worker_current_month_works l where l.worker_id = w.id " +
        "and ${month}), 'totalEarned', w.total_earned, 'totalPaid', w.total_paid, " +
        "'entries', (select count(*) from worker_work_entries e where e.worker_id = w.id and e.voided_at is null), " +
        "'lastActivity', greatest((select max(greatest(e.created_at, e.updated_at)) from worker_work_entries e " +
        "where e.worker_id = w.id and e.voided_at is null), (select max(l.complete_date) from worker_current_month_works l " +
        "where l.worker_id = w.id and l.status = 'completed')), 'createdAt', w.created_at) " +
        "order by (w.archived_at is null) desc, w.name, w.id), '[]')::text from workers w left join users a on a.id = w.user_id " +
        whereOf(clauses), params.array())
    let works = jsonObjects(db.json(openWorksSql("w.assigned_worker_id is not null"), []))
    let workers = JsonArray()
    for (raw in jsonObjects(list)) {
        let id = integer(raw, "id") ?? 0
        let own = works |> filter { work: JsonObject => integer(work, "workerId") == Some(id) } |> collectArray
        let running = own |> filter { work: JsonObject => jsonText(work, "status") == "in_progress" } |> collectArray
        let worker = without(raw, ["iin"])
        let iin = jsonText(raw, "iin")
        worker.put("iinMasked", jsonOrNull(maskIin(iin)))
        worker.put("hasIin", JsonBool(iin != ""))
        worker.put("current", if (!running.isEmpty()) { running[0] } else if (!own.isEmpty()) { own[0] } else { JsonNull() })
        worker.put("openWorks", JsonInt(own.size))
        worker.put("inProgress", JsonInt(running.size))
        workers.add(worker)
    }
    let summary = db.json("select jsonb_build_object('active', (select count(*) from workers where archived_at is null), " +
        "'archived', (select count(*) from workers where archived_at is not null), 'inProgress', (select count(*) " +
        "from reservation_repair_works w join reservations r on r.id = w.reservation_id where w.status = 'in-progress' " +
        "and w.assigned_worker_id is not null and r.status in ${OPEN_VISIT_STATUSES}), 'completedThisMonth', (select count(*) " +
        "from worker_current_month_works l where ${month}), 'accruedThisMonth', (select coalesce(sum(l.labor_cost), 0) " +
        "from worker_current_month_works l where ${month}), 'period', jsonb_build_object('from', to_char(${monthStartSql()} " +
        "at time zone ${tzLiteral()}, 'YYYY-MM-DD'), 'to', to_char((${monthStartSql()} + interval '1 month') at time zone " +
        "${tzLiteral()} - interval '1 day', 'YYYY-MM-DD')))::text", [])
    jsonOf([("workers", workers), ("summary", summary), ("filters", jsonOf([("status", JsonString(status)), ("q", JsonString(q))]))])
}

public func listAssignableWorks(db: Db, q: String): JsonValue {
    let text = q.trimAscii()
    db.json("select coalesce(jsonb_agg(x.json order by x.rank, x.date nulls last, x.id), '[]')::text from (" +
        "select case when r.status = 'in-progress' then 0 else 1 end as rank, r.date, w.id, jsonb_build_object('workId', w.id, " +
        "'title', coalesce(nullif(w.service_type, ''), nullif(w.description, ''), 'Работа'), 'description', nullif(w.description, ''), " +
        "'status', ${WORK_STATUS_TO_ENTRY}, 'laborPrice', w.cost, 'assignee', case when aw.id is not null then " +
        "jsonb_build_object('id', aw.id, 'name', aw.name) end, 'repair', jsonb_build_object('reservationId', r.id, " +
        "'ref', '#' || r.id, 'status', r.status), 'scheduledAt', ${appointmentSql()}, 'customer', jsonb_build_object(" +
        "'name', nullif(r.client_name, ''), 'phone', nullif(r.client_phone, '')), 'vehicle', jsonb_build_object('label', " +
        "nullif(concat_ws(' ', r.client_car_make, r.client_car_model, r.client_car_year), ''), 'plate', " +
        "nullif(r.client_car_license_plate, ''), 'vin', nullif(r.client_car_vin, ''))) as json " +
        "from reservation_repair_works w join reservations r on r.id = w.reservation_id left join workers aw " +
        "on aw.id = w.assigned_worker_id where w.status <> 'completed' and r.status in ${OPEN_VISIT_STATUSES} and ($1 = '' or " +
        "concat_ws(' ', '#' || r.id, w.service_type, w.description, r.client_name, r.client_phone, r.client_car_make, " +
        "r.client_car_model, r.client_car_license_plate, r.client_car_vin) ilike '%' || $1 || '%') " +
        "order by 1, r.date nulls last, w.id limit ${MAX_ASSIGNABLE}) x", [text])
}

public func assignWorkToWorker(db: Db, workerId: Int64, workId: Int64, actor: String, submissionKey: String, note: ?String): JsonObject {
    let worker = lockedWorker(db, workerId)
    if (!(worker.get("archived_at").getOrThrow() is JsonNull)) {
        throw workspaceError(409, "archived", "Мастер в архиве — назначить работу нельзя")
    }
    let work = match (db.json("select jsonb_build_object('id', w.id, 'reservationId', w.reservation_id, 'status', w.status, " +
        "'visitStatus', r.status, 'assigned', w.assigned_worker_id, 'assignedName', aw.name, 'title', " +
        "coalesce(nullif(w.service_type, ''), nullif(w.description, ''), 'Работа'))::text from reservation_repair_works w " +
        "join reservations r on r.id = w.reservation_id left join workers aw on aw.id = w.assigned_worker_id " +
        "where w.id = $1::int for update of w", [workId.toString()])) {
        case found: JsonObject => found
        case _ => throw workspaceError(404, "not_found", "Работа не найдена")
    }
    if (jsonText(work, "status") == "completed") {
        throw workspaceError(409, "completed", "Работа уже завершена")
    }
    if (jsonText(work, "visitStatus") != "scheduled" && jsonText(work, "visitStatus") != "in-progress") {
        throw workspaceError(409, "closed", "Ремонт закрыт или отменён")
    }
    if (integer(work, "assigned") == Some(workerId)) {
        throw workspaceError(409, "already_assigned", "Работа уже назначена этому мастеру")
    }
    let reservation = integer(work, "reservationId").getOrThrow()
    db.query("update reservation_repair_works set assigned_worker_id = $2::int where id = $1::int",
        [workId.toString(), workerId.toString()])
    let entry = db.query("insert into worker_work_entries (worker_id, reservation_id, reservation_work_id, work_date, description, " +
        "status, notes, source, submission_key, created_by) values ($1::int, $2::int, $3::int, (now() at time zone " +
        "${tzLiteral()})::date, $4, 'assigned', $5, 'assignment', $6, $7) returning id::text", [workerId.toString(),
        reservation.toString(), workId.toString(), jsonText(work, "title"), note, submissionKey, actor])
    db.query("insert into live_session_workers (session_id, worker_id, assigned_by) select s.id, $2::int, $3 " +
        "from live_sessions s where s.reservation_id = $1::int and s.status = 'active' and s.assigned_worker_id is distinct from " +
        "$2::int on conflict (session_id, worker_id) where released_at is null do nothing",
        [reservation.toString(), workerId.toString(), actor])
    jsonOf([("workId", JsonInt(workId)), ("reservationId", JsonInt(reservation)), ("workerId", JsonInt(workerId)),
        ("previous", match (integer(work, "assigned")) {
            case Some(id) => jsonOf([("id", JsonInt(id)), ("name", work.get("assignedName") ?? JsonNull())])
            case None => JsonNull()
        }), ("entryId", JsonInt(Int64.parse(entry[0].getOrThrow())))])
}

func isClockTime(text: String): Bool {
    let runes = text.toRuneArray()
    if (runes.size != 5 || runes[2] != r':' || !([0, 1, 3, 4] |> all { i: Int64 => runes[i].isAsciiNumber() })) {
        return false
    }
    let hours = Int64.parse(text[0..2])
    let minutes = Int64.parse(text[3..5])
    hours < 24 && minutes < 60
}

func optionalText(input: JsonObject, field: String): ?String {
    let text = jsonScalar(input.get(field)).trimAscii()
    if (text == "") { None } else { text }
}

public func parseEntryInput(db: Db, input: JsonObject, partial!: Bool = false): JsonObject {
    let has = { field: String => !partial || input.get(field).isSome() }
    let out = JsonObject()
    if (has("workDate")) {
        let date = jsonScalar(input.get("workDate"))
        if (!isIsoDate(date) || db.query("select ($1::date <= (now() at time zone ${tzLiteral()})::date and $1::date >= " +
            "(now() at time zone ${tzLiteral()})::date - ${MAX_RANGE_DAYS * 3})::text", [date])[0] != Some("true")) {
            throw workerError("Укажите дату (не в будущем)", field: "workDate")
        }
        out.put("workDate", JsonString(date))
    }
    if (has("reservationWorkId")) {
        let raw = jsonScalar(input.get("reservationWorkId"))
        out.put("reservationWorkId", if (raw == "") { JsonNull() } else {
            JsonInt(positiveId(raw) ?? throw workerError("Некорректная работа", field: "reservationWorkId"))
        })
    }
    if (has("description")) {
        out.put("description", jsonOrNull(cleanText(input.get("description"), MAX_ENTRY_TEXT, "Работа",
            required: !partial || input.get("description").isSome(), minLength: MIN_NAME)))
    }
    if (has("status")) {
        let status = jsonScalar(input.get("status"))
        if (!ENTRY_STATUSES.contains(status)) {
            throw workerError("Укажите статус", field: "status")
        }
        out.put("status", JsonString(status))
    }
    for (field in ["startTime", "endTime"] where has(field)) {
        let value = optionalText(input, field)
        if (let Some(time) <- value) {
            if (!isClockTime(time)) {
                throw workerError("Время в формате ЧЧ:ММ", field: field)
            }
        }
        out.put(field, jsonOrNull(value))
    }
    if (has("durationMinutes")) {
        out.put("durationMinutes", match (optionalText(input, "durationMinutes")) {
            case Some(text) => match (Int64.tryParse(text)) {
                case Some(minutes) where minutes >= 0 && minutes <= MAX_ENTRY_MINUTES => JsonInt(minutes)
                case _ => throw workerError("Длительность: от 0 до 1440 минут", field: "durationMinutes")
            }
            case None => JsonNull()
        })
    }
    if (has("quantity")) {
        out.put("quantity", match (optionalText(input, "quantity")) {
            case Some(text) => match (Float64.tryParse(text.replace(",", "."))) {
                case Some(quantity) where quantity > 0.0 && quantity <= MAX_ENTRY_QUANTITY => JsonFloat(quantity)
                case _ => throw workerError("Количество должно быть больше нуля", field: "quantity")
            }
            case None => JsonNull()
        })
    }
    if (has("unit")) {
        out.put("unit", jsonOrNull(cleanText(input.get("unit"), MAX_UNIT, "Ед.")))
    }
    if (has("notes")) {
        out.put("notes", jsonOrNull(cleanNote(input.get("notes"))))
    }
    out
}

func entryParams(entry: JsonObject): Array<?String> {
    let text = { field: String =>
        match (entry.get(field)) {
            case Some(v: JsonNull) => None<String>
            case Some(v) => Some(jsonScalar(Some(v)))
            case None => None<String>
        }
    }
    [text("workDate"), text("startTime"), text("endTime"), text("durationMinutes"), text("description"), text("status"),
        text("quantity"), text("unit"), text("notes"), text("reservationWorkId")]
}

let ENTRY_SPAN = "case when $2::text is not null then ($1::date + $2::time) at time zone ${tzLiteral()} end"
let ENTRY_END = "case when $3::text is not null then ($1::date + $3::time) at time zone ${tzLiteral()} end"

func checkSpan(db: Db, params: Array<?String>): Unit {
    if (params[1].isSome() && params[2].isSome() && params[2].getOrThrow() < params[1].getOrThrow()) {
        throw workerError("Окончание раньше начала", field: "endTime")
    }
}

public func createJournalEntry(db: Db, workerId: Int64, input: JsonObject, actor: String, submissionKey: String): JsonObject {
    let worker = lockedWorker(db, workerId)
    if (!(worker.get("archived_at").getOrThrow() is JsonNull)) {
        throw workspaceError(409, "archived", "Мастер в архиве — новые записи не добавляются")
    }
    let params = entryParams(input)
    checkSpan(db, params)
    let work = match (params[9]) {
        case Some(id) => match (db.json("select jsonb_build_object('reservationId', reservation_id, 'title', " +
            "coalesce(nullif(service_type, ''), description))::text from reservation_repair_works where id = $1::int", [id])) {
            case found: JsonObject => found
            case _ => throw workspaceError(404, "not_found", "Работа не найдена", details: jsonOf([("field", JsonString("reservationWorkId"))]))
        }
        case None => JsonObject()
    }
    let description = params[4] ?? jsonText(work, "title").emptyToNone() ??
        throw workerError("Опишите работу", field: "description")
    let id = db.query("insert into worker_work_entries (worker_id, reservation_id, reservation_work_id, work_date, started_at, " +
        "ended_at, duration_minutes, description, status, quantity, unit, notes, source, submission_key, created_by) " +
        "values ($11::int, $12::int, $10::int, $1::date, ${ENTRY_SPAN}, ${ENTRY_END}, coalesce($4::int, " +
        "case when $2::text is not null and $3::text is not null then (extract(epoch from ($3::time - $2::time)) / 60)::int end), $5, $6, " +
        "$7::numeric, $8, $9, 'manual', $13, $14) returning id::text", [params[0], params[1], params[2], params[3], description,
        params[5], params[6], params[7], params[8], params[9], workerId.toString(),
        integer(work, "reservationId").map { r: Int64 => r.toString() }, submissionKey, actor])
    jsonOf([("entryId", JsonInt(Int64.parse(id[0].getOrThrow()))), ("after", input)])
}

let ENTRY_COMPARABLE = "jsonb_build_object('work_date', work_date::text, 'started_at', to_char(started_at at time zone " +
    "${tzLiteral()}, 'HH24:MI'), 'ended_at', to_char(ended_at at time zone ${tzLiteral()}, 'HH24:MI'), " +
    "'duration_minutes', duration_minutes, 'description', description, 'status', status, 'quantity', quantity, 'unit', unit, " +
    "'notes', notes, 'reservation_work_id', reservation_work_id, 'reservation_id', reservation_id)"

public func updateJournalEntry(db: Db, workerId: Int64, entryId: Int64, patch: JsonObject, voidReason: ?String,
    actor: String): JsonObject {
    let current = match (db.json("select jsonb_build_object('voided', voided_at is not null, 'fields', ${ENTRY_COMPARABLE})::text " +
        "from worker_work_entries where id = $1::int and worker_id = $2::int for update", [entryId.toString(), workerId.toString()])) {
        case found: JsonObject => found
        case _ => throw workspaceError(404, "not_found", "Запись не найдена")
    }
    if (jsonTruthy(current.get("voided"))) {
        throw workspaceError(409, "voided", "Запись аннулирована и не редактируется")
    }
    if (let Some(raw) <- voidReason) {
        let reason = cleanText(JsonString(raw), MAX_VOID_REASON, "Причина", required: true, minLength: MIN_VOID_REASON).getOrThrow()
        db.query("update worker_work_entries set voided_at = now(), void_reason = $2, updated_by = $3, updated_at = now() " +
            "where id = $1::int", [entryId.toString(), reason, actor])
        return jsonOf([("entryId", JsonInt(entryId)), ("before", jsonOf([("voided", JsonBool(false))])),
            ("after", jsonOf([("voided", JsonBool(true)), ("reason", JsonString(reason))]))])
    }
    let fields = objectAt(current.get("fields"))
    let pick = { patchField: String, column: String =>
        match (patch.get(patchField)) {
            case Some(v: JsonNull) => None<String>
            case Some(v) => Some(jsonScalar(Some(v)))
            case None => match (fields.get(column)) {
                case Some(v) where !(v is JsonNull) => Some(jsonScalar(Some(v)))
                case _ => None<String>
            }
        }
    }
    let timesChanged = patch.get("startTime").isSome() || patch.get("endTime").isSome()
    let params: Array<?String> = [pick("workDate", "work_date"), pick("startTime", "started_at"), pick("endTime", "ended_at"),
        if (patch.get("durationMinutes").isSome()) { pick("durationMinutes", "duration_minutes") } else if (timesChanged) {
            None } else { pick("durationMinutes", "duration_minutes") },
        pick("description", "description"), pick("status", "status"), pick("quantity", "quantity"), pick("unit", "unit"),
        pick("notes", "notes"), pick("reservationWorkId", "reservation_work_id")]
    checkSpan(db, params)
    let reservation = if (patch.get("reservationWorkId").isSome()) {
        match (params[9]) {
            case Some(id) => match (db.query("select reservation_id::text from reservation_repair_works where id = $1::int", [id])) {
                case found where !found.isEmpty() => found[0]
                case _ => throw workspaceError(404, "not_found", "Работа не найдена")
            }
            case None => None<String>
        }
    } else {
        pick("reservationId", "reservation_id")
    }
    let proposed = db.json("select ${ENTRY_COMPARABLE}::text from (select $1::date as work_date, ${ENTRY_SPAN} as started_at, " +
        "${ENTRY_END} as ended_at, coalesce($4::int, case when $2::text is not null and $3::text is not null then " +
        "(extract(epoch from ($3::time - $2::time)) / 60)::int end) as duration_minutes, $5::text as description, " +
        "$6::text as status, $7::numeric as quantity, $8::text as unit, $9::text as notes, $10::int as reservation_work_id, " +
        "$11::int as reservation_id) e", params.concat([reservation])).asObject()
    let before = JsonObject()
    let after = JsonObject()
    for ((field, value) in proposed.getFields()) {
        let old = fields.get(field) ?? JsonNull()
        if (old.toString() != value.toString()) {
            before.put(field, old)
            after.put(field, value)
        }
    }
    if (after.size() == 0) {
        throw workspaceError(400, "unchanged", "Изменений нет")
    }
    db.query("update worker_work_entries set work_date = $1::date, started_at = ${ENTRY_SPAN}, ended_at = ${ENTRY_END}, " +
        "duration_minutes = coalesce($4::int, case when $2::text is not null and $3::text is not null then " +
        "(extract(epoch from ($3::time - $2::time)) / 60)::int end), description = $5, status = $6, quantity = $7::numeric, " +
        "unit = $8, notes = $9, reservation_work_id = $10::int, reservation_id = $11::int, updated_by = $13, updated_at = now() " +
        "where id = $12::int", params.concat([reservation, entryId.toString(), actor]))
    jsonOf([("entryId", JsonInt(entryId)), ("before", before), ("after", after)])
}

public func recordWorkerPayment(db: Db, workerId: Int64, input: JsonObject): JsonObject {
    let amount = Float64.tryParse(jsonScalar(input.get("amount")).replace(" ", "").replace(",", ".")) ?? 0.0
    if (amount <= 0.0 || amount > MAX_WORKER_PAYMENT) {
        throw workerError("Сумма должна быть больше нуля", field: "amount")
    }
    let date = jsonScalar(input.get("date"))
    if (!isIsoDate(date) || db.query("select ($1::date <= (now() at time zone ${tzLiteral()})::date)::text", [date])[0] !=
        Some("true")) {
        throw workerError("Укажите дату выплаты (не в будущем)", field: "date")
    }
    let description = cleanText(input.get("description"), MAX_VOID_REASON, "Комментарий") ?? ""
    let worker = lockedWorker(db, workerId, lock: true)
    let rounded = amountText(Int64(amount * CENTS + 0.5))
    let paymentId = db.query("insert into worker_payments (worker_id, payment_id, amount, date, description) values ($1::int, " +
        "'pay-' || gen_random_uuid(), $2::numeric, ($3::date + time '12:00') at time zone ${tzLiteral()}, $4) returning payment_id",
        [workerId.toString(), rounded, date, description])[0].getOrThrow()
    db.query("update workers set total_paid = total_paid + $2::numeric, updated_at = now() where id = $1::int",
        [workerId.toString(), rounded])
    jsonOf([("paymentId", JsonString(paymentId)), ("amount", JsonFloat(Float64.parse(rounded))), ("date", JsonString(date)),
        ("totalPaidBefore", worker.get("total_paid") ?? JsonNull())])
}

public struct JournalFilters {
    public JournalFilters(public let from: String, public let to: String, public let status: String, public let q: String,
        public let today: String) {}
}

public func parseJournalFilters(db: Db, request: Request): JournalFilters {
    let raw = { name: String =>
        let value = request.query(name) ?? ""
        if (isIsoDate(value)) { value } else { "" }
    }
    let row = db.json("with t as (select coalesce(nullif($2, '')::date, (now() at time zone ${tzLiteral()})::date) as to_day), " +
        "d as (select least(coalesce(nullif($1, '')::date, to_day - 6), to_day) as lo, greatest(coalesce(nullif($1, '')::date, " +
        "to_day - 6), to_day) as hi from t) select jsonb_build_object('today', (now() at time zone ${tzLiteral()})::date::text, " +
        "'from', greatest(lo, hi - ${MAX_RANGE_DAYS})::text, 'to', hi::text)::text from d", [raw("from"), raw("to")]).asObject()
    JournalFilters(jsonText(row, "from"), jsonText(row, "to"), choice(request.query("status"), JOURNAL_STATUSES),
        clippedQuery(request, "q", MAX_FILTER_TEXT), jsonText(row, "today"))
}

let JOURNAL_SQL = "with bounds as (select ($2::date)::timestamp at time zone ${tzLiteral()} as day_start, " +
    "($3::date + 1)::timestamp at time zone ${tzLiteral()} as day_end) select jsonb_build_object(" +
    "'completions', coalesce((select jsonb_agg(jsonb_build_object('id', 'l:' || l.id, 'kind', 'completion', " +
    "'day', (l.complete_date at time zone ${tzLiteral()})::date::text, 'at', l.complete_date, 'startTime', null, 'endTime', null, " +
    "'durationMinutes', null, 'repair', case when r.id is not null then jsonb_build_object('reservationId', r.id, 'ref', '#' || r.id, " +
    "'sessionId', (select s.id from live_sessions s where s.reservation_id = r.id order by s.id desc limit 1)) end, " +
    "'vehicle', jsonb_build_object('label', nullif(concat_ws(' ', r.client_car_make, r.client_car_model, r.client_car_year), ''), " +
    "'plate', r.client_car_license_plate, 'vin', r.client_car_vin), 'customer', jsonb_build_object('name', r.client_name, " +
    "'phone', r.client_phone), 'work', coalesce(nullif(w.service_type, ''), l.title, 'Работа'), 'description', " +
    "coalesce(nullif(w.description, ''), nullif(l.notes, '')), 'status', 'completed', 'quantity', null, 'unit', null, " +
    "'laborPrice', w.cost, 'accrual', l.labor_cost, 'notes', null, 'taskKey', case when w.id is not null then 'w:' || w.id " +
    "else 'l:' || l.id end, 'legacy', w.id is null, 'editable', false)) from worker_current_month_works l cross join bounds b " +
    "left join lateral (select x.* from reservation_repair_works x where x.work_id = l.work_id order by x.id limit 1) w on true " +
    "left join reservations r on r.id = w.reservation_id where l.worker_id = $1::int and l.status = 'completed' " +
    "and l.complete_date >= b.day_start and l.complete_date < b.day_end), '[]'), " +
    "'entries', coalesce((select jsonb_agg(jsonb_build_object('id', 'e:' || e.id, 'entryId', e.id, 'kind', 'entry', " +
    "'source', e.source, 'day', e.work_date::text, 'at', e.started_at, 'recordedAt', e.created_at, " +
    "'startTime', to_char(e.started_at at time zone ${tzLiteral()}, 'HH24:MI'), 'endTime', to_char(e.ended_at at time zone " +
    "${tzLiteral()}, 'HH24:MI'), 'durationMinutes', e.duration_minutes, 'repair', case when r.id is not null then " +
    "jsonb_build_object('reservationId', r.id, 'ref', '#' || r.id) end, 'reservationWorkId', e.reservation_work_id, " +
    "'vehicle', jsonb_build_object('label', nullif(concat_ws(' ', r.client_car_make, r.client_car_model, r.client_car_year), ''), " +
    "'plate', r.client_car_license_plate, 'vin', r.client_car_vin), 'customer', jsonb_build_object('name', r.client_name, " +
    "'phone', r.client_phone), 'work', e.description, 'description', case when w.description is distinct from e.description " +
    "then w.description end, 'status', e.status, 'quantity', e.quantity, 'unit', e.unit, 'laborPrice', null, 'accrual', null, " +
    "'notes', e.notes, 'taskKey', case when e.reservation_work_id is not null then 'w:' || e.reservation_work_id else " +
    "'e:' || e.id end, 'createdBy', e.created_by, 'updatedBy', e.updated_by, 'updatedAt', e.updated_at, " +
    "'voided', e.voided_at is not null, 'voidReason', e.void_reason, 'editable', e.voided_at is null)) " +
    "from worker_work_entries e left join reservation_repair_works w on w.id = e.reservation_work_id " +
    "left join reservations r on r.id = coalesce(e.reservation_id, w.reservation_id) where e.worker_id = $1::int " +
    "and e.work_date >= $2::date and e.work_date <= $3::date), '[]'), " +
    "'events', coalesce((select jsonb_agg(jsonb_build_object('id', 'a:' || ev.id, 'kind', 'event', 'day', " +
    "(ev.created_at at time zone ${tzLiteral()})::date::text, 'at', ev.created_at, 'startTime', to_char(ev.created_at at time zone " +
    "${tzLiteral()}, 'HH24:MI'), 'endTime', null, 'durationMinutes', null, 'repair', jsonb_build_object('reservationId', r.id, " +
    "'ref', coalesce('#' || r.id, 'С-' || ls.id), 'sessionId', ls.id), 'vehicle', jsonb_build_object('label', " +
    "nullif(concat_ws(' ', coalesce(r.client_car_make, c.make), coalesce(r.client_car_model, c.model), " +
    "coalesce(r.client_car_year, c.year)), ''), 'plate', coalesce(r.client_car_license_plate, c.license_plate), " +
    "'vin', coalesce(r.client_car_vin, c.vin)), 'customer', jsonb_build_object('name', coalesce(r.client_name, su.name), " +
    "'phone', coalesce(r.client_phone, su.phone)), 'work', 'Назначен на визит', 'description', null, 'status', 'assigned', " +
    "'quantity', null, 'unit', null, 'laborPrice', null, 'accrual', null, 'notes', null, 'taskKey', 's:' || ls.id, " +
    "'editable', false)) from session_events ev join live_sessions ls on ls.id = ev.session_id " +
    "left join reservations r on r.id = ls.reservation_id left join cars c on c.id = ls.car_id left join users su " +
    "on su.id = ls.user_id cross join bounds b where ev.type = 'worker_assigned' and ev.payload->>'workerId' = $1::text " +
    "and ev.created_at >= b.day_start and ev.created_at < b.day_end), '[]'), " +
    "'payments', coalesce((select jsonb_agg(jsonb_build_object('id', p.payment_id, 'day', (p.date at time zone " +
    "${tzLiteral()})::date::text, 'amount', p.amount, 'description', nullif(p.description, '')) order by p.date desc) " +
    "from worker_payments p, bounds b where p.worker_id = $1::int and p.date >= b.day_start and p.date < b.day_end), '[]'), " +
    "'undated', coalesce((select jsonb_agg(u.json) from (select jsonb_build_object('kind', 'ledger', 'id', l.id, 'title', " +
    "coalesce(nullif(l.title, ''), 'Работа'), 'status', l.status, 'amount', l.labor_cost, 'reservationId', null) as json, " +
    "l.id from worker_current_month_works l where l.worker_id = $1::int and (l.complete_date is null or " +
    "l.status <> 'completed') union all select jsonb_build_object('kind', 'work', 'id', w.id, 'title', " +
    "coalesce(nullif(w.service_type, ''), w.description, 'Работа'), 'status', w.status, 'amount', w.cost, 'reservationId', " +
    "w.reservation_id), w.id from reservation_repair_works w where w.assigned_worker_id = $1::int and w.status = 'completed' " +
    "and not exists (select 1 from worker_current_month_works l where l.worker_id = $1::int and l.work_id = w.work_id) " +
    "order by 2 desc limit 200) u), '[]'))::text"

func journalMatches(item: JsonObject, filters: JournalFilters): Bool {
    if (filters.status != "all" && jsonText(item, "status") != filters.status) {
        return false
    }
    if (filters.q == "") {
        return true
    }
    let repair = objectAt(item.get("repair"))
    let vehicle = objectAt(item.get("vehicle"))
    let customer = objectAt(item.get("customer"))
    let hay = joined([jsonText(repair, "ref"), jsonText(item, "work"), jsonText(item, "description"), jsonText(item, "notes"),
        jsonText(customer, "name"), jsonText(vehicle, "label"), jsonText(vehicle, "plate"), jsonText(vehicle, "vin")],
        delimiter: " ").toLower()
    if (hay.contains(filters.q.toLower())) {
        return true
    }
    let digits = digitsOf(filters.q)
    digits.size >= MIN_PHONE_SEARCH_DIGITS && digitsOf(jsonText(customer, "phone")).contains(digits)
}

func journalTotals(items: Array<JsonObject>): JsonObject {
    let timed = items |> filter { item: JsonObject => integer(item, "durationMinutes").isSome() } |> collectArray
    let completions = items |> filter { item: JsonObject => jsonText(item, "kind") == "completion" } |> collectArray
    let sumOf = { list: Array<JsonObject>, field: String => list |> fold(0.0) { total: Float64, item: JsonObject =>
        total + number(item, field) } }
    jsonOf([("records", JsonInt(items.size)),
        ("minutes", if (timed.isEmpty()) { JsonNull() } else { JsonInt(timed |> fold(0) { total: Int64, item: JsonObject =>
            total + (integer(item, "durationMinutes") ?? 0) }) }),
        ("laborValue", if (completions.isEmpty()) { JsonNull() } else { JsonFloat(sumOf(completions, "laborPrice")) }),
        ("accrued", if (completions.isEmpty()) { JsonNull() } else { JsonFloat(sumOf(completions, "accrual")) }),
        ("unpricedCompletions", JsonInt(completions |> filter { item: JsonObject =>
            item.get("laborPrice").map { v: JsonValue => v is JsonNull } ?? true } |> count))])
}

func sortInstant(item: JsonObject): String {
    let at = instantText(item.get("at"))
    if (at != "") { at } else { instantText(item.get("recordedAt")) }
}

public func workerJournal(db: Db, workerId: Int64, filters: JournalFilters): ?JsonObject {
    let worker = match (db.json("select jsonb_build_object('id', w.id, 'businessId', w.worker_id, 'name', w.name, " +
        "'speciality', nullif(w.speciality, ''), 'phone', nullif(w.phone, ''), 'email', w.email, 'archivedAt', w.archived_at, " +
        "'iin', w.iin, 'accountStatus', w.account_status, 'account', case when a.id is not null then jsonb_build_object('id', a.id, " +
        "'name', a.name) end, 'totalEarned', w.total_earned, 'totalPaid', w.total_paid)::text from workers w " +
        "left join users a on a.id = w.user_id where w.id = $1::int", [workerId.toString()])) {
        case found: JsonObject => found
        case _ => return None
    }
    let raw = db.json(JOURNAL_SQL, [workerId.toString(), filters.from, filters.to]).asObject()
    let items = ArrayList<JsonObject>()
    for (bucket in ["completions", "entries", "events"]) {
        for (item in jsonObjects(raw.get(bucket)) where journalMatches(item, filters)) {
            items.add(item)
        }
    }
    sort(items, by: { a: JsonObject, b: JsonObject =>
        let left = jsonText(a, "day")
        let right = jsonText(b, "day")
        if (left != right) { right.compare(left) } else { sortInstant(b).compare(sortInstant(a)) }
    }, stable: true)
    let days = JsonArray()
    var index = 0
    while (index < items.size) {
        let day = jsonText(items[index], "day")
        let group = ArrayList<JsonObject>()
        while (index < items.size && jsonText(items[index], "day") == day) {
            group.add(items[index])
            index += 1
        }
        let list = JsonArray()
        for (item in group) {
            list.add(item)
        }
        days.add(jsonOf([("date", JsonString(day)), ("items", list), ("subtotal", journalTotals(group |> filter { item: JsonObject =>
            !jsonTruthy(item.get("voided")) } |> collectArray))]))
    }
    let counted = items |> filter { item: JsonObject => !jsonTruthy(item.get("voided")) } |> collectArray
    let completedTasks = HashSet<String>(counted |> filter { item: JsonObject => jsonText(item, "status") == "completed" &&
        jsonText(item, "kind") != "event" } |> map { item: JsonObject => jsonText(item, "taskKey") } |> collectArray)
    let current = jsonObjects(db.json(openWorksSql("w.assigned_worker_id = $1::int"), [workerId.toString()])).toArray()
    let payments = jsonObjects(raw.get("payments"))
    let summary = journalTotals(counted)
    summary.put("completedTasks", JsonInt(completedTasks.size))
    summary.put("inProgressNow", JsonInt(current |> filter { work: JsonObject => jsonText(work, "status") == "in_progress" } |> count))
    summary.put("assignedNow", JsonInt(current.size))
    summary.put("paid", if (payments.isEmpty()) { JsonNull() } else {
        JsonFloat(payments |> fold(0.0) { total: Float64, p: JsonObject => total + number(p, "amount") }) })
    let profile = without(worker, ["iin"])
    profile.put("iinMasked", jsonOrNull(maskIin(jsonText(worker, "iin"))))
    let currentJson = JsonArray()
    for (work in current) {
        currentJson.add(work)
    }
    jsonOf([("worker", profile), ("filters", jsonOf([("from", JsonString(filters.from)), ("to", JsonString(filters.to)),
        ("status", JsonString(filters.status)), ("q", JsonString(filters.q)), ("today", JsonString(filters.today))])),
        ("summary", summary), ("days", days), ("current", currentJson), ("payments", raw.get("payments").getOrThrow()),
        ("undated", raw.get("undated").getOrThrow()), ("rules", ACCRUAL_RULES)])
}

let JOURNAL_CSV_HEADER = ["Дата", "Время", "Заказ-наряд", "Автомобиль", "Госномер", "VIN", "Клиент", "Телефон", "Работа", "Статус",
    "Кол-во", "Ед.", "Длительность, мин", "Стоимость работ, ₸", "Начислено мастеру, ₸", "Примечание"]

public func journalCsv(journal: JsonObject): String {
    let rows = ArrayList<Array<String>>()
    for (day in jsonObjects(journal.get("days"))) {
        let date = jsonText(day, "date")
        for (item in jsonObjects(day.get("items"))) {
            let vehicle = objectAt(item.get("vehicle"))
            let customer = objectAt(item.get("customer"))
            rows.add([date, joined([jsonText(item, "startTime"), jsonText(item, "endTime")], delimiter: "–"),
                jsonText(objectAt(item.get("repair")), "ref"), jsonText(vehicle, "label"), jsonText(vehicle, "plate"),
                jsonText(vehicle, "vin"), jsonText(customer, "name"), jsonText(customer, "phone"), jsonText(item, "work"),
                "${ENTRY_STATUS_RU.get(jsonText(item, "status")) ?? jsonText(item, "status")}" +
                    if (jsonTruthy(item.get("voided"))) { " (аннулировано)" } else { "" },
                jsonScalar(item.get("quantity")), jsonText(item, "unit"), jsonScalar(item.get("durationMinutes")),
                jsonScalar(item.get("laborPrice")), jsonScalar(item.get("accrual")),
                joined([jsonText(item, "description"), jsonText(item, "notes"),
                    if (jsonTruthy(item.get("legacy"))) { "работа не найдена в ремонтах" } else { "" }])])
        }
        let subtotal = objectAt(day.get("subtotal"))
        rows.add([date, "Итого за день", "", "", "", "", "", "", "${jsonScalar(subtotal.get("records"))} записей", "", "", "",
            jsonScalar(subtotal.get("minutes")), jsonScalar(subtotal.get("laborValue")), jsonScalar(subtotal.get("accrued")), ""])
    }
    let summary = objectAt(journal.get("summary"))
    rows.add(["Итого", "", "", "", "", "", "", "", "${jsonScalar(summary.get("records"))} записей", "", "", "",
        jsonScalar(summary.get("minutes")), jsonScalar(summary.get("laborValue")), jsonScalar(summary.get("accrued")), ""])
    csvOf(JOURNAL_CSV_HEADER, rows)
}

public class AdminWorkers {
    public AdminWorkers(let db: Db, let auth: Auth, let events: Events) {}

    public func register(router: Router): Unit {
        router.get("/api/admin/workspace/workers", workers)
        router.post("/api/admin/workspace/workers", create)
        router.get("/api/admin/workspace/workers/assignable", assignable)
        router.patch("/api/admin/workspace/workers/:id", update)
        router.post("/api/admin/workspace/workers/:id/assign", assign)
        router.post("/api/admin/workspace/workers/:id/entries", createEntry)
        router.patch("/api/admin/workspace/workers/:id/entries", updateEntry)
        router.post("/api/admin/workspace/workers/:id/iin", revealIin)
        router.post("/api/admin/workspace/workers/:id/invite", invite)
        router.get("/api/admin/workspace/workers/:id/journal", journal)
        router.post("/api/admin/workspace/workers/:id/payments", payment)
    }

    func workerId(request: Request): Int64 {
        positiveId(request.param("id")) ?? throw workspaceError(400, "invalid_worker", "Мастер не найден")
    }

    func audited(session: Session, action: String, entityType: String, body: JsonObject, request: JsonObject,
        mutate: () -> (String, JsonValue)): (Bool, JsonValue) {
        runAudited(db, AuditedMutation(adminActor(session), action, entityType, jsonText(body, "submissionKey"), request), mutate)
    }

    func workers(request: Request): Response {
        auth.requireAdmin(request)
        ok(listWorkers(db, choice(request.query("status"), WORKER_LIST_STATUSES), clippedQuery(request, "q", MAX_FILTER_TEXT)))
    }

    func sendInvitation(id: Int64, ip: String): JsonObject {
        let worker = lockedWorker(db, id)
        if (!(worker.get("archived_at").getOrThrow() is JsonNull)) {
            throw workspaceError(409, "worker_archived", "Мастер в архиве")
        }
        match (jsonText(worker, "account_status")) {
            case "active" => throw workspaceError(409, "already_active", "Учётная запись мастера уже активирована")
            case "pending" => ()
            case _ => throw workspaceError(409, "not_invited", "Для этого мастера не создано приглашение")
        }
        try {
            let issued = auth.issueCode(resolveIdentifier(jsonText(worker, "phone"), "phone"), ip)
            db.query("update workers set invite_sent_at = now(), updated_at = now() where id = $1::int", [id.toString()])
            jsonOf([("status", JsonString("sent")), ("expiresAt", issued.get("expires_at") ?? JsonNull())])
        } catch (e: ApiError) {
            if (e.status == 429) {
                jsonOf([("status", JsonString("rate_limited")), ("message", JsonString(e.message)),
                    ("retryAfterSeconds", e.data.get("retry_after_seconds") ?? JsonInt(60))])
            } else {
                jsonOf([("status", JsonString("delivery_failed")), ("message", JsonString(e.message))])
            }
        }
    }

    func create(request: Request): Response {
        let session = auth.requireAdmin(request)
        let body = request.json()
        let input = parseWorkerInput(objectAt(body.get("worker")))
        let (duplicate, result) = audited(session, "worker.create", "worker", body, redactWorker(input)) {
            let created = createWorker(db, auth, input)
            (jsonScalar(created.get("id")), created)
        }
        let invitation: JsonValue = if (duplicate) {
            JsonNull()
        } else {
            sendInvitation(integer(objectAt(result), "id").getOrThrow(), request.ip)
        }
        ok(jsonOf([("duplicate", JsonBool(duplicate)), ("worker", result), ("invitation", invitation)]),
            status: if (duplicate) { 200 } else { 201 })
    }

    func update(request: Request): Response {
        let session = auth.requireAdmin(request)
        let id = workerId(request)
        let body = request.json()
        let action = match (jsonText(body, "action")) {
            case "archive" => "archive"
            case "reactivate" => "reactivate"
            case _ => ""
        }
        let patch = if (body.get("worker").isSome()) { parseWorkerInput(objectAt(body.get("worker")), partial: true) } else {
            JsonObject() }
        let (duplicate, result) = audited(session, if (action == "") { "worker.update" } else { "worker.${action}" }, "worker",
            body, jsonOf([("workerId", JsonInt(id)), ("action", JsonString(action)), ("patch", redactWorker(patch))])) {
            (id.toString(), updateWorker(db, auth, id, action, patch))
        }
        ok(jsonOf([("duplicate", JsonBool(duplicate)), ("result", result)]))
    }

    func assignable(request: Request): Response {
        auth.requireAdmin(request)
        ok(jsonOf([("works", listAssignableWorks(db, clippedQuery(request, "q", MAX_FILTER_TEXT)))]))
    }

    func assign(request: Request): Response {
        let session = auth.requireAdmin(request)
        let id = workerId(request)
        let body = request.json()
        let workId = positiveId(jsonScalar(body.get("workId"))) ?? throw workspaceError(400, "invalid_work", "Выберите работу")
        let note = cleanNote(body.get("note"), maxLength: MAX_VEHICLE_NOTE)
        let submissionKey = jsonText(body, "submissionKey")
        let (duplicate, result) = audited(session, "worker.assign", "worker", body, jsonOf([("workerId", JsonInt(id)),
            ("workId", JsonInt(workId)), ("note", jsonOrNull(note))])) {
            (id.toString(), assignWorkToWorker(db, id, workId, adminActor(session), submissionKey, note))
        }
        if (!duplicate) {
            if (let Some(reservation) <- integer(objectAt(result), "reservationId")) {
                events.publish("booking.updated", reservation)
            }
        }
        ok(jsonOf([("duplicate", JsonBool(duplicate)), ("assignment", result)]))
    }

    func createEntry(request: Request): Response {
        let session = auth.requireAdmin(request)
        let id = workerId(request)
        let body = request.json()
        let input = parseEntryInput(db, objectAt(body.get("entry")))
        let submissionKey = jsonText(body, "submissionKey")
        let (duplicate, result) = audited(session, "worker.entry.create", "worker_work_entry", body,
            jsonOf([("workerId", JsonInt(id)), ("entry", input)])) {
            let created = createJournalEntry(db, id, input, adminActor(session), submissionKey)
            (jsonScalar(created.get("entryId")), created)
        }
        ok(jsonOf([("duplicate", JsonBool(duplicate)), ("entry", result)]), status: if (duplicate) { 200 } else { 201 })
    }

    func updateEntry(request: Request): Response {
        let session = auth.requireAdmin(request)
        let id = workerId(request)
        let body = request.json()
        let entryId = positiveId(jsonScalar(body.get("entryId"))) ?? throw workspaceError(400, "invalid_entry", "Запись не найдена")
        let voiding = objectAt(body.get("void"))
        let voidReason = if (body.get("void").isSome()) { Some(jsonText(voiding, "reason")) } else { None<String> }
        let patch = if (voidReason.isSome()) { JsonObject() } else { parseEntryInput(db, objectAt(body.get("entry")), partial: true) }
        let (duplicate, result) = audited(session, if (voidReason.isSome()) { "worker.entry.void" } else { "worker.entry.update" },
            "worker_work_entry", body, jsonOf([("workerId", JsonInt(id)), ("entryId", JsonInt(entryId)), ("patch", patch)])) {
            (entryId.toString(), updateJournalEntry(db, id, entryId, patch, voidReason, adminActor(session)))
        }
        ok(jsonOf([("duplicate", JsonBool(duplicate)), ("entry", result)]))
    }

    func revealIin(request: Request): Response {
        let session = auth.requireAdmin(request)
        let id = workerId(request)
        let body = request.json()
        audited(session, "worker.iin_reveal", "worker", body, jsonOf([("workerId", JsonInt(id))])) {
            let worker = lockedWorker(db, id)
            (id.toString(), jsonOf([("revealed", JsonBool(jsonText(worker, "iin") != ""))]))
        }
        let iin = jsonText(lockedWorker(db, id), "iin")
        ok(jsonOf([("iin", jsonOrNull(iin.emptyToNone()))]))
    }

    func invite(request: Request): Response {
        auth.requireAdmin(request)
        let invitation = db.transaction<JsonObject> { sendInvitation(workerId(request), request.ip) }
        match (jsonText(invitation, "status")) {
            case "rate_limited" => fail(429, jsonText(invitation, "message"), data: jsonOf([("code", JsonString("rate_limited")),
                ("invitation", invitation), ("retry_after_seconds", invitation.get("retryAfterSeconds").getOrThrow())]))
            case "delivery_failed" => fail(502, jsonText(invitation, "message"), data: jsonOf([("code",
                JsonString("delivery_failed")), ("invitation", invitation)]))
            case _ => ok(jsonOf([("invitation", invitation)]))
        }
    }

    func journal(request: Request): Response {
        auth.requireAdmin(request)
        let id = workerId(request)
        let filters = parseJournalFilters(db, request)
        let found = workerJournal(db, id, filters) ?? throw workspaceError(404, "not_found", "Мастер не найден")
        if (request.query("format") == Some("csv")) {
            return Response(200, journalCsv(found), headers: [("Content-Type", "text/csv; charset=utf-8"),
                ("Content-Disposition", "attachment; filename=\"zhurnal-${id}-${filters.from}_${filters.to}.csv\""),
                ("Cache-Control", "private, no-store")])
        }
        let entryIds = ArrayList<String>()
        for (day in jsonObjects(found.get("days"))) {
            for (item in jsonObjects(day.get("items"))) {
                if (let Some(entry) <- integer(item, "entryId")) {
                    entryIds.add(entry.toString())
                }
            }
        }
        found.put("history", db.json("select coalesce(jsonb_object_agg(k.entity_id, k.list), '{}')::text from (select entity_id, " +
            "jsonb_agg(jsonb_build_object('id', id, 'action', action, 'actor', actor_phone, 'at', created_at, " +
            "'before', result->'before', 'after', result->'after') order by created_at desc, id desc) as list from (" +
            "select * from admin_audit_log where entity_type = 'worker_work_entry' and entity_id = any($1::text[]) " +
            "order by created_at desc, id desc limit 200) a group by entity_id) k", [textArray(entryIds.toArray())]))
        ok(found)
    }

    func payment(request: Request): Response {
        let session = auth.requireAdmin(request)
        let id = workerId(request)
        let body = request.json()
        let input = objectAt(body.get("payment"))
        let (duplicate, result) = audited(session, "worker.payment.record", "worker", body,
            jsonOf([("workerId", JsonInt(id)), ("payment", input)])) {
            (id.toString(), recordWorkerPayment(db, id, input))
        }
        ok(jsonOf([("duplicate", JsonBool(duplicate)), ("payment", result)]), status: if (duplicate) { 200 } else { 201 })
    }
}
