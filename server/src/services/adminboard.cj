package carmax_server.services

import std.collection.*
import std.convert.*
import std.sort.*
import std.time.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

public let REPAIR_BOX_NUMBERS: Array<Int64> = [1, 2, 3, 4]
const BOARD_SESSION_LIMIT = 200
const UPCOMING_DAYS = 7
const UNASSIGNED_INTAKE_GRACE_MINUTES = 15
const ARRIVING_LIMIT = 8
const ATTENTION_PART_NAMES = 2
let SOURCING_STATUSES = "('replace_requested', 'must_buy', 'analogs_offered', 'client_picked', 'manual_sourcing')"
let ARRIVED_STATUSES = ["received", "installed"]

public let BOARD_COLUMNS: Array<(String, String, String)> = [("intake", "Приёмка", "Записаны на сегодня, ещё не в боксе"),
    ("diagnostics", "Диагностика", "В боксе, план работ не составлен"),
    ("awaiting_parts", "Ждут запчасти", "Деталь в пути или подбирается"),
    ("in_repair", "В ремонте", "Работы запланированы или идут"), ("ready", "Готово к выдаче", "Проверка качества и выдача")]

func tzLiteral(): String {
    "'${businessTimeZone().replace("'", "''")}'"
}

func todayStartSql(): String {
    "(date_trunc('day', now() at time zone ${tzLiteral()}) at time zone ${tzLiteral()})"
}

func dayBoundSql(dateParam: String, plusDays: Int64): String {
    "((${dateParam}::date + ${plusDays})::timestamp at time zone ${tzLiteral()})"
}

func appointmentSql(): String {
    "(case when r.start_time ~ '^[0-9]{1,2}:[0-9]{2}$' then ((r.date at time zone ${tzLiteral()})::date + " +
        "r.start_time::time) at time zone ${tzLiteral()} else r.date end)"
}

let VISIT_FAMILY = "jsonb_build_object('works', coalesce((select jsonb_agg(jsonb_build_object('id', w.id, " +
    "'workId', w.work_id, 'name', coalesce(nullif(w.service_type, ''), w.description), 'description', w.description, " +
    "'status', w.status, 'cost', w.cost, 'costStatus', w.cost_status, 'paymentMethod', w.payment_method, " +
    "'assignedWorkerId', w.assigned_worker_id, 'assignedWorkerName', aw.name) order by w.id) " +
    "from reservation_repair_works w left join workers aw on aw.id = w.assigned_worker_id where w.reservation_id = r.id), '[]'), " +
    "'parts', coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'orderId', i.part_order_id, 'name', i.name, " +
    "'brand', i.brand, 'article', i.article, 'quantity', i.quantity, 'price', i.price, 'cost', i.vendor_price, " +
    "'status', i.status, 'eta', coalesce(i.delivery_date, i.arrival_date), 'overdue', i.status in ('ordered', 'shipped') " +
    "and coalesce(i.delivery_date, i.arrival_date) < now(), 'supplier', lower(i.source), 'warehouse', i.delivery_label, " +
    "'paid', i.paid, 'paymentMethod', i.payment_method, 'settled', i.settled_by_payment_id is not null) order by i.id) " +
    "from part_order_items i join part_orders o on o.id = i.part_order_id where o.reservation_id = r.id), '[]'), " +
    "'items', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'partNumber', p.part_number, " +
    "'quantity', p.quantity, 'unitPrice', p.unit_price, 'total', p.total_price, 'priceStatus', p.price_status, " +
    "'status', p.status) order by p.id) from reservation_repair_items p join reservation_repair_works w " +
    "on w.id = p.reservation_repair_work_id where w.reservation_id = r.id and not ${MIRRORED_ITEM}), '[]'), " +
    "'orders', coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'ref', o.order_id) order by o.id) " +
    "from part_orders o where o.reservation_id = r.id), '[]'), " +
    "'balance', (select jsonb_build_object('total', v.total, 'paid', v.paid, 'outstanding', v.outstanding, " +
    "'complete', v.complete, 'pendingLines', v.pending_lines, 'cancelled', v.status = 'cancelled', " +
    "'discount', case when v.status <> 'cancelled' and v.discount_percent > 0 and v.labour > 0 then " +
    "jsonb_build_object('percent', v.discount_percent, 'saved', v.discount_saved) end, " +
    "'unspecifiedPaid', v.unspecified_paid) from visit_balances v where v.id = r.id))"

func boardSessionsSql(condition: String): String {
    "select coalesce(jsonb_agg(s.card order by s.created_at, s.id), '[]')::text from (select ls.created_at, ls.id, " +
        "jsonb_build_object('kind', 'session', 'sessionId', ls.id, 'sessionStatus', ls.status, 'source', ls.source, " +
        "'box', ls.box_number, 'worker', case when w.id is not null then jsonb_build_object('id', w.id, 'name', w.name) end, " +
        "'workerStage', (select jsonb_build_object('stage', ev.payload->>'stage', 'by', ev.payload->>'workerName', " +
        "'at', ev.created_at) from session_events ev where ev.session_id = ls.id and ev.type = 'worker_report' " +
        "and ev.payload->>'kind' = 'stage' order by ev.id desc limit 1), " +
        "'crew', coalesce((select jsonb_agg(jsonb_build_object('id', cw.id, 'name', cw.name) order by lsw.id) " +
        "from live_session_workers lsw join workers cw on cw.id = lsw.worker_id where lsw.session_id = ls.id " +
        "and lsw.released_at is null), '[]'), 'reservationId', r.id, 'reservationStatus', r.status, " +
        "'startedAt', ls.created_at, 'endedAt', ls.ended_at, 'dueAt', case when r.id is not null then ${appointmentSql()} end, " +
        "'customer', jsonb_build_object('id', coalesce(r.client_id, ls.user_id), 'name', coalesce(nullif(r.client_name, ''), " +
        "su.name), 'phone', coalesce(nullif(r.client_phone, ''), su.phone)), " +
        "'vehicle', jsonb_build_object('label', coalesce(nullif(concat_ws(' ', r.client_car_make, r.client_car_model, " +
        "r.client_car_year), ''), nullif(concat_ws(' ', c.make, c.model, c.year), '')), " +
        "'plate', coalesce(r.client_car_license_plate, c.license_plate), 'vin', coalesce(nullif(r.client_car_vin, ''), c.vin)), " +
        "'sourcing', (select count(*) from session_parts sp where sp.session_id = ls.id and sp.part_order_item_id is null " +
        "and sp.status in ${SOURCING_STATUSES}), 'family', case when r.id is not null then ${VISIT_FAMILY} end) as card " +
        "from live_sessions ls left join reservations r on r.id = ls.reservation_id left join cars c on c.id = ls.car_id " +
        "left join users su on su.id = ls.user_id left join workers w on w.id = ls.assigned_worker_id where ${condition} " +
        "order by ls.created_at, ls.id limit ${BOARD_SESSION_LIMIT}) s"
}

func boardReservationsSql(condition: String): String {
    "select coalesce(jsonb_agg(s.card order by s.due, s.id), '[]')::text from (select ${appointmentSql()} as due, r.id, " +
        "jsonb_build_object('kind', 'reservation', 'sessionId', null, 'sessionStatus', null, 'source', 'booking', " +
        "'box', null, 'worker', null, 'crew', '[]'::jsonb, 'reservationId', r.id, 'reservationStatus', r.status, " +
        "'startedAt', null, 'endedAt', null, 'dueAt', ${appointmentSql()}, 'duePast', ${appointmentSql()} < now(), " +
        "'dueLate', ${appointmentSql()} < now() - interval '${UNASSIGNED_INTAKE_GRACE_MINUTES} minutes', " +
        "'customer', jsonb_build_object('id', r.client_id, 'name', r.client_name, 'phone', r.client_phone), " +
        "'vehicle', jsonb_build_object('label', nullif(concat_ws(' ', r.client_car_make, r.client_car_model, " +
        "r.client_car_year), ''), 'plate', r.client_car_license_plate, 'vin', nullif(r.client_car_vin, '')), " +
        "'sourcing', 0, 'family', ${VISIT_FAMILY}) as card from reservations r where ${condition} " +
        "order by 1, r.id limit ${BOARD_SESSION_LIMIT}) s"
}

public func deriveBoardColumn(sessionStatus: String, reservationStatus: String, works: Array<JsonObject>,
    parts: Array<JsonObject>, sourcing: Int64): (String, Int64, String) {
    let waiting = parts |> filter { part: JsonObject => !ARRIVED_STATUSES.contains(jsonText(part, "status")) } |> count
    let completed = works |> filter { work: JsonObject => jsonText(work, "status") == "completed" } |> count
    if (sessionStatus == "ended") {
        return ("ready", waiting, "Ремонт завершён, клиент уведомлён о выдаче")
    }
    if (sessionStatus != "active") {
        if (reservationStatus == "in-progress") {
            return (if (works.size > 0 && completed == works.size) { "ready" } else { "in_repair" }, waiting,
                "Визит в работе, но без активной сессии в ремонтном центре")
        }
        return ("intake", waiting, "Ожидает постановки в бокс")
    }
    if (works.size > 0 && completed == works.size && waiting == 0) {
        return ("ready", waiting, "Все работы выполнены — проверка и выдача")
    }
    let running = works |> any { work: JsonObject => jsonText(work, "status") == "in-progress" }
    if (!running && (waiting > 0 || sourcing > 0)) {
        return ("awaiting_parts", waiting,
            if (waiting > 0) { "Ожидается запчастей: ${waiting}" } else { "Подбор запчастей: ${sourcing}" })
    }
    if (works.isEmpty()) {
        return ("diagnostics", waiting, "Работы ещё не внесены")
    }
    ("in_repair", waiting, if (running) { "Работа выполняется" } else { "Работы запланированы" })
}

public func deriveCardStatus(column: String, sessionStatus: String, overdueIntake: Bool, works: Array<JsonObject>,
    waiting: Int64, sourcing: Int64): String {
    match (column) {
        case "intake" => if (overdueIntake) { "late_intake" } else { "awaiting_intake" }
        case "diagnostics" => "inspection"
        case "awaiting_parts" => if (waiting == 0 && sourcing > 0) { "sourcing" } else { "awaiting_delivery" }
        case "in_repair" => if (works |> any { work: JsonObject => jsonText(work, "status") == "in-progress" }) { "working" } else {
            "planned" }
        case "ready" => if (sessionStatus == "ended") { "handover" } else { "quality_check" }
        case _ => "planned"
    }
}

func finishBoardCard(raw: JsonObject): JsonObject {
    let card = without(raw, ["family", "duePast"])
    let family = objectAt(raw.get("family"))
    let works = jsonObjects(family.get("works")).toArray()
    let parts = jsonObjects(family.get("parts")).toArray()
    let sessionStatus = jsonText(raw, "sessionStatus")
    let reservationStatus = jsonText(raw, "reservationStatus")
    let sourcing = integer(raw, "sourcing") ?? 0
    let session = integer(raw, "sessionId")
    let reservation = integer(raw, "reservationId")
    let (column, waiting, reason) = deriveBoardColumn(sessionStatus, reservationStatus, works, parts, sourcing)
    let overdueIntake = session.isNone() && reservationStatus == "scheduled" && jsonTruthy(raw.get("duePast"))
    let active = sessionStatus == "active"
    let flagged = JsonArray()
    for (part in parts) {
        let entry = jsonCopy(part)
        entry.put("flags", jsonOf([("overdue", part.get("overdue") ?? JsonBool(false)), ("blocking", JsonBool(active &&
            ["pending", "ordered", "shipped"].contains(jsonText(part, "status"))))]))
        flagged.add(entry)
    }
    card.put("id", JsonString(match (session) {
        case Some(id) => "s${id}"
        case None => "r${reservation ?? 0}"
    }))
    card.put("ref", JsonString(match (reservation) {
        case Some(id) => "#${id}"
        case None => "С-${session ?? 0}"
    }))
    card.put("column", JsonString(column))
    card.put("reason", JsonString(reason))
    card.put("status", JsonString(deriveCardStatus(column, sessionStatus, overdueIntake, works, waiting, sourcing)))
    card.put("overdueIntake", JsonBool(overdueIntake))
    card.put("waitingParts", JsonInt(waiting))
    card.put("sourcingProposals", JsonInt(sourcing))
    card.put("works", family.get("works") ?? JsonArray())
    card.put("parts", flagged)
    card.put("orders", family.get("orders") ?? JsonArray())
    card.put("balance", family.get("balance") ?? JsonNull())
    card
}

public func repairBoard(db: Db, now!: DateTime = DateTime.now()): JsonObject {
    let sessions = db.json(boardSessionsSql("ls.status = 'active' or (ls.status = 'ended' and ls.ended_at >= ${todayStartSql()})"),
        [])
    let due = db.json(boardReservationsSql("((r.status = 'scheduled' and r.date >= ${todayStartSql()} and r.date < " +
        "${todayStartSql()} + interval '1 day') or r.status = 'in-progress') and not exists (select 1 from live_sessions ls " +
        "where ls.reservation_id = r.id and ls.status = 'active')"), [])
    let cards = ArrayList<JsonObject>()
    for (raw in jsonObjects(sessions)) {
        cards.add(finishBoardCard(raw))
    }
    for (raw in jsonObjects(due)) {
        cards.add(finishBoardCard(raw))
    }
    let extra = db.json("select jsonb_build_object('stale', (select count(*) from reservations r where r.status = 'scheduled' " +
        "and r.date < ${todayStartSql()}), 'workers', coalesce((select jsonb_agg(jsonb_build_object('id', w.id, " +
        "'businessId', w.worker_id, 'name', w.name, 'speciality', w.speciality, 'archived', w.archived_at is not null) " +
        "order by w.name, w.id) from workers w), '[]'), 'upcoming', coalesce((select jsonb_agg(jsonb_build_object(" +
        "'reservationId', r.id, 'at', ${appointmentSql()}, 'startTime', r.start_time, 'status', r.status, " +
        "'customer', jsonb_build_object('id', r.client_id, 'name', r.client_name, 'phone', r.client_phone), " +
        "'vehicle', jsonb_build_object('label', nullif(concat_ws(' ', r.client_car_make, r.client_car_model), ''), " +
        "'plate', r.client_car_license_plate)) order by r.date, r.start_time, r.id) from (select * from reservations r " +
        "where r.status in ('scheduled', 'in-progress') and r.date >= ${todayStartSql()} and r.date < ${todayStartSql()} " +
        "+ interval '${UPCOMING_DAYS + 1} days' order by r.date, r.start_time, r.id limit 300) r), '[]'))::text", []).asObject()
    let workers = JsonArray()
    for (worker in jsonObjects(extra.get("workers"))) {
        let id = integer(worker, "id") ?? 0
        let assigned = cards |> filter { card: JsonObject => jsonText(card, "sessionStatus") == "active" &&
            (integer(objectAt(card.get("worker")), "id") == Some(id) ||
                (jsonObjects(card.get("crew")) |> any { member: JsonObject => integer(member, "id") == Some(id) })) } |> collectArray
        let running = cards |> map { card: JsonObject => jsonObjects(card.get("works")) |> filter { work: JsonObject =>
            jsonText(work, "status") == "in-progress" && integer(work, "assignedWorkerId") == Some(id) } |> count } |>
            fold(0) { sum: Int64, n: Int64 => sum + n }
        let entry = jsonCopy(worker)
        entry.put("activeRepairs", JsonInt(assigned.size))
        entry.put("worksInProgress", JsonInt(running))
        entry.put("repairRefs", stringArray(assigned |> map { card: JsonObject => jsonText(card, "ref") } |> collectArray))
        workers.add(entry)
    }
    let bays = JsonArray()
    for (number in REPAIR_BOX_NUMBERS) {
        let occupants = cards |> filter { card: JsonObject => jsonText(card, "sessionStatus") == "active" &&
            integer(card, "box") == Some(number) } |> map { card: JsonObject => jsonText(card, "id") } |> collectArray
        bays.add(jsonOf([("number", JsonInt(number)), ("name", JsonString("Бокс ${number}")),
            ("cardId", if (occupants.isEmpty()) { JsonNull() } else { JsonString(occupants[0]) }),
            ("cardIds", stringArray(occupants)), ("conflict", JsonBool(occupants.size > 1))]))
    }
    let columns = JsonArray()
    for ((id, title, hint) in BOARD_COLUMNS) {
        columns.add(jsonOf([("id", JsonString(id)), ("title", JsonString(title)), ("hint", JsonString(hint))]))
    }
    let cardArray = JsonArray()
    for (card in cards) {
        cardArray.add(card)
    }
    jsonOf([("columns", columns), ("cards", cardArray), ("workers", workers), ("bays", bays),
        ("staleScheduled", extra.get("stale").getOrThrow()), ("upcoming", extra.get("upcoming").getOrThrow()),
        ("generatedAt", JsonString(now.toString())), ("timeZone", JsonString(businessTimeZone()))])
}

func procurementCounts(db: Db): JsonObject {
    listProcurement(db, OrderFilters(), 0, 1)
}

public func supplierStatus(db: Db): JsonValue {
    db.json("with lines as (select lower(i.source) as code, count(*) as lines from part_order_items i join part_orders o " +
        "on o.id = i.part_order_id where o.purchase_date >= ${todayStartSql()} group by 1), " +
        "auth as (select 'rossko' as code, (select auth_expires from rossko_auth order by updated_at desc limit 1) as expires, " +
        "(select last_refreshed from rossko_auth order by updated_at desc limit 1) as refreshed, " +
        "exists (select 1 from rossko_auth) as known union all select 'alatrade', (select ci_session_expires from alatrade " +
        "order by updated_at desc limit 1), (select updated_at from alatrade order by updated_at desc limit 1), " +
        "exists (select 1 from alatrade) union all select 'shatem', (select x_access_token_expires from shatem_auth " +
        "order by updated_at desc limit 1), (select last_refreshed from shatem_auth order by updated_at desc limit 1), " +
        "exists (select 1 from shatem_auth) union all select 'autotrade', (select cookie_jar_expires from autotrade_auth " +
        "order by updated_at desc limit 1), (select last_refreshed from autotrade_auth order by updated_at desc limit 1), " +
        "exists (select 1 from autotrade_auth)) " +
        "select coalesce(jsonb_agg(jsonb_build_object('code', s.code, 'linesToday', coalesce(l.lines, 0), " +
        "'session', jsonb_build_object('state', case when not coalesce(s.known, false) then 'none' when s.expires is null " +
        "then 'unknown' when s.expires > now() then 'active' else 'expired' end, 'expiresAt', s.expires, " +
        "'refreshedAt', s.refreshed)) order by s.rank, s.code), '[]')::text from (select a.*, 0 as rank from auth a " +
        "union all select l.code, null, null, false, 1 from lines l where l.code not in (select code from auth)) s " +
        "left join lines l on l.code = s.code", [])
}

public func arrivingToday(db: Db): JsonValue {
    db.json("with ${PROCUREMENT_LINES} select coalesce(jsonb_agg(p.json order by p.eta, p.id), '[]')::text from (" +
        "select ${LINE_JSON} as json, l.eta, l.id from lines l where l.status in ('ordered', 'shipped', 'received') " +
        "and l.eta >= ${todayStartSql()} and l.eta < ${todayStartSql()} + interval '1 day' order by l.eta, l.id " +
        "limit ${ARRIVING_LIMIT}) p", [])
}

func cardsIn(board: JsonObject, column: String): Array<JsonObject> {
    jsonObjects(board.get("cards")) |> filter { card: JsonObject => jsonText(card, "column") == column } |> collectArray
}

let STATUS_SHORT = HashMap<String, String>([("pending", "Запрос"), ("ordered", "Заказано"), ("shipped", "В пути"),
    ("received", "Получено"), ("installed", "Установлено")])

func attentionItem(id: String, tone: String, title: String, detail: String, label: String, view: String,
    params: Array<(String, String)>): JsonObject {
    let query = JsonObject()
    for ((key, value) in params) {
        query.put(key, JsonString(value))
    }
    jsonOf([("id", JsonString(id)), ("tone", JsonString(tone)), ("title", JsonString(title)), ("detail", JsonString(detail)),
        ("action", jsonOf([("label", JsonString(label)), ("view", JsonString(view)), ("params", query)]))])
}

func vehicleShort(card: JsonObject, fallback: String): String {
    let vehicle = objectAt(card.get("vehicle"))
    let label = jsonText(vehicle, "label")
    let plate = jsonText(vehicle, "plate")
    "${if (label == "") { fallback } else { label }}${if (plate == "") { "" } else { " ${plate}" }}"
}

public func workspaceDashboard(db: Db, now!: DateTime = DateTime.now()): JsonObject {
    let board = repairBoard(db, now: now)
    let procurement = procurementCounts(db)
    let counts = objectAt(procurement.get("counts"))
    let totals = objectAt(procurement.get("totals"))
    let cards = jsonObjects(board.get("cards"))
    let active = cards |> filter { card: JsonObject => jsonText(card, "sessionStatus") == "active" } |> collectArray
    let ready = cardsIn(board, "ready")
    let intake = cardsIn(board, "intake")
    let attention = JsonArray()
    let overdue = integer(counts, "overdue") ?? 0
    if (overdue > 0) {
        attention.add(attentionItem("overdue-parts", "danger", "Просрочена поставка: ${overdue}",
            "Заказано у поставщика, срок поставки по данным заказа прошёл", "Открыть закупки", "procurement",
            [("status", "overdue")]))
    }
    for (card in active) {
        let blocking = jsonObjects(card.get("parts")) |> filter { part: JsonObject =>
            jsonTruthy(objectAt(part.get("flags")).get("blocking")) } |> collectArray
        if (blocking.isEmpty()) {
            continue
        }
        let names = blocking[0..min(blocking.size, ATTENTION_PART_NAMES)] |> map { part: JsonObject =>
            "${jsonText(part, "name")} · ${STATUS_SHORT.get(jsonText(part, "status")) ?? jsonText(part, "status")}" } |> collectArray
        attention.add(attentionItem("blocking-${jsonText(card, "id")}", "danger", "Ремонт ${jsonText(card, "ref")} ждёт запчасти",
            "${String.join(names, delimiter: "; ")} · ${vehicleShort(card, "автомобиль")}", "Закупки ремонта", "procurement",
            [("repair", jsonScalar(card.get("reservationId")))]))
    }
    for (card in active) {
        if (objectAt(card.get("worker")).size() > 0 || jsonObjects(card.get("crew")).size > 0) {
            continue
        }
        let box = jsonScalar(card.get("box"))
        let label = jsonText(objectAt(card.get("vehicle")), "label")
        attention.add(attentionItem("unassigned-${jsonText(card, "id")}", "warning", "Мастер не назначен — ${jsonText(card, "ref")}",
            "${if (label == "") { "Автомобиль" } else { label }}" +
            "${if (box == "") { "" } else { " · бокс ${box}" }} · ${jsonText(objectAt(card.get("customer")), "name")}",
            "Открыть доску", "repairs", [("card", jsonText(card, "id"))]))
    }
    for (card in intake) {
        if (!jsonTruthy(card.get("overdueIntake")) || !jsonTruthy(card.get("dueLate"))) {
            continue
        }
        let item = attentionItem("intake-${jsonText(card, "id")}", "warning", "Не принят по записи — ${jsonText(card, "ref")}",
            "${jsonText(objectAt(card.get("customer")), "name")} · ${vehicleShort(card, "автомобиль")}", "Принять", "repairs",
            [("card", jsonText(card, "id"))])
        item.put("dueAt", card.get("dueAt") ?? JsonNull())
        attention.add(item)
    }
    let money = db.json("select jsonb_build_object('parts', coalesce((select sum(i.price * i.quantity) from part_order_items i " +
        "join part_orders o on o.id = i.part_order_id where o.purchase_date >= ${todayStartSql()} and o.purchase_date < " +
        "${todayStartSql()} + interval '1 day'), 0), 'labour', coalesce((select sum(w.cost) filter (where w.cost_status = 'final') " +
        "from reservation_repair_works w join reservations r on r.id = w.reservation_id where r.date >= ${todayStartSql()} " +
        "and r.date < ${todayStartSql()} + interval '1 day'), 0), 'estimated', coalesce((select sum(w.cost) filter " +
        "(where w.cost_status = 'estimated') from reservation_repair_works w join reservations r on r.id = w.reservation_id " +
        "where r.date >= ${todayStartSql()} and r.date < ${todayStartSql()} + interval '1 day'), 0), " +
        "'outstanding', coalesce((select sum(outstanding) from document_balances), 0), " +
        "'debtors', (select count(distinct user_id) from document_balances where outstanding > 0))::text", []).asObject()
    let shopFloor = JsonArray()
    for (bay in jsonObjects(board.get("bays"))) {
        let cardId = jsonText(bay, "cardId")
        shopFloor.add(jsonOf([("bay", bay.get("number").getOrThrow()), ("card", (cards |> filter { card: JsonObject =>
            jsonText(card, "id") == cardId } |> first).map { c: JsonObject => (c as JsonValue).getOrThrow() } ?? JsonNull())]))
    }
    let unbayed = JsonArray()
    for (card in active where jsonScalar(card.get("box")) == "") {
        unbayed.add(card)
    }
    let occupied = jsonObjects(board.get("bays")) |> filter { bay: JsonObject => jsonText(bay, "cardId") != "" } |> count
    jsonOf([("generatedAt", JsonString(now.toString())), ("timeZone", JsonString(businessTimeZone())),
        ("metrics", jsonOf([
            ("inRepair", jsonOf([("count", JsonInt(active.size)), ("bays", JsonInt(occupied)),
                ("bayTotal", JsonInt(REPAIR_BOX_NUMBERS.size))])),
            ("awaitingParts", jsonOf([("count", JsonInt(cardsIn(board, "awaiting_parts").size)), ("overdueLines", JsonInt(overdue))])),
            ("inTransit", jsonOf([("lines", counts.get("shipped") ?? JsonInt(0)), ("ordered", counts.get("ordered") ?? JsonInt(0)),
                ("requested", counts.get("pending") ?? JsonInt(0)), ("value", totals.get("inTransit") ?? JsonInt(0))])),
            ("ready", jsonOf([("count", JsonInt(ready.size)), ("endedToday", JsonInt(ready |> filter { card: JsonObject =>
                jsonText(card, "sessionStatus") == "ended" } |> count))])),
            ("revenueToday", jsonOf([("total", JsonFloat(number(money, "parts") + number(money, "labour"))),
                ("parts", money.get("parts").getOrThrow()), ("labour", money.get("labour").getOrThrow()),
                ("estimatedLabour", money.get("estimated").getOrThrow())])),
            ("receivable", jsonOf([("outstanding", money.get("outstanding").getOrThrow()),
                ("customers", money.get("debtors").getOrThrow()), ("overdueAvailable", JsonBool(false))]))])),
        ("attention", attention), ("shopFloor", shopFloor), ("unbayed", unbayed), ("workers", board.get("workers").getOrThrow()),
        ("arriving", arrivingToday(db)), ("suppliers", supplierStatus(db)),
        ("staleScheduled", board.get("staleScheduled").getOrThrow()),
        ("badges", jsonOf([("repairs", JsonInt(active.size + intake.size)),
            ("procurement", JsonInt((integer(counts, "pending") ?? 0) + overdue))]))])
}

func lockActiveSession(db: Db, sessionId: Int64): JsonObject {
    let session = match (db.json("select jsonb_build_object('status', status, 'worker', assigned_worker_id)::text " +
        "from live_sessions where id = $1::int for update", [sessionId.toString()])) {
        case found: JsonObject => found
        case _ => throw workspaceError(404, "not_found", "Ремонт не найден")
    }
    if (jsonText(session, "status") != "active") {
        throw workspaceError(409, "session_not_active", "Ремонт уже завершён")
    }
    session
}

func activeWorker(db: Db, workerId: Int64): JsonObject {
    let worker = match (db.json("select jsonb_build_object('id', id, 'name', name, 'archived', archived_at is not null)::text " +
        "from workers where id = $1::int", [workerId.toString()])) {
        case found: JsonObject => found
        case _ => throw workspaceError(404, "worker_not_found", "Мастер не найден")
    }
    if (jsonTruthy(worker.get("archived"))) {
        throw workspaceError(409, "worker_archived", "Мастер в архиве")
    }
    worker
}

public func assignSessionWorker(db: Db, action: String, sessionId: Int64, workerId: Int64, actor: String): JsonObject {
    let session = lockActiveSession(db, sessionId)
    let changed = match (action) {
        case "assign_worker" =>
            let worker = activeWorker(db, workerId)
            let moved = integer(session, "worker") != Some(workerId)
            if (moved) {
                db.query("update live_sessions set assigned_worker_id = $2::int, updated_at = now() where id = $1::int",
                    [sessionId.toString(), workerId.toString()])
                db.query("insert into session_events (session_id, direction, type, payload) values ($1::int, 'admin', " +
                    "'worker_assigned', jsonb_build_object('workerId', $2::int, 'workerName', $3::text))",
                    [sessionId.toString(), workerId.toString(), jsonText(worker, "name")])
            }
            moved
        case "share_worker" =>
            activeWorker(db, workerId)
            integer(session, "worker") != Some(workerId) && !db.query("insert into live_session_workers (session_id, worker_id, " +
                "assigned_by) values ($1::int, $2::int, $3) on conflict (session_id, worker_id) where released_at is null " +
                "do nothing returning id::text", [sessionId.toString(), workerId.toString(), actor]).isEmpty()
        case "unshare_worker" => !db.query("update live_session_workers set released_at = now(), released_by = $3 " +
            "where session_id = $1::int and worker_id = $2::int and released_at is null returning id::text",
            [sessionId.toString(), workerId.toString(), actor]).isEmpty()
        case _ => throw workspaceError(400, "invalid_request", "Неверный запрос")
    }
    jsonOf([("sessionId", JsonInt(sessionId)), ("workerId", JsonInt(workerId)), ("changed", JsonBool(changed))])
}

let METHOD_LABELS = HashMap<String, String>([("cash", "Наличные"), ("bank", "Банк"), ("kaspi", "Kaspi"),
    ("unrecorded", "способ не записан")])
let PAYMENT_STATE_RU = HashMap<String, String>([("unpaid", "Не оплачено"), ("partial", "Частично оплачено"),
    ("paid", "Оплачено"), ("none", "Нет начислений")])

func addMethod(methods: JsonArray, method: String, amount: Float64, at!: ?JsonValue = None): Unit {
    if (amount > 0.0) {
        methods.add(jsonOf([("method", JsonString(method)), ("label", JsonString(METHOD_LABELS.get(method) ?? method)),
            ("amount", JsonFloat(amount)), ("at", at ?? JsonNull())]))
    }
}

func cardMoney(balance: JsonObject, methods: JsonArray): JsonObject {
    let total = number(balance, "total")
    let paid = min(number(balance, "paid"), total)
    let state = if (jsonTruthy(balance.get("cancelled")) || total <= 0.0) { "none" } else if (paid <= 0.0) { "unpaid" } else if (
        paid >= total) { "paid" } else { "partial" }
    let money = without(balance, ["unspecifiedPaid"])
    money.put("state", JsonString(state))
    money.put("stateLabel", JsonString(PAYMENT_STATE_RU.get(state) ?? state))
    money.put("methods", methods)
    money
}

func lineEntry(kind: String, id: String, source: ?String, brand: String, article: String, name: String, quantity: Int64,
    unitPrice: JsonValue, unitCost: JsonValue, status: String): JsonObject {
    jsonOf([("kind", JsonString(kind)), ("id", JsonString(id)), ("source", jsonOrNull(source)),
        ("brand", jsonOrNull(if (brand == "") { None } else { brand })),
        ("article", jsonOrNull(if (article == "") { None } else { article })), ("name", JsonString(name)),
        ("quantity", JsonInt(quantity)), ("unitPrice", unitPrice), ("unitCost", unitCost), ("status", JsonString(status))])
}

func partLine(part: JsonObject): JsonObject {
    let source = joined([vendorLabel(jsonText(part, "supplier")), jsonText(part, "warehouse")])
    lineEntry("part", "poi:${jsonScalar(part.get("id"))}", if (source == "") { None } else { source }, jsonText(part, "brand"),
        jsonText(part, "article"), jsonText(part, "name"), integer(part, "quantity") ?? 0, part.get("price") ?? JsonNull(),
        part.get("cost") ?? JsonNull(), jsonText(part, "status"))
}

public func visitLines(family: JsonObject): JsonArray {
    let lines = JsonArray()
    for (part in jsonObjects(family.get("parts"))) {
        lines.add(partLine(part))
    }
    for (item in jsonObjects(family.get("items"))) {
        let partNumber = jsonText(item, "partNumber")
        let fromStock = partNumber.startsWith("stock:")
        let quantity = integer(item, "quantity") ?? 0
        let unit: JsonValue = if (jsonText(item, "priceStatus") == "pending") {
            JsonNull()
        } else if (let Some(value) <- item.get("unitPrice")) {
            value
        } else if (quantity > 0) {
            JsonFloat(number(item, "total") / Float64(quantity))
        } else {
            JsonNull()
        }
        lines.add(lineEntry("part", "rri:${jsonScalar(item.get("id"))}", if (fromStock) { "склад" } else { None },
            "", if (fromStock) { "" } else { partNumber }, jsonText(item, "name"), quantity, unit, JsonNull(), jsonText(item, "status")))
    }
    for (work in jsonObjects(family.get("works"))) {
        let name = jsonText(work, "name")
        lines.add(lineEntry("work", "work:${jsonScalar(work.get("id"))}", None, "", "", if (name == "") { "Работа" } else { name },
            1, if (jsonText(work, "costStatus") == "pending") { JsonNull() } else { work.get("cost") ?? JsonNull() },
            JsonNull(), jsonText(work, "status")))
    }
    lines
}

let ORDER_STAGE_LABELS = HashMap<String, String>([("pending", "Запрос · не закуплено"), ("ordered", "Заказано у поставщика"),
    ("in_transit", "В пути"), ("partial", "Частично получено"), ("received", "Получено")])

func orderState(parts: Array<JsonObject>): String {
    let arrived = parts |> filter { part: JsonObject => ARRIVED_STATUSES.contains(jsonText(part, "status")) } |> count
    if (parts.isEmpty()) {
        "pending"
    } else if (arrived == parts.size) {
        "received"
    } else if (arrived > 0) {
        "partial"
    } else if (parts |> any { part: JsonObject => jsonText(part, "status") == "shipped" }) {
        "in_transit"
    } else if (parts |> any { part: JsonObject => jsonText(part, "status") == "ordered" }) {
        "ordered"
    } else {
        "pending"
    }
}

let DAY_SQL = "with bounds as (select ${dayBoundSql("$1", 0)} as day_start, ${dayBoundSql("$1", 1)} as day_end), " +
    "relevant as (select coalesce('r' || ls.reservation_id::text, 's' || ls.id::text) as repair_key from live_sessions ls, bounds b " +
    "where ls.created_at < b.day_end and (ls.status = 'active' or ls.ended_at >= b.day_start) " +
    "union select 'r' || po.reservation_id::text from part_orders po, bounds b where po.reservation_id is not null " +
    "and po.purchase_date >= b.day_start and po.purchase_date < b.day_end), " +
    "repairs as (select k.repair_key, (select coalesce(jsonb_agg(jsonb_build_object('id', ls.id, 'status', ls.status, " +
    "'createdAt', ls.created_at, 'endedAt', ls.ended_at, 'box', ls.box_number, 'worker', w.name, " +
    "'vehicle', jsonb_build_object('make', c.make, 'model', c.model, 'year', c.year, 'plate', c.license_plate, 'vin', c.vin), " +
    "'customer', jsonb_build_object('name', su.name, 'phone', su.phone), 'crew', coalesce((select jsonb_agg(cw.name order by lsw.id) " +
    "from live_session_workers lsw join workers cw on cw.id = lsw.worker_id where lsw.session_id = ls.id), '[]')) " +
    "order by ls.id), '[]') from live_sessions ls left join workers w on w.id = ls.assigned_worker_id " +
    "left join cars c on c.id = ls.car_id left join users su on su.id = ls.user_id " +
    "where coalesce('r' || ls.reservation_id::text, 's' || ls.id::text) = k.repair_key) as sessions, " +
    "(select jsonb_build_object('id', r.id, 'status', r.status, 'name', r.client_name, 'phone', r.client_phone, " +
    "'dueAt', ${appointmentSql()}, 'vehicle', jsonb_build_object('make', r.client_car_make, 'model', r.client_car_model, " +
    "'year', r.client_car_year, 'plate', r.client_car_license_plate, 'vin', nullif(r.client_car_vin, '')), " +
    "'family', ${VISIT_FAMILY}, 'ledger', coalesce((select jsonb_agg(jsonb_build_object('amount', a.amount, " +
    "'method', p.method, 'at', p.paid_at) order by p.paid_at, a.id) from customer_payment_allocations a join customer_payments p " +
    "on p.id = a.payment_id where a.reservation_id = r.id), '[]')) from reservations r " +
    "where k.repair_key = 'r' || r.id::text) as visit from (select distinct repair_key from relevant) k), " +
    "orders as (select po.id, jsonb_build_object('id', po.id, 'ref', po.order_id, 'at', po.purchase_date, " +
    "'completedAt', po.completed_at, 'origin', po.origin, 'name', u.name, 'phone', u.phone, " +
    "'parts', coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'name', i.name, 'brand', i.brand, 'article', i.article, " +
    "'quantity', i.quantity, 'price', i.price, 'cost', i.vendor_price, 'status', i.status, 'supplier', lower(i.source), " +
    "'warehouse', i.delivery_label, 'paid', i.paid, 'paymentMethod', i.payment_method, 'settled', i.settled_by_payment_id is not null, " +
    "'handedOverAt', i.handed_over_at, 'vin', i.vin, 'vehicle', (select jsonb_build_object('make', c.make, 'model', c.model, " +
    "'year', c.year, 'plate', c.license_plate) from cars c where i.vin is not null and upper(c.vin) = upper(i.vin) " +
    "and c.user_id = po.user_id order by c.id limit 1)) order by i.id) from part_order_items i where i.part_order_id = po.id), '[]'), " +
    "'balance', (select jsonb_build_object('total', b.total, 'paid', b.paid, 'outstanding', b.outstanding, 'complete', true, " +
    "'pendingLines', 0, 'cancelled', false) from order_balances b where b.id = po.id), " +
    "'ledger', coalesce((select jsonb_agg(jsonb_build_object('amount', a.amount, 'method', p.method, 'at', p.paid_at) " +
    "order by p.paid_at, a.id) from customer_payment_allocations a join customer_payments p on p.id = a.payment_id " +
    "where a.part_order_id = po.id), '[]')) as json from part_orders po join users u on u.id = po.user_id, bounds b " +
    "where po.reservation_id is null and po.purchase_date >= b.day_start and po.purchase_date < b.day_end) " +
    "select jsonb_build_object('start', (select day_start from bounds), 'end', (select day_end from bounds), " +
    "'repairs', coalesce((select jsonb_agg(jsonb_build_object('key', repair_key, 'sessions', sessions, 'visit', visit) " +
    "order by repair_key) from repairs), '[]'), 'orders', coalesce((select jsonb_agg(json order by id) from orders), '[]'))::text"

func dayVehicle(raw: JsonObject): JsonObject {
    jsonOf([("label", jsonOrNull(Some(joined([jsonText(raw, "make"), jsonText(raw, "model"), jsonScalar(raw.get("year"))],
        delimiter: " ")).flatMap { s: String => if (s == "") { None<String> } else { Some(s) } })),
        ("plate", raw.get("plate") ?? JsonNull()), ("vin", raw.get("vin") ?? JsonNull())])
}

func ledgerMethods(ledger: ?JsonValue, methods: JsonArray): Float64 {
    var total = 0.0
    for (entry in jsonObjects(ledger)) {
        total += number(entry, "amount")
        addMethod(methods, jsonText(entry, "method"), number(entry, "amount"), at: entry.get("at"))
    }
    total
}

func columnTitle(id: String): String {
    for ((column, title, _) in BOARD_COLUMNS) {
        if (column == id) {
            return title
        }
    }
    id
}

func dayRepair(raw: JsonObject, dayStart: String): ?JsonObject {
    let sessions = jsonObjects(raw.get("sessions")).toArray()
    let visit = objectAt(raw.get("visit"))
    let reservation = integer(visit, "id")
    if (jsonText(raw, "key").startsWith("r") && reservation.isNone()) {
        return None
    }
    if (jsonText(visit, "status") == "cancelled") {
        return None
    }
    let family = objectAt(visit.get("family"))
    let active = sessions |> filter { s: JsonObject => jsonText(s, "status") == "active" } |> first
    let ended = sessions |> filter { s: JsonObject => jsonText(s, "status") == "ended" && instantText(s.get("endedAt")) != "" } |>
        collectArray
    sort(ended, by: { a: JsonObject, b: JsonObject => instantText(b.get("endedAt")).compare(instantText(a.get("endedAt"))) },
        stable: true)
    let current = if (active.isSome()) { active } else { ended |> first }
    let arrivedAt = if (sessions.isEmpty()) {
        instantText(visit.get("dueAt"))
    } else {
        (sessions |> map { s: JsonObject => instantText(s.get("createdAt")) } |> collectArray) |> fold("") { low: String, at: String =>
            if (low == "" || at < low) { at } else { low } }
    }
    let group = if (active.isSome() || ended.isEmpty()) { "unfinished" } else { "completed" }
    let (column, _, _) = deriveBoardColumn(current.map { s: JsonObject => jsonText(s, "status") } ?? "", jsonText(visit, "status"),
        jsonObjects(family.get("works")).toArray(), jsonObjects(family.get("parts")).toArray(), 0)
    let stage = if (sessions.isEmpty()) {
        "Автомобиль ещё не принят"
    } else if (group == "completed") {
        "Завершён"
    } else {
        columnTitle(column)
    }
    let sessionVehicle = current.map { s: JsonObject => objectAt(s.get("vehicle")) } ?? JsonObject()
    let visitVehicle = objectAt(visit.get("vehicle"))
    let vehicle = if (reservation.isSome()) { dayVehicle(visitVehicle) } else { dayVehicle(sessionVehicle) }
    let customer = if (reservation.isSome()) {
        jsonOf([("name", visit.get("name") ?? JsonNull()), ("phone", visit.get("phone") ?? JsonNull())])
    } else {
        current.map { s: JsonObject => objectAt(s.get("customer")) } ?? JsonObject()
    }
    let workers = ArrayList<String>()
    let addWorker = { name: String =>
        if (name != "" && !workers.contains(name)) {
            workers.add(name)
        }
    }
    if (let Some(session) <- current) {
        addWorker(jsonText(session, "worker"))
    }
    for (session in sessions) {
        for (name in jsonArrayOf(session.get("crew"))) {
            addWorker(jsonScalar(name))
        }
    }
    for (work in jsonObjects(family.get("works"))) {
        addWorker(jsonText(work, "assignedWorkerName"))
    }
    let money: JsonValue = if (reservation.isSome()) {
        let methods = JsonArray()
        let ledger = ledgerMethods(visit.get("ledger"), methods)
        var cash = 0.0
        var kaspi = 0.0
        for (work in jsonObjects(family.get("works"))) {
            match (jsonText(work, "paymentMethod")) {
                case "cash" => cash += number(work, "cost")
                case "kaspi" => kaspi += number(work, "cost")
                case _ => ()
            }
        }
        var unspecified = number(objectAt(family.get("balance")), "unspecifiedPaid")
        for (part in jsonObjects(family.get("parts")) where jsonTruthy(part.get("paid"))) {
            let amount = number(part, "price") * Float64(integer(part, "quantity") ?? 0)
            match (jsonText(part, "paymentMethod")) {
                case "cash" => cash += amount
                case "kaspi" => kaspi += amount
                case _ => unspecified += amount
            }
        }
        addMethod(methods, "cash", cash)
        addMethod(methods, "kaspi", kaspi)
        addMethod(methods, "unrecorded", unspecified - ledger)
        cardMoney(objectAt(family.get("balance")), methods)
    } else {
        JsonNull()
    }
    let completedAt = if (active.isNone() && !ended.isEmpty()) { ended[0].get("endedAt") ?? JsonNull() } else { JsonNull() }
    jsonOf([("key", JsonString(jsonText(raw, "key"))), ("kind", JsonString("repair")),
        ("ref", JsonString(match (reservation) {
            case Some(id) => "#${id}"
            case None => "С-${current.flatMap { s: JsonObject => integer(s, "id") } ?? 0}"
        })), ("reservationId", jsonIdOrNull(reservation)),
        ("sessionId", jsonIdOrNull(current.flatMap { s: JsonObject => integer(s, "id") })), ("group", JsonString(group)),
        ("stage", JsonString(stage)), ("reopened", JsonBool(active.isSome() && !ended.isEmpty())),
        ("arrivedAt", if (arrivedAt == "") { JsonNull() } else { JsonString(arrivedAt) }), ("completedAt", completedAt),
        ("at", JsonString(if (arrivedAt != "" && arrivedAt > dayStart) { arrivedAt } else { dayStart })),
        ("vehicle", vehicle), ("customer", customer), ("workers", stringArray(workers.toArray())),
        ("box", current.flatMap { s: JsonObject => s.get("box") } ?? JsonNull()), ("lines", visitLines(family)),
        ("orders", family.get("orders") ?? JsonArray()), ("money", money)])
}

func dayOrder(raw: JsonObject): JsonObject {
    let parts = jsonObjects(raw.get("parts")).toArray()
    let ref = "Заказ №${jsonScalar(raw.get("ref"))}"
    let archived = instantText(raw.get("completedAt")) != "" && !parts.isEmpty() &&
        (parts |> all { part: JsonObject => instantText(part.get("handedOverAt")) != "" })
    let withVehicle = parts |> filter { part: JsonObject => jsonText(part, "vin") != "" } |> first
    let lines = JsonArray()
    for (part in parts) {
        lines.add(partLine(part))
    }
    let methods = JsonArray()
    ledgerMethods(raw.get("ledger"), methods)
    var cash = 0.0
    var kaspi = 0.0
    var unrecorded = 0.0
    for (part in parts where jsonTruthy(part.get("paid")) && !jsonTruthy(part.get("settled"))) {
        let amount = number(part, "price") * Float64(integer(part, "quantity") ?? 0)
        match (jsonText(part, "paymentMethod")) {
            case "cash" => cash += amount
            case "kaspi" => kaspi += amount
            case _ => unrecorded += amount
        }
    }
    addMethod(methods, "cash", cash)
    addMethod(methods, "kaspi", kaspi)
    addMethod(methods, "unrecorded", unrecorded)
    let handed = parts |> filter { part: JsonObject => instantText(part.get("handedOverAt")) != "" } |> count
    let vehicle = withVehicle.map { part: JsonObject =>
        let found = dayVehicle(objectAt(part.get("vehicle")))
        found.put("vin", part.get("vin") ?? JsonNull())
        found
    } ?? jsonOf([("label", JsonNull()), ("plate", JsonNull()), ("vin", JsonNull())])
    let origin = jsonText(raw, "origin")
    jsonOf([("key", JsonString("o${jsonScalar(raw.get("id"))}")), ("kind", JsonString("order")), ("ref", JsonString(ref)),
        ("title", JsonString(ref)), ("arrivedLabel", JsonString("оформлен")), ("reservationId", JsonNull()),
        ("orderId", raw.get("id") ?? JsonNull()), ("sessionId", JsonNull()),
        ("group", JsonString(if (archived) { "orderCompleted" } else { "order" })),
        ("stage", JsonString(ORDER_STAGE_LABELS.get(orderState(parts)) ?? "")),
        ("handover", JsonString(if (handed == 0) { "none" } else if (handed == parts.size) { "all" } else { "partial" })),
        ("origin", JsonString(ORIGIN_LABELS.get(if (origin == "") { "unknown" } else { origin }) ?? origin)),
        ("reopened", JsonBool(false)), ("arrivedAt", raw.get("at") ?? JsonNull()), ("at", raw.get("at") ?? JsonNull()),
        ("completedAt", raw.get("completedAt") ?? JsonNull()), ("vehicle", vehicle),
        ("customer", jsonOf([("name", raw.get("name") ?? JsonNull()), ("phone", raw.get("phone") ?? JsonNull())])),
        ("workers", JsonArray()), ("box", JsonNull()), ("lines", lines),
        ("money", cardMoney(objectAt(raw.get("balance")), methods))])
}

public func collectDay(db: Db, date: String, now!: DateTime = DateTime.now()): JsonObject {
    if (!isIsoDate(date)) {
        throw workspaceError(400, "invalid_date", "Дата должна быть в формате ГГГГ-ММ-ДД")
    }
    let raw = try {
        db.json(DAY_SQL, [date]).asObject()
    } catch (_: PgError) {
        throw workspaceError(400, "invalid_date", "Дата должна быть в формате ГГГГ-ММ-ДД")
    }
    let dayStart = instantText(raw.get("start"))
    let repairs = ArrayList<JsonObject>()
    for (entry in jsonObjects(raw.get("repairs"))) {
        if (let Some(card) <- dayRepair(entry, dayStart)) {
            repairs.add(card)
        }
    }
    let orders = jsonObjects(raw.get("orders")) |> map { entry: JsonObject => dayOrder(entry) } |> collectArrayList
    let byAt = { a: JsonObject, b: JsonObject =>
        let left = instantText(a.get("at"))
        let right = instantText(b.get("at"))
        if (left != right) { left.compare(right) } else { jsonText(a, "key").compare(jsonText(b, "key")) }
    }
    sort(repairs, by: byAt, stable: true)
    sort(orders, by: byAt, stable: true)
    let cards = ArrayList<JsonObject>(repairs)
    cards.add(all: orders)
    sort(cards, by: byAt, stable: true)
    var total = 0.0
    var paid = 0.0
    var outstanding = 0.0
    var incomplete = 0
    let byMethod = ArrayList<(String, Float64)>()
    for (card in cards) {
        let money = objectAt(card.get("money"))
        if (money.size() == 0) {
            continue
        }
        total += number(money, "total")
        paid += number(money, "paid")
        outstanding += number(money, "outstanding")
        if (!jsonTruthy(money.get("complete"))) {
            incomplete += 1
        }
        for (entry in jsonObjects(money.get("methods"))) {
            let method = jsonText(entry, "method")
            match (byMethod |> enumerate |> filter { pair: (Int64, (String, Float64)) => pair[1][0] == method } |> first) {
                case Some((index, (_, sum))) => byMethod[index] = (method, sum + number(entry, "amount"))
                case None => byMethod.add((method, number(entry, "amount")))
            }
        }
    }
    let methods = JsonArray()
    for ((method, amount) in byMethod) {
        methods.add(jsonOf([("method", JsonString(method)), ("label", JsonString(METHOD_LABELS.get(method) ?? method)),
            ("amount", JsonFloat(amount))]))
    }
    let toArray = { list: ArrayList<JsonObject> =>
        let out = JsonArray()
        for (item in list) {
            out.add(item)
        }
        out
    }
    jsonOf([("date", JsonString(date)), ("generatedAt", JsonString(now.toString())),
        ("timeZone", JsonString(businessTimeZone())), ("start", raw.get("start").getOrThrow()), ("end", raw.get("end").getOrThrow()),
        ("cards", toArray(cards)), ("repairs", toArray(repairs)), ("orders", toArray(orders)),
        ("totals", jsonOf([("cards", JsonInt(cards.size)), ("repairs", JsonInt(repairs.size)), ("orders", JsonInt(orders.size)),
            ("total", JsonFloat(total)), ("paid", JsonFloat(paid)), ("outstanding", JsonFloat(outstanding)),
            ("incomplete", JsonInt(incomplete)), ("methods", methods)]))])
}

public func businessToday(): String {
    describeBusinessNow().date
}

let DAY_CSV_HEADER = ["Раздел", "Карточка", "Этап", "Клиент", "Телефон", "Автомобиль", "Госномер", "Позиция", "Тип", "Кол-во",
    "Цена, ₸", "Себестоимость, ₸", "Источник", "Статус", "Итого по карточке, ₸", "Оплачено, ₸", "Остаток, ₸"]

public func dayCsv(day: JsonObject): String {
    let rows = ArrayList<Array<String>>()
    for (card in jsonObjects(day.get("cards"))) {
        let section = if (jsonText(card, "kind") == "repair") { "Ремонт" } else { "Заказ без ремонта" }
        let customer = objectAt(card.get("customer"))
        let vehicle = objectAt(card.get("vehicle"))
        let money = objectAt(card.get("money"))
        for (line in jsonObjects(card.get("lines"))) {
            rows.add([section, jsonText(card, "ref"), jsonText(card, "stage"), jsonText(customer, "name"),
                jsonText(customer, "phone"), jsonText(vehicle, "label"), jsonText(vehicle, "plate"), jsonText(line, "name"),
                if (jsonText(line, "kind") == "work") { "работа" } else { "деталь" }, jsonScalar(line.get("quantity")),
                jsonScalar(line.get("unitPrice")), jsonScalar(line.get("unitCost")), jsonText(line, "source"),
                jsonText(line, "status"), jsonScalar(money.get("total")), jsonScalar(money.get("paid")),
                jsonScalar(money.get("outstanding"))])
        }
    }
    csvOf(DAY_CSV_HEADER, rows)
}

public class AdminBoard {
    public AdminBoard(let db: Db, let auth: Auth, let events: Events) {}

    public func register(router: Router): Unit {
        router.get("/api/admin/workspace/dashboard", dashboard)
        router.get("/api/admin/workspace/general", general)
        router.get("/api/admin/workspace/orders/daily-report", dailyReport)
        router.get("/api/admin/workspace/repairs", repairs)
        router.post("/api/admin/workspace/repairs", assign)
    }

    func dashboard(request: Request): Response {
        auth.requireAdmin(request)
        ok(workspaceDashboard(db))
    }

    func general(request: Request): Response {
        auth.requireAdmin(request)
        let today = businessToday()
        ok(jsonOf([("day", collectDay(db, request.query("date") ?? today)), ("today", JsonString(today))]))
    }

    func dailyReport(request: Request): Response {
        auth.requireAdmin(request)
        let date = request.query("date") ?? businessToday()
        Response(200, dayCsv(collectDay(db, date)), headers: [("Content-Type", "text/csv; charset=utf-8"),
            ("Content-Disposition", "attachment; filename=\"carmax-day-${date}.csv\""), ("Cache-Control", "private, no-store")])
    }

    func repairs(request: Request): Response {
        auth.requireAdmin(request)
        ok(repairBoard(db))
    }

    func assign(request: Request): Response {
        let session = auth.requireAdmin(request)
        let body = request.json()
        let action = jsonText(body, "action")
        let sessionId = positiveId(jsonScalar(body.get("sessionId"))) ?? throw workspaceError(400, "invalid_request", "Неверный запрос")
        let workerId = positiveId(jsonScalar(body.get("workerId"))) ?? throw workspaceError(400, "invalid_request", "Неверный запрос")
        let actor = adminActor(session)
        let (_, result) = runAudited(db, AuditedMutation(actor, "repair.${action}", "live_session", jsonText(body, "submissionKey"),
            jsonOf([("sessionId", JsonInt(sessionId)), ("workerId", JsonInt(workerId))]))) {
            (sessionId.toString(), assignSessionWorker(db, action, sessionId, workerId, actor))
        }
        events.publish("session.updated", sessionId)
        ok(objectAt(result))
    }
}

func without(source: JsonObject, keys: Array<String>): JsonObject {
    let out = JsonObject()
    for ((key, value) in source.getFields()) {
        if (!keys.contains(key)) {
            out.put(key, value)
        }
    }
    out
}
