package carmax_server.services

import std.collection.*
import std.convert.*
import stdx.encoding.hex.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

const MAX_WORK_NAME = 200
const MAX_WORK_DESCRIPTION = 2000
const MAX_WORK_PART_IDS = 50
const MAX_STOCK_PARTS = 50
const MAX_STOCK_PART_NAME = 200
const MAX_PART_QUANTITY = 99
const MAX_WORK_CHOICES = 100
const MAX_PAYMENT_TARGETS = 100
const MAX_WORK_MONEY_MINOR = 999999999999
const WARNING_NAME_LIMIT = 3
let APPROVED_PART_STATUSES = ["replace_requested", "client_picked"]
let PURCHASED_ITEM_STATUSES = ["ordered", "received", "installed"]
let WORK_STATUSES = ["appointed", "in-progress", "completed"]
let WORK_PATCH_FIELDS = ["service_type", "description", "status", "cost", "assigned_worker_id"]
let PAYMENT_METHODS = ["kaspi", "cash"]
let END_RESOLVED_STATUSES = "('reusable', 'client_picked', 'manual_sourcing', 'closed_unresolved')"

public struct StockPart {
    public StockPart(public let name: String, public let quantity: Int64) {}
}

public struct WorkSubmission {
    public WorkSubmission(public let serviceType: String, public let description: String, public let proposalIds: Array<Int64>,
        public let stockParts: Array<StockPart>, public let costMinor: Int64, public let workerId: Int64,
        public let submissionKey: String) {}
}

public struct PaymentTarget {
    public PaymentTarget(public let kind: String, public let recordId: String, public let parentId: Int64) {}
}

struct ActiveVisit {
    ActiveVisit(let sessionId: Int64, let reservationId: Int64, let userId: Int64) {}
}

func workInputError(message: String, field: String): ApiError {
    workspaceError(400, "work_validation_failed", message, details: jsonOf([("field", JsonString(field))]))
}

func lockActiveVisit(db: Db, sessionId: Int64): ActiveVisit {
    let row = objectAt(db.json("select jsonb_build_object('reservation', s.reservation_id, 'user', s.user_id)::text " +
        "from live_sessions s join reservations r on r.id = s.reservation_id and r.client_id = s.user_id " +
        "where s.id = $1::int and s.status = 'active' for update of s", [sessionId.toString()]))
    let reservationId = integer(row, "reservation") ??
        throw workspaceError(409, "session_not_active", "Визит уже завершён или не найден")
    ActiveVisit(sessionId, reservationId, integer(row, "user").getOrThrow())
}

func intArray(values: Array<Int64>): String {
    "{${String.join(values |> map { v: Int64 => v.toString() } |> collectArray, delimiter: ",")}}"
}

func newKey(prefix: String): String {
    "${prefix}-${toHexString(mediaNames.nextBytes(MEDIA_NAME_BYTES))}"
}

func minorRu(minor: Int64): String {
    moneyRu(Some(JsonFloat(Float64(minor) / 100.0))) ?? "0 ₸"
}

public func workMoneyMinor(value: ?JsonValue): ?Int64 {
    let minor = match (value) {
        case Some(found: JsonInt) where found.getValue() > 0 && found.getValue() <= MAX_WORK_MONEY_MINOR / 100 =>
            found.getValue() * 100
        case Some(found: JsonFloat) where found.getValue() > 0.0 && found.getValue() * 100.0 <= Float64(MAX_WORK_MONEY_MINOR) =>
            let scaled = found.getValue() * 100.0
            let rounded = Int64(scaled + 0.5)
            if (Float64(rounded) - scaled > 0.000001 || scaled - Float64(rounded) > 0.000001) {
                return None
            }
            rounded
        case Some(_: JsonString) => parseAmountMinor(jsonScalar(value)) ?? return None
        case _ => return None
    }
    if (minor > 0 && minor <= MAX_WORK_MONEY_MINOR) { minor } else { None }
}

public func workerCreditMinor(costMinor: Int64): Int64 {
    (costMinor + 1) / 2
}

func workText(value: ?JsonValue, maxLength: Int64, field: String, required!: Bool = true): String {
    let text = jsonScalar(value)
    if (required && text == "") {
        throw workInputError("Заполните поле «${field}»", field)
    }
    if (text.toRuneArray().size > maxLength) {
        throw workInputError("Поле «${field}» длиннее ${maxLength} символов", field)
    }
    text
}

func positiveInt(value: JsonValue): ?Int64 {
    match (value) {
        case found: JsonInt where found.getValue() > 0 => found.getValue()
        case _ => None
    }
}

public func parseWorkSubmission(body: JsonObject): WorkSubmission {
    let key = jsonText(body, "submissionKey")
    if (!isSubmissionKey(key)) {
        throw workInputError("Invalid submission key", "submissionKey")
    }
    let ids = ArrayList<Int64>()
    for (value in jsonArrayOf(body.get("changedProposalItemIds"))) {
        let id = positiveInt(value) ?? throw workInputError("Неверная деталь", "changedProposalItemIds")
        if (ids.contains(id)) {
            throw workInputError("Деталь указана дважды", "changedProposalItemIds")
        }
        ids.add(id)
    }
    let stock = ArrayList<StockPart>()
    for (part in jsonObjects(body.get("shopStockParts"))) {
        let quantity = integer(part, "quantity") ?? 0
        if (quantity < 1 || quantity > MAX_PART_QUANTITY) {
            throw workInputError("Количество: от 1 до ${MAX_PART_QUANTITY}", "shopStockParts")
        }
        stock.add(StockPart(workText(part.get("name"), MAX_STOCK_PART_NAME, "Деталь со склада"), quantity))
    }
    if (ids.size > MAX_WORK_PART_IDS || stock.size > MAX_STOCK_PARTS) {
        throw workInputError("Слишком много деталей в одной работе", "changedProposalItemIds")
    }
    let cost = workMoneyMinor(body.get("cost")) ?? throw workInputError("Укажите стоимость больше нуля", "cost")
    let workerId = integer(body, "assignedWorkerId") ?? throw workInputError("Выберите мастера", "assignedWorkerId")
    WorkSubmission(workText(body.get("serviceType"), MAX_WORK_NAME, "Работа"),
        workText(body.get("description"), MAX_WORK_DESCRIPTION, "Описание", required: false), ids.toArray(), stock.toArray(),
        cost, workerId, key)
}

func addSessionWorker(db: Db, sessionId: Int64, worker: JsonObject): Unit {
    let inserted = db.query("insert into live_session_workers (session_id, worker_id) values ($1::int, $2::int) " +
        "on conflict (session_id, worker_id) where released_at is null do nothing returning id::text",
        [sessionId.toString(), jsonScalar(worker.get("id"))])
    if (!inserted.isEmpty()) {
        appendSessionEvent(db, sessionId, "system", "worker_assigned", jsonOf([("workerId", worker.get("id").getOrThrow()),
            ("workerName", worker.get("name").getOrThrow())]))
    }
}

func ledgerMonth(db: Db, at: String): String {
    db.query("select to_char(coalesce($1::timestamptz, now()) at time zone ${tzLiteral()}, 'YYYY-MM')",
        [if (at == "") { None } else { at }])[0] ?? ""
}

func changedParts(db: Db, visit: ActiveVisit, ids: Array<Int64>): ArrayList<JsonObject> {
    if (ids.isEmpty()) {
        return ArrayList<JsonObject>()
    }
    let rows = jsonObjects(db.json("select coalesce(jsonb_agg(jsonb_build_object('proposalId', p.id, 'status', p.status, " +
        "'name', p.part_name, 'quantity', p.quantity, 'linkedItemId', p.part_order_item_id, 'orderItemId', i.id, 'itemStatus', " +
        "i.status, 'orderReservation', o.reservation_id, 'partId', i.part_id, 'article', i.article, 'priceMinor', " +
        "(i.price * 100)::bigint) order by array_position($3::int[], p.id)), '[]')::text from session_part_proposals p " +
        "left join part_order_items i on i.id = p.part_order_item_id left join part_orders o on o.id = i.part_order_id " +
        "where p.session_id = $1::int and p.id = any($2::int[])",
        [visit.sessionId.toString(), intArray(ids), intArray(ids)]))
    let notAllowed = workspaceError(422, "work_part_not_allowed", "Каждая деталь должна быть одобрена или куплена в этом визите")
    if (rows.size != ids.size) {
        throw notAllowed
    }
    for (row in rows) {
        if (!APPROVED_PART_STATUSES.contains(jsonText(row, "status"))) {
            throw notAllowed
        }
        let linked = integer(row, "linkedItemId")
        if (linked.isNone() && jsonText(row, "status") == "client_picked") {
            throw notAllowed
        }
        if (linked.isSome() && (integer(row, "orderItemId").isNone() ||
            !PURCHASED_ITEM_STATUSES.contains(jsonText(row, "itemStatus")) ||
            integer(row, "orderReservation") != Some(visit.reservationId))) {
            throw notAllowed
        }
    }
    rows
}

func insertRepairItem(db: Db, workRowId: Int64, itemId: String, name: String, partNumber: String, quantity: Int64,
    unitMinor: Int64, priced: Bool, orderItemId: ?Int64): Unit {
    db.query("insert into reservation_repair_items (reservation_repair_work_id, item_id, name, part_number, quantity, " +
        "unit_price, total_price, price_status, status, part_order_item_id) values ($1::int, $2, $3, $4, $5::int, " +
        "$6::numeric / 100, $6::numeric * $5::int / 100, $7, 'installed', $8::int)",
        [workRowId.toString(), itemId, name, partNumber, quantity.toString(), unitMinor.toString(),
            if (priced) { "final" } else { "pending" }, orderItemId.map { id: Int64 => id.toString() }])
}

public func logRepairWork(db: Db, sessionId: Int64, input: WorkSubmission): (Int64, Bool) {
    db.transaction<(Int64, Bool)> {
        db.query("select pg_advisory_xact_lock(hashtextextended($1, 0))::text", [input.submissionKey])
        let visit = lockActiveVisit(db, sessionId)
        let existing = db.query("select id::text from reservation_repair_works where reservation_id = $1::int and work_id = $2",
            [visit.reservationId.toString(), input.submissionKey])
        if (!existing.isEmpty()) {
            return (Int64.parse(existing[0].getOrThrow()), true)
        }
        let worker = validWorker(db, Some(input.workerId)).getOrThrow()
        let parts = changedParts(db, visit, input.proposalIds)
        let workRowId = Int64.parse(db.query("insert into reservation_repair_works (reservation_id, work_id, service_type, " +
            "description, status, cost, cost_status, notification_status, assigned_worker_id) values ($1::int, $2, $3, $4, " +
            "'completed', $5::numeric / 100, 'final', 'not_attempted', $6::int) returning id::text",
            [visit.reservationId.toString(), input.submissionKey, input.serviceType, input.description,
                input.costMinor.toString(), input.workerId.toString()])[0].getOrThrow())
        for (part in parts) {
            let proposal = "proposal:${jsonScalar(part.get("proposalId"))}"
            let orderItem = integer(part, "orderItemId")
            let partId = jsonText(part, "partId")
            let article = jsonText(part, "article")
            insertRepairItem(db, workRowId, if (partId == "") { proposal } else { partId }, jsonText(part, "name"),
                if (article == "") { proposal } else { article },
                integer(part, "quantity") ?? 1, integer(part, "priceMinor") ?? 0, orderItem.isSome(), orderItem)
        }
        for (part in input.stockParts) {
            let stockId = newKey("stock")
            insertRepairItem(db, workRowId, stockId, part.name, stockId, part.quantity, 0, false, None)
        }
        let credit = workerCreditMinor(input.costMinor)
        db.query("insert into worker_current_month_works (worker_id, work_id, title, client_id, labor_cost, complete_date, " +
            "status, notes) values ($1::int, $2, $3, $4, $5::numeric / 100, now(), 'completed', $6)",
            [input.workerId.toString(), input.submissionKey, input.serviceType, visit.userId.toString(), credit.toString(),
                input.description])
        db.query("update workers set total_earned = total_earned + $2::numeric / 100, updated_at = now() where id = $1::int",
            [input.workerId.toString(), credit.toString()])
        appendSessionEvent(db, sessionId, "admin", "repair_work_logged", jsonOf([("workId", JsonString(input.submissionKey)),
            ("serviceType", JsonString(input.serviceType)), ("cost", JsonString(amountText(input.costMinor))),
            ("workerId", JsonInt(input.workerId)), ("changedPartCount", JsonInt(parts.size + input.stockParts.size)),
            ("ledgerMonth", JsonString(ledgerMonth(db, "")))]), externalEventId: "repair-work:logged:${input.submissionKey}")
        addSessionWorker(db, sessionId, worker)
        (workRowId, false)
    }
}

let RESERVATION_WORK_ROW = "jsonb_build_object('id', w.id, 'workId', w.work_id, 'status', w.status, 'costMinor', " +
    "(w.cost * 100)::bigint, 'notificationStatus', w.notification_status, 'partCount', (select count(*) from " +
    "reservation_repair_items p where p.reservation_repair_work_id = w.id))"

func visitWork(db: Db, visit: ActiveVisit, workBusinessId: String): JsonObject {
    let row = objectAt(db.json("select ${RESERVATION_WORK_ROW}::text from reservation_repair_works w " +
        "where w.reservation_id = $1::int and w.work_id = $2 for update", [visit.reservationId.toString(), workBusinessId]))
    if (integer(row, "id").isNone()) {
        throw workspaceError(403, "repair_work_out_of_session", "Работа не относится к этому визиту")
    }
    row
}

public func rebaseWorkerCredit(db: Db, workBusinessId: String, previousMinor: Int64, costMinor: Int64): ?JsonObject {
    let ledger = objectAt(db.json("select jsonb_build_object('id', l.id, 'workerId', l.worker_id, 'completedAt', " +
        "l.complete_date)::text from worker_current_month_works l where l.work_id = $1 order by l.id limit 1 for update",
        [workBusinessId]))
    let ledgerId = integer(ledger, "id") ?? return None
    let credit = workerCreditMinor(costMinor)
    let delta = credit - workerCreditMinor(previousMinor)
    db.query("update worker_current_month_works set labor_cost = $2::numeric / 100 where id = $1::int",
        [ledgerId.toString(), credit.toString()])
    if (delta != 0) {
        db.query("update workers set total_earned = total_earned + $2::numeric / 100, updated_at = now() where id = $1::int",
            [jsonScalar(ledger.get("workerId")), delta.toString()])
    }
    jsonOf([("workId", JsonString(workBusinessId)), ("previousCost", JsonString(amountText(previousMinor))),
        ("cost", JsonString(amountText(costMinor))), ("workerId", ledger.get("workerId").getOrThrow()),
        ("workerCredit", JsonString(amountText(credit))), ("creditDelta", JsonString(if (delta < 0) {
            "-${amountText(-delta)}" } else { amountText(delta) })),
        ("ledgerMonth", JsonString(ledgerMonth(db, jsonText(ledger, "completedAt"))))])
}

func correctWorkCost(db: Db, visit: ActiveVisit, work: JsonObject, costMinor: Int64, correctionKey: String): Unit {
    if (let Some(payload) <- rebaseWorkerCredit(db, jsonText(work, "workId"), integer(work, "costMinor") ?? 0, costMinor)) {
        appendSessionEvent(db, visit.sessionId, "admin", "repair_work_cost_corrected", payload,
            externalEventId: "repair-work:cost-corrected:${correctionKey}")
    }
}

public func removeReservationWork(db: Db, work: JsonObject): Unit {
    let blockers = ArrayList<String>()
    if ((integer(work, "partCount") ?? 0) > 0) {
        blockers.add("parts_attached")
    }
    if (jsonText(work, "notificationStatus") == "notified") {
        blockers.add("client_notified")
    }
    if (!blockers.isEmpty()) {
        throw workspaceError(409, "repair_work_delete_blocked", "Работу нельзя удалить",
            details: jsonOf([("blockers", stringArray(blockers.toArray())), ("partCount", work.get("partCount").getOrThrow())]))
    }
    db.query("with removed as (delete from worker_current_month_works where work_id = $1 returning worker_id, labor_cost) " +
        "update workers w set total_earned = w.total_earned - r.labor_cost, updated_at = now() from removed r " +
        "where w.id = r.worker_id", [jsonText(work, "workId")])
    db.query("delete from reservation_repair_works where id = $1::int", [jsonScalar(work.get("id"))])
}

public func deleteRepairWork(db: Db, sessionId: Int64, workBusinessId: String): Unit {
    db.transaction<Unit> {
        let visit = lockActiveVisit(db, sessionId)
        removeReservationWork(db, visitWork(db, visit, workBusinessId))
    }
}

public func updateRepairWork(db: Db, sessionId: Int64, workBusinessId: String, patch: JsonObject, submissionKey: String): Unit {
    let fields = patch.getFields()
    if (fields.size == 0 || (fields.keys() |> any { key: String => !WORK_PATCH_FIELDS.contains(key) })) {
        throw workInputError("Неверные поля работы", "patch")
    }
    let name = patch.get("service_type").map { v: JsonValue => workText(v, MAX_WORK_NAME, "Работа") }
    let description = patch.get("description").map { v: JsonValue =>
        workText(v, MAX_WORK_DESCRIPTION, "Описание", required: false) }
    let status = patch.get("status").map { v: JsonValue => jsonScalar(v) }
    if (let Some(value) <- status) {
        if (!WORK_STATUSES.contains(value)) {
            throw workInputError("Неверный статус работы", "status")
        }
    }
    let cost = patch.get("cost").map { v: JsonValue => workMoneyMinor(v) ?? throw workInputError("Неверная стоимость", "cost") }
    let workerId = patch.get("assigned_worker_id").map { v: JsonValue =>
        positiveId(jsonScalar(v)) ?? throw workspaceError(400, "repair_work_worker_not_found", "Мастер не найден") }
    db.transaction<Unit> {
        let visit = lockActiveVisit(db, sessionId)
        let work = visitWork(db, visit, workBusinessId)
        let worker = validWorker(db, workerId)
        if (let Some(minor) <- cost) {
            if (minor != (integer(work, "costMinor") ?? 0)) {
                correctWorkCost(db, visit, work, minor, submissionKey)
            }
        }
        db.query("update reservation_repair_works set service_type = coalesce($2, service_type), description = " +
            "coalesce($3, description), status = coalesce($4, status), cost = coalesce($5::numeric / 100, cost), " +
            "assigned_worker_id = coalesce($6::int, assigned_worker_id) where id = $1::int",
            [jsonScalar(work.get("id")), name, description, status, cost.map { c: Int64 => c.toString() },
                workerId.map { id: Int64 => id.toString() }])
        if (cost.isSome() || status.isSome()) {
            db.query("update reservation_repair_works set cost_status = case when cost <= 0 then 'pending' when status = " +
                "'completed' then 'final' else 'estimated' end where id = $1::int", [jsonScalar(work.get("id"))])
        }
        if (let Some(chosen) <- worker) {
            addSessionWorker(db, sessionId, chosen)
        }
    }
}

public func prepareWorkLog(db: Db, sessionId: Int64): JsonObject {
    let props = objectAt(db.json("select jsonb_build_object('sessionId', s.id, 'reservationId', s.reservation_id, 'userId', " +
        "s.user_id, 'currentVisitTotal', to_char(coalesce(v.total, 0), 'FM9999999990.00'), 'assignedWorkerId', " +
        "s.assigned_worker_id, 'parts', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.part_name, " +
        "'quantity', p.quantity, 'status', p.status, 'selected', false) order by p.id) from (select * from " +
        "session_part_proposals p where p.session_id = s.id and p.status in ('replace_requested', 'client_picked') order by " +
        "p.id limit ${MAX_WORK_CHOICES}) p), '[]'), 'workers', coalesce((select jsonb_agg(jsonb_build_object('id', w.id, " +
        "'workerId', w.worker_id, 'name', w.name) order by w.id) from (select * from workers w where w.archived_at is null " +
        "order by w.id limit ${MAX_WORK_CHOICES}) w), '[]'), 'prefill', jsonb_build_object('workName', null, 'description', " +
        "null, 'cost', null), 'unresolved', jsonb_build_object('changedPartText', null, 'workerText', null))::text " +
        "from live_sessions s left join visit_balances v on v.id = s.reservation_id where s.id = $1::int and s.status = " +
        "'active' and s.reservation_id is not null", [sessionId.toString()]))
    if (integer(props, "sessionId").isNone()) {
        throw workspaceError(409, "work_session_not_active", "Работу можно добавить только в активный визит")
    }
    let allowed = JsonArray()
    for (part in jsonObjects(props.get("parts"))) {
        allowed.add(part.get("id").getOrThrow())
    }
    props.put("allowedPartIds", allowed)
    props.put("submissionKey", JsonString(newKey("work")))
    props
}

public func repairWorkMessage(serviceType: String, description: String, parts: Array<(String, Int64)>, costMinor: Int64,
    totalMinor: Int64): String {
    let lines = ArrayList<String>(["Работа: ${serviceType}"])
    if (description != "") {
        lines.add("Подробности: ${description}")
    }
    lines.add("Заменённые детали:")
    if (parts.isEmpty()) {
        lines.add("• Нет")
    }
    for ((name, quantity) in parts) {
        lines.add(if (quantity == 1) { "• ${name}" } else { "• ${name} ×${quantity}" })
    }
    lines.add("Стоимость: ${minorRu(costMinor)}")
    lines.add("Итого по визиту: ${minorRu(totalMinor)}")
    String.join(lines.toArray(), delimiter: "\n")
}

public func notifyRepairWork(db: Db, events: Events, sessionId: Int64, workRowId: Int64): JsonObject {
    let row = objectAt(db.json("select jsonb_build_object('workId', w.work_id, 'serviceType', w.service_type, 'description', " +
        "w.description, 'costMinor', (w.cost * 100)::bigint, 'user', s.user_id, 'totalMinor', (coalesce(v.total, 0) * 100)::bigint, " +
        "'parts', coalesce((select jsonb_agg(jsonb_build_object('name', p.name, 'quantity', p.quantity) order by p.id) from " +
        "reservation_repair_items p where p.reservation_repair_work_id = w.id), '[]'))::text from live_sessions s " +
        "join reservation_repair_works w on w.reservation_id = s.reservation_id left join visit_balances v on v.id = " +
        "s.reservation_id where s.id = $1::int and s.status = 'active' and w.id = $2::int",
        [sessionId.toString(), workRowId.toString()]))
    let userId = integer(row, "user") ?? throw workspaceError(404, "work_not_found", "Работа не найдена в этом визите")
    let parts = jsonObjects(row.get("parts")) |> map { p: JsonObject => (jsonText(p, "name"), integer(p, "quantity") ?? 1) } |>
        collectArray
    let total = integer(row, "totalMinor") ?? 0
    let body = repairWorkMessage(jsonText(row, "serviceType"), jsonText(row, "description"), parts,
        integer(row, "costMinor") ?? 0, total)
    let delivered = notifyCustomer(db, events, userId, CustomerNotification("repair_work", workRowId, "logged",
        "Обновление по ремонту", body, "sessions"))
    db.query("update reservation_repair_works set notification_status = 'notified' where id = $1::int", [workRowId.toString()])
    appendSessionEvent(db, sessionId, "system", "repair_work_notified", jsonOf([("workId", JsonString(jsonText(row, "workId"))),
        ("runningTotal", JsonString(amountText(total)))]), externalEventId: "repair-work:notified:${jsonText(row, "workId")}")
    jsonOf([("status", JsonString("notified")), ("retryable", JsonBool(false)), ("alreadyDelivered", JsonBool(!delivered)),
        ("workId", JsonInt(workRowId)), ("runningTotal", JsonString(amountText(total)))])
}

public func unattachedPartOrders(db: Db, sessionId: Int64, from: ?String, to: ?String): JsonValue {
    let visit = objectAt(db.json("select jsonb_build_object('user', s.user_id)::text from live_sessions s where s.id = $1::int " +
        "and s.status = 'active' and s.reservation_id is not null", [sessionId.toString()]))
    let userId = integer(visit, "user") ?? throw workspaceError(404, "part_orders_session_not_found", "Активный визит не найден")
    db.json("select coalesce(jsonb_agg(g.json order by g.at desc nulls last, g.id desc), '[]')::text from (select o.id, " +
        "o.purchase_date as at, ${ORDER_FAMILY_JSON} as json from part_orders o join part_order_items i on i.part_order_id = o.id " +
        "where o.user_id = $1::int and o.reservation_id is null and (o.purchase_date at time zone ${tzLiteral()})::date " +
        "between coalesce($2::date, (now() at time zone ${tzLiteral()})::date) and coalesce($3::date, (now() at time zone " +
        "${tzLiteral()})::date) group by o.id order by o.purchase_date desc nulls last, o.id desc limit 100) g",
        [userId.toString(), from, to])
}

func appendOrderEvent(db: Db, visit: ActiveVisit, orderId: Int64, kind: String, itemCount: Int64): Unit {
    appendSessionEvent(db, visit.sessionId, "admin", "part_order_${kind}", jsonOf([("orderId", JsonInt(orderId)),
        ("itemCount", JsonInt(itemCount))]), externalEventId: "part-order:${kind}:${visit.sessionId}:${orderId}")
}

func attachOrderToVisit(db: Db, visit: ActiveVisit, orderId: Int64): Int64 {
    let updated = db.query("update part_orders set reservation_id = $3::int where id = $1::int and user_id = $2::int and " +
        "reservation_id is null returning (select count(*) from part_order_items i where i.part_order_id = $1::int)::text",
        [orderId.toString(), visit.userId.toString(), visit.reservationId.toString()])
    let count = Int64.parse(updated.get(0).flatMap { v: ?String => v } ?? throw workspaceError(409, "part_order_not_attachable",
        "Заказ не найден, уже привязан или принадлежит другому клиенту"))
    if (count == 0) {
        throw workspaceError(409, "part_order_empty", "В заказе нет позиций")
    }
    appendOrderEvent(db, visit, orderId, "attached", count)
    count
}

public func attachPartOrder(db: Db, sessionId: Int64, orderId: Int64): Int64 {
    db.transaction<Int64> { attachOrderToVisit(db, lockActiveVisit(db, sessionId), orderId) }
}

public func detachPartOrder(db: Db, sessionId: Int64, orderId: Int64): Int64 {
    db.transaction<Int64> {
        let visit = lockActiveVisit(db, sessionId)
        let updated = db.query("update part_orders set reservation_id = null where id = $1::int and user_id = $2::int and " +
            "reservation_id = $3::int returning (select count(*) from part_order_items i where i.part_order_id = $1::int)::text",
            [orderId.toString(), visit.userId.toString(), visit.reservationId.toString()])
        let count = Int64.parse(updated.get(0).flatMap { v: ?String => v } ?? throw workspaceError(409,
            "part_order_not_detachable", "Заказ не найден или не привязан к этому визиту"))
        appendOrderEvent(db, visit, orderId, "detached", max(count, 1))
        count
    }
}

func paymentTargetRows(db: Db, sessionId: Int64, attachable: Bool): ArrayList<JsonObject> {
    let source = if (attachable) {
        "select 'part' as kind, i.id::text as record, o.id as parent, i.name, i.price as amount, i.quantity, o.order_id as label, " +
        "i.payment_method as method, true as attachable from live_sessions s join part_orders o on o.user_id = s.user_id and " +
        "o.reservation_id is null join part_order_items i on i.part_order_id = o.id where s.id = $1::int"
    } else {
        "select 'repair_work' as kind, w.id::text as record, s.reservation_id as parent, w.service_type as name, w.cost as " +
        "amount, null::int as quantity, null::text as label, w.payment_method as method, false as attachable from live_sessions s join reservation_repair_works w on w.reservation_id = s.reservation_id where s.id = $1::int " +
        "union all select 'part', i.id::text, o.id, i.name, i.price, i.quantity, o.order_id, i.payment_method, false from " +
        "live_sessions s join part_orders o on o.reservation_id = s.reservation_id and o.user_id = s.user_id join " +
        "part_order_items i on i.part_order_id = o.id where s.id = $1::int"
    }
    jsonObjects(db.json("select coalesce(jsonb_agg(jsonb_build_object('kind', t.kind, 'recordId', t.record, 'parentId', " +
        "t.parent, 'name', t.name, 'amount', t.amount, 'quantity', t.quantity, 'orderLabel', t.label, 'paymentMethod', " +
        "t.method, 'attachable', t.attachable) order by t.kind desc, t.parent, t.record::int), '[]')::text from " +
        "(${source} limit ${MAX_PAYMENT_TARGETS}) t", [sessionId.toString()]))
}

public func clientPartTargets(db: Db, sessionId: Int64): JsonObject {
    if (db.query("select id::text from live_sessions where id = $1::int and status = 'active' and reservation_id is not null",
        [sessionId.toString()]).isEmpty()) {
        throw workspaceError(404, "payment_session_not_active", "Активный визит не найден")
    }
    let targets = paymentTargetRows(db, sessionId, true)
    let orders = HashSet<Int64>()
    let list = JsonArray()
    for (target in targets) {
        orders.add(integer(target, "parentId") ?? 0)
        list.add(target)
    }
    jsonOf([("targets", list), ("orderCount", JsonInt(orders.size))])
}

public func parsePaymentTargets(body: JsonObject): Array<PaymentTarget> {
    let targets = jsonObjects(body.get("targets")) |> map { t: JsonObject =>
        let kind = jsonText(t, "kind")
        let parent = integer(t, "parentId") ?? 0
        let record = jsonScalar(t.get("recordId"))
        if ((kind != "part" && kind != "repair_work") || parent <= 0 || positiveId(record).isNone()) {
            throw workspaceError(400, "payment_validation_failed", "Неверная позиция оплаты")
        }
        PaymentTarget(kind, record, parent)
    } |> collectArray
    if (targets.isEmpty() || targets.size > MAX_PAYMENT_TARGETS) {
        throw workspaceError(400, "payment_validation_failed", "Выберите позиции оплаты")
    }
    targets
}

public func applySessionPayment(db: Db, sessionId: Int64, method: ?String, targets: Array<PaymentTarget>,
    attachOrders: Bool): (JsonArray, Array<Int64>) {
    if (let Some(value) <- method) {
        if (!PAYMENT_METHODS.contains(value)) {
            throw workspaceError(400, "payment_validation_failed", "Неверный способ оплаты")
        }
    }
    db.transaction<(JsonArray, Array<Int64>)> {
        let visit = lockActiveVisit(db, sessionId)
        let pool = paymentTargetRows(db, sessionId, false)
        if (attachOrders) {
            pool.add(all: paymentTargetRows(db, sessionId, true))
        }
        let resolved = ArrayList<JsonObject>()
        for (target in targets) {
            let found = pool |> filter { row: JsonObject => jsonText(row, "kind") == target.kind &&
                jsonText(row, "recordId") == target.recordId && integer(row, "parentId") == Some(target.parentId) } |>
                first<JsonObject>
            resolved.add(found ?? throw workspaceError(403, "payment_target_out_of_session",
                "Позиция не относится к этому визиту"))
        }
        let attached = ArrayList<Int64>()
        for (row in resolved) {
            let orderId = integer(row, "parentId").getOrThrow()
            if (jsonTruthy(row.get("attachable")) && !attached.contains(orderId)) {
                attachOrderToVisit(db, visit, orderId)
                attached.add(orderId)
            }
        }
        let applied = JsonArray()
        for (row in resolved) {
            if (jsonText(row, "kind") == "part") {
                db.query("update part_order_items set payment_method = $2::text, paid = $2::text is not null where id = $1::int",
                    [jsonText(row, "recordId"), method])
            } else {
                db.query("update reservation_repair_works set payment_method = $2::text where id = $1::int",
                    [jsonText(row, "recordId"), method])
            }
            applied.add(jsonOf([("kind", row.get("kind").getOrThrow()), ("recordId", row.get("recordId").getOrThrow()),
                ("name", row.get("name") ?? JsonNull()), ("paymentMethod", jsonOrNull(method)),
                ("attached", row.get("attachable").getOrThrow())]))
        }
        (applied, attached.toArray())
    }
}

const CLIENT_ORDER_LIMIT = 12

public func syncLinkedRepairItems(db: Db, orderItemId: String): Unit {
    db.query("update reservation_repair_items p set unit_price = i.price, total_price = i.price * p.quantity, price_status = " +
        "case when i.price = 0 then 'pending' when p.status = 'installed' then 'final' else 'estimated' end from " +
        "part_order_items i where i.id = $1::int and p.part_order_item_id = i.id", [orderItemId])
}

public func clientPriceTargets(db: Db, sessionId: Int64): JsonArray {
    if (db.query("select id::text from live_sessions where id = $1::int and status = 'active' and reservation_id is not null",
        [sessionId.toString()]).isEmpty()) {
        throw workspaceError(404, "part_price_session_not_active", "Активный визит не найден")
    }
    db.json("select coalesce(jsonb_agg(jsonb_build_object('kind', 'part', 'recordId', i.id, 'parentId', o.id, 'name', i.name, " +
        "'amount', i.price, 'quantity', i.quantity, 'orderLabel', o.order_id, 'attachable', o.reservation_id is null, 'locked', " +
        "o.reservation_id is not null) order by o.purchase_date desc nulls last, o.id desc, i.id), '[]')::text from " +
        "live_sessions s join lateral (select * from part_orders o where o.user_id = s.user_id and o.reservation_id is " +
        "distinct from s.reservation_id and exists (select 1 from part_order_items x where x.part_order_id = o.id) order by " +
        "o.purchase_date desc nulls last, o.id desc limit ${CLIENT_ORDER_LIMIT}) o on true join part_order_items i on " +
        "i.part_order_id = o.id where s.id = $1::int", [sessionId.toString()]).asArray()
}

public func applySessionPartPrice(db: Db, events: Events, sessionId: Int64, priceMinor: Int64, targets: Array<PaymentTarget>,
    attachOrders: Bool): JsonArray {
    if (priceMinor < 0 || priceMinor > MAX_WORK_MONEY_MINOR) {
        throw workspaceError(400, "part_price_invalid", "Неверная цена")
    }
    let updated = db.transaction<JsonArray> {
        let visit = lockActiveVisit(db, sessionId)
        let pool = paymentTargetRows(db, sessionId, false) |> filter { row: JsonObject => jsonText(row, "kind") == "part" } |>
            collectArrayList
        if (attachOrders) {
            pool.add(all: paymentTargetRows(db, sessionId, true))
        }
        let applied = JsonArray()
        let attached = ArrayList<Int64>()
        for (target in targets) {
            let found = pool |> filter { row: JsonObject => jsonText(row, "recordId") == target.recordId &&
                integer(row, "parentId") == Some(target.parentId) } |> first<JsonObject>
            let row = found ?? throw workspaceError(403, "part_price_target_out_of_session", "Позиция не относится к этому визиту")
            if (jsonTruthy(row.get("attachable")) && !attached.contains(target.parentId)) {
                attachOrderToVisit(db, visit, target.parentId)
                attached.add(target.parentId)
            }
            db.query("update part_order_items i set price = $2::numeric / 100 from part_orders o where i.id = $1::int and " +
                "o.id = i.part_order_id and o.reservation_id = $3::int", [target.recordId, priceMinor.toString(),
                visit.reservationId.toString()])
            syncLinkedRepairItems(db, target.recordId)
            applied.add(jsonOf([("recordId", JsonInt(Int64.parse(target.recordId))), ("parentId", JsonInt(target.parentId)),
                ("name", row.get("name") ?? JsonNull()), ("quantity", row.get("quantity") ?? JsonNull()),
                ("previousPrice", row.get("amount") ?? JsonNull()), ("price", JsonFloat(Float64(priceMinor) / 100.0)),
                ("attached", row.get("attachable").getOrThrow())]))
        }
        applied
    }
    let orders = HashSet<Int64>()
    for (entry in jsonObjects(updated)) {
        orders.add(integer(entry, "parentId").getOrThrow())
    }
    for (orderId in orders) {
        events.publish("order.updated", orderId)
        notifyPartOrderStatus(db, events, orderId, "price_changed")
    }
    updated
}

public func endSessionConfirmation(db: Db, sessionId: Int64): JsonObject {
    let detail = sessionDetail(db, sessionId) ?? throw workspaceError(409, "end_session_not_active", "Визит уже не активен")
    if (jsonText(detail, "status") != "active") {
        throw workspaceError(409, "end_session_not_active", "Визит уже не активен")
    }
    let car = objectAt(detail.get("car"))
    let client = objectAt(detail.get("client"))
    let label = [jsonText(car, "make"), jsonText(car, "model")] |> filter { s: String => s.trimAscii() != "" } |> collectArray
    jsonOf([("sessionId", JsonInt(sessionId)), ("clientName", JsonString(jsonText(client, "name"))),
        ("carLabel", JsonString(String.join(label, delimiter: " "))), ("plate", JsonString(jsonText(car, "licensePlate"))),
        ("phoneNumber", client.get("phone") ?? JsonNull()), ("submissionKey", JsonString(newKey("end"))),
        ("payment", detail.get("payment") ?? JsonNull()), ("warnings", endWarnings(db, sessionId))])
}

func warningBucket(statuses: String): String {
    "jsonb_build_object('count', (select count(*) from session_part_proposals p where p.session_id = $1::int and p.status in " +
        "${statuses}), 'names', coalesce((select jsonb_agg(n.part_name order by n.id) from (select p.id, p.part_name from " +
        "session_part_proposals p where p.session_id = $1::int and p.status in ${statuses} order by p.id limit " +
        "${WARNING_NAME_LIMIT}) n), '[]'))"
}

func endWarnings(db: Db, sessionId: Int64): JsonObject {
    db.json("select jsonb_build_object('pendingClientReply', ${warningBucket("('pending')")}, 'pendingAdminDecisions', " +
        "${warningBucket("('keep_old', 'no_match')")}, 'pendingAnalogChoices', ${warningBucket("('analogs_offered')")})::text",
        [sessionId.toString()]).asObject()
}

public func endLiveSession(db: Db, sessionId: Int64, submissionKey: String): JsonObject {
    if (!isSubmissionKey(submissionKey)) {
        throw workspaceError(400, "end_session_validation_failed", "Invalid submission key")
    }
    db.transaction<JsonObject> {
        db.query("select pg_advisory_xact_lock(hashtextextended($1, 0))::text", [submissionKey])
        let session = objectAt(db.json("select to_jsonb(s)::text from live_sessions s where s.id = $1::int for update",
            [sessionId.toString()]))
        match (jsonText(session, "status")) {
            case "active" => ()
            case "ended" => return jsonOf([("status", JsonString("already_ended")), ("sessionId", JsonInt(sessionId))])
            case _ => throw workspaceError(404, "end_session_not_found", "Визит не найден")
        }
        let closed = db.query("update session_part_proposals set status = 'closed_unresolved', updated_at = now() where " +
            "session_id = $1::int and status not in ${END_RESOLVED_STATUSES} returning id::text", [sessionId.toString()]).size
        db.query("update session_part_must_buy_batches set status = 'expired', updated_at = now() where session_id = $1::int " +
            "and status = 'pending_confirmation'", [sessionId.toString()])
        db.query("update live_sessions set status = 'ended', ended_at = now(), updated_at = now() where id = $1::int",
            [sessionId.toString()])
        let reservation = integer(session, "reservation_id")
        let reservationClosed = match (reservation) {
            case Some(id) => !db.query("update reservations set status = 'completed', updated_at = now() where id = $1::int " +
                "and status in ('scheduled', 'in-progress') returning id::text", [id.toString()]).isEmpty()
            case None => false
        }
        let eventId = appendSessionEvent(db, sessionId, "system", "session_ended", jsonOf([("closedItemCount", JsonInt(closed)),
            ("reservationClosed", JsonBool(reservationClosed))]), externalEventId: "session-end:${sessionId}:${submissionKey}")
        jsonOf([("status", JsonString("ended")), ("sessionId", JsonInt(sessionId)), ("reservationId", jsonIdOrNull(reservation)),
            ("closedItemCount", JsonInt(closed)), ("reservationClosed", JsonBool(reservationClosed)), ("eventId", JsonInt(eventId))])
    }
}

public func pickupMessage(car: String, totalMinor: Int64, paidMinor: Int64, qualified: Bool): String {
    let ready = "Ремонт вашего ${car} завершён. Автомобиль готов к выдаче."
    let outstanding = max(totalMinor - paidMinor, 0)
    if (outstanding == 0) {
        "${ready} Оплата произведена полностью. Можете приехать и забрать автомобиль."
    } else if (qualified) {
        "${ready} Текущая сумма к оплате: ${minorRu(outstanding)}. Итоговая сумма будет подтверждена перед оплатой. " +
            "Перед выдачей автомобиля необходимо внести оплату."
    } else {
        "${ready} К оплате: ${minorRu(outstanding)}. Перед выдачей автомобиля необходимо внести оплату."
    }
}

public func deliverPickupNotice(db: Db, events: Events, sessionId: Int64): JsonObject {
    let row = objectAt(db.json("select jsonb_build_object('status', s.status, 'user', s.user_id, 'car', concat_ws(' ', " +
        "nullif(trim(coalesce(r.client_car_make, c.make, '')), ''), nullif(trim(coalesce(r.client_car_model, c.model, '')), ''), " +
        "nullif(trim(coalesce(r.client_car_license_plate, c.license_plate, '')), '')), 'totalMinor', (coalesce(v.total, 0) * 100)" +
        "::bigint, 'paidMinor', (coalesce(v.paid, 0) * 100)::bigint, 'qualified', coalesce(v.pending_lines > 0, false))::text " +
        "from live_sessions s left join reservations r on r.id = s.reservation_id left join cars c on c.id = s.car_id " +
        "left join visit_balances v on v.id = s.reservation_id where s.id = $1::int", [sessionId.toString()]))
    if (jsonText(row, "status") != "ended") {
        return jsonOf([("status", JsonString("not_ended"))])
    }
    let userId = integer(row, "user") ?? return failPickup(db, sessionId, "NO_CUSTOMER_CHANNEL")
    let total = integer(row, "totalMinor") ?? 0
    let qualified = jsonTruthy(row.get("qualified"))
    let delivered = notifyCustomer(db, events, userId, CustomerNotification("live_session", sessionId, "ended",
        "Автомобиль готов к выдаче", pickupMessage(jsonText(row, "car"), total, integer(row, "paidMinor") ?? 0, qualified),
        "sessions"))
    db.query("update live_sessions set pickup_notification_status = 'notified', pickup_notified_at = coalesce(pickup_notified_at, " +
        "now()), pickup_notification_error = null where id = $1::int", [sessionId.toString()])
    appendSessionEvent(db, sessionId, "system", "pickup_notification_sent", jsonOf([("total", JsonString(amountText(total))),
        ("qualified", JsonBool(qualified))]), externalEventId: "pickup-sent:${sessionId}")
    jsonOf([("status", JsonString(if (delivered) { "notified" } else { "already_delivered" }))])
}

func failPickup(db: Db, sessionId: Int64, reason: String): JsonObject {
    db.query("update live_sessions set pickup_notification_status = 'failed', pickup_notification_error = $2 where id = $1::int",
        [sessionId.toString(), reason])
    jsonOf([("status", JsonString("failed")), ("reason", JsonString(reason))])
}

public class SessionWorkRoutes {
    public SessionWorkRoutes(let db: Db, let auth: Auth, let events: Events) {}

    public func register(router: Router): Unit {
        router.get("/api/admin/sessions/:id/work", workForm)
        router.post("/api/admin/sessions/:id/work", work)
        router.post("/api/admin/sessions/:id/repair-works", repairWorks)
        router.get("/api/admin/sessions/:id/payments", clientParts)
        router.post("/api/admin/sessions/:id/payments", payments)
        router.get("/api/admin/sessions/:id/part-orders", partOrders)
        router.post("/api/admin/sessions/:id/part-orders", attach)
        router.delete("/api/admin/sessions/:id/part-orders", detach)
        router.get("/api/admin/sessions/:id/end", endForm)
        router.post("/api/admin/sessions/:id/end", end)
        router.get("/api/admin/sessions/:id/part-prices", priceTargets)
        router.post("/api/admin/sessions/:id/part-prices", prices)
    }

    func sessionId(request: Request): Int64 {
        auth.requireAdmin(request)
        positiveId(request.param("id")) ?? throw workspaceError(400, "invalid_request", "Invalid session id")
    }

    func changed(id: Int64): Unit {
        events.publish("session.updated", id)
    }

    func workForm(request: Request): Response {
        ok(jsonOf([("success", JsonBool(true)), ("workLog", prepareWorkLog(db, sessionId(request)))]))
    }

    func work(request: Request): Response {
        let id = sessionId(request)
        let body = request.json()
        match (jsonText(body, "action")) {
            case "retry_notification" =>
                let workId = integer(body, "workId") ?? throw workspaceError(400, "work_validation_failed", "Invalid request")
                let result = notifyRepairWork(db, events, id, workId)
                changed(id)
                ok(result)
            case "log" =>
                let (workId, replayed) = logRepairWork(db, id, parseWorkSubmission(body))
                if (!replayed) {
                    changed(id)
                    events.publish("customer.updated", 0)
                }
                ok(jsonOf([("status", JsonString("logged")), ("workId", JsonInt(workId)), ("workReplayed", JsonBool(replayed))]))
            case _ => throw workspaceError(400, "work_validation_failed", "Invalid request")
        }
    }

    func repairWorks(request: Request): Response {
        let id = sessionId(request)
        let body = request.json()
        let workId = jsonText(body, "workId")
        let key = jsonText(body, "submissionKey")
        if (workId == "" || !isSubmissionKey(key)) {
            throw workspaceError(400, "repair_work_validation_failed", "Invalid request")
        }
        let response = match (jsonText(body, "operation")) {
            case "delete" =>
                deleteRepairWork(db, id, workId)
                jsonOf([("success", JsonBool(true)), ("deleted", JsonString(workId))])
            case "update" =>
                updateRepairWork(db, id, workId, objectAt(body.get("patch")), key)
                jsonOf([("success", JsonBool(true)), ("updated", JsonString(workId))])
            case _ => throw workspaceError(400, "repair_work_validation_failed", "Invalid request")
        }
        changed(id)
        ok(response)
    }

    func clientParts(request: Request): Response {
        let id = sessionId(request)
        if (request.query("scope") != Some("client-parts")) {
            throw workspaceError(400, "payment_validation_failed", "Invalid request")
        }
        let context = clientPartTargets(db, id)
        context.put("success", JsonBool(true))
        ok(context)
    }

    func payments(request: Request): Response {
        let id = sessionId(request)
        let body = request.json()
        let method = match (body.get("paymentMethod")) {
            case Some(value: JsonString) => Some(value.getValue())
            case Some(_: JsonNull) => None<String>
            case _ => throw workspaceError(400, "payment_validation_failed", "Invalid request")
        }
        let (updated, attached) = applySessionPayment(db, id, method, parsePaymentTargets(body),
            jsonTruthy(body.get("attachOrders")))
        for (orderId in attached) {
            events.publish("order.updated", orderId)
        }
        changed(id)
        events.publish("customer.updated", 0)
        ok(jsonOf([("success", JsonBool(true)), ("updated", updated)]))
    }

    func dateParam(request: Request, name: String): ?String {
        let value = request.query(name) ?? return None
        if (!isIsoDate(value)) {
            throw workspaceError(400, "part_orders_validation_failed", "Invalid date range")
        }
        value
    }

    func partOrders(request: Request): Response {
        let id = sessionId(request)
        let from = dateParam(request, "from")
        let to = dateParam(request, "to")
        if (from.isSome() != to.isSome() || (from ?? "") > (to ?? "")) {
            throw workspaceError(400, "part_orders_validation_failed", "Invalid date range")
        }
        ok(jsonOf([("success", JsonBool(true)), ("orders", unattachedPartOrders(db, id, from, to))]))
    }

    func orderId(request: Request): Int64 {
        integer(request.json(), "partOrderId") ?? throw workspaceError(400, "part_orders_validation_failed", "Invalid request")
    }

    func orderChanged(id: Int64, order: Int64, itemCount: Int64): Response {
        events.publish("order.updated", order)
        changed(id)
        ok(jsonOf([("success", JsonBool(true)), ("orderId", JsonInt(order)), ("itemCount", JsonInt(itemCount))]))
    }

    func attach(request: Request): Response {
        let id = sessionId(request)
        let order = orderId(request)
        orderChanged(id, order, attachPartOrder(db, id, order))
    }

    func detach(request: Request): Response {
        let id = sessionId(request)
        let order = orderId(request)
        orderChanged(id, order, detachPartOrder(db, id, order))
    }

    func endForm(request: Request): Response {
        ok(endSessionConfirmation(db, sessionId(request)))
    }

    func pickupResponse(id: Int64, pickup: JsonObject): Response {
        let (status, code) = match (jsonText(pickup, "status")) {
            case "notified" | "already_delivered" => ("notified", 200u16)
            case "failed" => ("failed", 502u16)
            case _ => ("in_progress", 202u16)
        }
        let summary = jsonOf([("status", JsonString(status))])
        if (status == "failed") {
            summary.put("reason", pickup.get("reason") ?? JsonNull())
        }
        ok(jsonOf([("status", JsonString("ended")), ("sessionId", JsonInt(id)), ("pickup", summary)]), status: code)
    }

    func end(request: Request): Response {
        let id = sessionId(request)
        let body = request.json()
        match (jsonText(body, "action")) {
            case "retry_notification" =>
                let pickup = deliverPickupNotice(db, events, id)
                if (jsonText(pickup, "status") == "not_ended") {
                    throw workspaceError(409, "end_session_not_ended", "Визит ещё не завершён")
                }
                pickupResponse(id, pickup)
            case "end" =>
                let result = endLiveSession(db, id, jsonText(body, "submissionKey"))
                if (jsonText(result, "status") == "already_ended") {
                    throw workspaceError(409, "end_session_already_ended", "Визит уже завершён")
                }
                changed(id)
                if (let Some(reservation) <- integer(result, "reservationId")) {
                    events.publish("booking.updated", reservation)
                }
                pickupResponse(id, deliverPickupNotice(db, events, id))
            case _ => throw workspaceError(400, "end_session_validation_failed", "Invalid request")
        }
    }

    func priceTargets(request: Request): Response {
        let id = sessionId(request)
        if (request.query("scope") != Some("client-orders")) {
            throw workspaceError(400, "part_price_validation_failed", "Invalid request")
        }
        ok(jsonOf([("success", JsonBool(true)), ("targets", clientPriceTargets(db, id))]))
    }

    func prices(request: Request): Response {
        let id = sessionId(request)
        let body = request.json()
        let price = parseAmountMinor(jsonText(body, "price")).map { m: Int64 => m } ??
            if (jsonText(body, "price") == "0") { 0 } else { throw workspaceError(400, "part_price_validation_failed",
                "Invalid request") }
        let targets = jsonObjects(body.get("targets")) |> map { t: JsonObject =>
            let record = integer(t, "recordId") ?? throw workspaceError(400, "part_price_validation_failed", "Invalid request")
            PaymentTarget("part", record.toString(),
                integer(t, "parentId") ?? throw workspaceError(400, "part_price_validation_failed", "Invalid request"))
        } |> collectArray
        if (targets.isEmpty() || targets.size > MAX_PAYMENT_TARGETS) {
            throw workspaceError(400, "part_price_validation_failed", "Invalid request")
        }
        let updated = applySessionPartPrice(db, events, id, price, targets, jsonTruthy(body.get("attachOrders")))
        events.publish("session.updated", id)
        ok(jsonOf([("success", JsonBool(true)), ("updated", updated)]))
    }
}
