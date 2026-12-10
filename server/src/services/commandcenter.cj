package carmax_server.services

import std.collection.*
import std.convert.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

const BOOKING_PAGE_LIMIT = 20
const MAX_BOOKING_PAGE = 50
const MAX_BOOKING_SEARCH = 64
const TODAY_ORDER_LIMIT = 100
const MAX_DASHBOARD_SESSIONS = 12
const MAX_RECENT_ORDERS = 8
const MAX_WORKER_WORKS = 25
const MAX_LEDGER_ROWS = 600
const BOOKING_PHONE_DIGITS = 3
let BOOKING_SORTS = ["date", "status", "client", "vin"]
let BOOKING_STATUSES = ["scheduled", "in-progress", "completed", "cancelled", "overdue"]
let DASHBOARD_PERIODS: Array<(String, Int64)> = [("today", 1), ("week", 7), ("month", 30), ("all", 0)]

func bookingSummary(): String {
    "jsonb_build_object('id', r.id, 'appointmentAt', ${appointmentSql()}, 'status', r.status, 'isOverdue', r.status = " +
        "'scheduled' and ${appointmentSql()} < now(), 'client', jsonb_build_object('name', r.client_name, 'phone', " +
        "r.client_phone), 'car', jsonb_build_object('color', r.client_car_color, 'make', r.client_car_make, 'model', " +
        "r.client_car_model, 'year', r.client_car_year), 'estimate', ${VISIT_ESTIMATE}, 'payment', ${VISIT_PAYMENT})"
}

public func todayBookings(db: Db, day!: ?String = None): JsonObject {
    let date = match (day) {
        case Some(value) where isIsoDate(value) => "'${value}'::date"
        case _ => "(now() at time zone ${tzLiteral()})::date"
    }
    db.json("select jsonb_build_object('active', coalesce(jsonb_agg(b.json order by b.rank, b.at) filter (where b.status in " +
        "('in-progress', 'scheduled')), '[]'), 'completed', coalesce(jsonb_agg(b.json order by b.at) filter (where b.status = " +
        "'completed'), '[]'))::text from (select ${bookingSummary()} as json, r.status, ${appointmentSql()} as at, case when " +
        "r.status = 'in-progress' then 0 else 1 end as rank from reservations r where (r.date at time zone ${tzLiteral()})::date = " +
        "${date} and r.status <> 'cancelled') b", []).asObject()
}

public struct BookingQuery {
    public BookingQuery(public let offset: Int64, public let limit: Int64, public let search: String, public let sort: String,
        public let direction: String, public let status: String) {}
}

func bookingOrder(sort: String, direction: String): String {
    let day = "(r.date at time zone ${tzLiteral()})::date"
    match (sort) {
        case "status" => "case r.status when 'in-progress' then 0 when 'scheduled' then 1 when 'completed' then 2 else 3 end " +
            "${direction}, ${day} desc, r.start_time desc, r.id desc"
        case "client" => "r.client_name ${direction}, ${day} desc, r.id desc"
        case "vin" => "r.client_car_vin ${direction}, ${day} desc, r.id desc"
        case _ => "${day} ${direction}, r.start_time ${direction}, r.id desc"
    }
}

public func bookingsPage(db: Db, query: BookingQuery): JsonObject {
    let params = SqlParams([])
    let term = String(query.search.trimAscii().toRuneArray()[..min(query.search.trimAscii().toRuneArray().size, MAX_BOOKING_SEARCH)])
    let searchWhere = if (term == "") { "true" } else {
        let pattern = params.bind("%${escapeLike(term)}%")
        let columns = ["client_name", "client_phone", "client_email", "client_car_vin", "client_car_license_plate",
            "client_car_make", "client_car_model", "reservation_id"] |> map { c: String => "r.${c} ilike ${pattern}" } |> collectArray
        let digits = digitsOf(term)
        let phone = if (digits.size >= BOOKING_PHONE_DIGITS) {
            [" or regexp_replace(r.client_phone, '[^0-9]', '', 'g') like ${params.bind("%${digits}%")}"] } else { [""] }
        "(${String.join(columns, delimiter: " or ")}${phone[0]})"
    }
    let overdue = "(r.status = 'scheduled' and ${appointmentSql()} < now())"
    let statusWhere = match (query.status) {
        case "all" => "true"
        case "overdue" => overdue
        case value => "r.status = ${params.bind(value)}"
    }
    let direction = if (query.direction != "") { query.direction } else if (query.sort == "date") { "desc" } else { "asc" }
    let limit = min(query.limit, MAX_BOOKING_PAGE)
    let rows = jsonObjects(db.json("select coalesce(jsonb_agg(b.json order by b.n), '[]')::text from (select ${bookingSummary()} || " +
        "jsonb_build_object('reservationCode', r.reservation_id, 'client', jsonb_build_object('name', r.client_name, 'phone', " +
        "r.client_phone, 'email', r.client_email), 'car', jsonb_build_object('color', r.client_car_color, 'make', " +
        "r.client_car_make, 'model', r.client_car_model, 'year', r.client_car_year, 'vin', r.client_car_vin, 'licensePlate', " +
        "r.client_car_license_plate)) as json, row_number() over (order by ${bookingOrder(query.sort, direction)}) as n from " +
        "reservations r where ${searchWhere} and ${statusWhere} order by ${bookingOrder(query.sort, direction)} limit " +
        "${limit + 1} offset ${query.offset}) b", params.array()))
    let counts = objectAt(db.json("select (coalesce(jsonb_object_agg(c.status, c.total), '{}') || jsonb_build_object('all', " +
        "coalesce(sum(c.total), 0), 'overdue', (select count(*) from reservations r where ${searchWhere} and ${overdue})))::text " +
        "from (select r.status, count(*) as total from reservations r where ${searchWhere} group by r.status) c", params.array()))
    let page = JsonArray()
    for (row in rows.toArray()[..(if (rows.size > limit) { limit } else { rows.size })]) {
        page.add(row)
    }
    jsonOf([("bookings", page), ("hasMore", JsonBool(rows.size > limit)), ("nextOffset", JsonInt(query.offset + page.size())),
        ("counts", counts), ("sort", JsonString(query.sort)), ("direction", JsonString(direction))])
}

public func bookingDetail(db: Db, reservationId: Int64): ?JsonObject {
    match (db.json("select (${bookingSummary()} || jsonb_build_object('reservationId', r.id, 'reservationCode', r.reservation_id, " +
        "'schedule', jsonb_build_object('date', r.date, 'startTime', r.start_time, 'endTime', r.end_time), 'client', " +
        "jsonb_build_object('name', r.client_name, 'phone', r.client_phone, 'email', r.client_email), 'car', jsonb_build_object(" +
        "'color', r.client_car_color, 'make', r.client_car_make, 'model', r.client_car_model, 'year', r.client_car_year, 'vin', " +
        "r.client_car_vin, 'licensePlate', r.client_car_license_plate), 'notes', coalesce(to_jsonb(r.notes), '[]'::jsonb), " +
        "'currentWork', ${VISIT_WORKS_DETAIL}, 'pastRepairs', ${VISIT_PAST_REPAIRS}, 'purchasedParts', ${VISIT_ORDERS_DETAIL}))" +
        "::text from reservations r where r.id = $1::int", [reservationId.toString()])) {
        case found: JsonObject => found
        case _ => None
    }
}

public func partOrdersPage(db: Db, today: Bool, offset: Int64, limit: Int64, day!: ?String = None): JsonObject {
    let window = match (day) {
        case Some(value) where isIsoDate(value) => "(o.purchase_date at time zone ${tzLiteral()})::date = '${value}'::date"
        case _ where today => "(o.purchase_date at time zone ${tzLiteral()})::date = (now() at time zone ${tzLiteral()})::date"
        case _ => "true"
    }
    let rows = jsonObjects(db.json("select coalesce(jsonb_agg(g.json order by g.at desc nulls last, g.id desc), '[]')::text from " +
        "(select o.id, o.purchase_date as at, ${ORDER_FAMILY_JSON} || jsonb_build_object('client', jsonb_build_object('id', " +
        "u.id, 'name', u.name, 'phone', u.phone, 'email', u.email)) as json from part_orders o join users u on u.id = o.user_id " +
        "join part_order_items i on i.part_order_id = o.id where ${window} group by o.id, u.id order by o.purchase_date desc " +
        "nulls last, o.id desc limit ${limit + 1} offset ${offset}) g", []))
    let page = JsonArray()
    for (row in rows.toArray()[..(if (rows.size > limit) { limit } else { rows.size })]) {
        page.add(row)
    }
    jsonOf([("orders", page), ("hasMore", JsonBool(rows.size > limit))])
}

public func operationsDashboard(db: Db, period: String): JsonObject {
    let days = (DASHBOARD_PERIODS |> filter { p: (String, Int64) => p[0] == period } |> first<(String, Int64)>)
        .map { p: (String, Int64) => p[1] } ?? throw workspaceError(400, "invalid_period", "Invalid period")
    let start = "(((now() at time zone ${tzLiteral()})::date - ${max(days - 1, 0)})::timestamp at time zone ${tzLiteral()})"
    let within = { column: String => if (days == 0) { "true" } else { "${column} >= ${start}" } }
    let lineMinor = "(i.price * 100)::bigint * i.quantity"
    let parts = objectAt(db.json("select jsonb_build_object('revenue', coalesce(sum(${lineMinor}), 0) / 100.0, 'paid', " +
        "coalesce(sum(${lineMinor}) filter (where i.paid), 0) / 100.0, 'unpaid', greatest(coalesce(sum(${lineMinor}) filter " +
        "(where not i.paid), 0), 0) / 100.0, 'margin', (coalesce(sum(${lineMinor}), 0) - coalesce(sum((coalesce(i.vendor_price, " +
        "i.price) * 100)::bigint * i.quantity), 0)) / 100.0, 'orderCount', count(distinct o.id), 'itemCount', count(i.id))::text " +
        "from part_orders o join part_order_items i on i.part_order_id = o.id where ${within("o.purchase_date")}", []))
    let repair = objectAt(db.json("select jsonb_build_object('revenue', coalesce(sum(w.cost) filter (where w.cost_status = " +
        "'final'), 0), 'inProgress', coalesce(sum(w.cost) filter (where w.cost_status = 'estimated'), 0), 'workCount', count(*), " +
        "'finalWorkCount', count(*) filter (where w.cost_status = 'final'), 'estimatedWorkCount', count(*) filter (where " +
        "w.cost_status = 'estimated'), 'pendingWorkCount', count(*) filter (where w.cost_status = 'pending'), " +
        "'completedWorkCount', count(*) filter (where w.status = 'completed'))::text from reservation_repair_works w join " +
        "reservations r on r.id = w.reservation_id where ${within("r.date")}", []))
    let car = "jsonb_build_object('make', coalesce(r.client_car_make, c.make), 'model', coalesce(r.client_car_model, c.model), " +
        "'plate', coalesce(r.client_car_license_plate, c.license_plate), 'vinTail', case when coalesce(r.client_car_license_plate, " +
        "c.license_plate) is null then upper(right(coalesce(r.client_car_vin, c.vin), 6)) end)"
    let sessionJson = "jsonb_build_object('id', s.id, 'status', s.status, 'source', s.source, 'boxNumber', s.box_number, " +
        "'startedAt', s.created_at, 'endedAt', s.ended_at, 'updatedAt', s.updated_at, 'durationMinutes', case when s.ended_at " +
        "is not null and s.ended_at >= s.created_at then round(extract(epoch from s.ended_at - s.created_at) / 60) end, " +
        "'client', jsonb_build_object('name', r.client_name), 'car', ${car}, 'worker', case when w.id is not null then " +
        "jsonb_build_object('name', w.name, 'speciality', w.speciality) end)"
    let sessionFrom = "from live_sessions s left join reservations r on r.id = s.reservation_id left join cars c on c.id = s.car_id " +
        "left join workers w on w.id = s.assigned_worker_id"
    let sessions = objectAt(db.json("select jsonb_build_object('active', coalesce((select jsonb_agg(x.json order by x.n) from " +
        "(select ${sessionJson} as json, row_number() over (order by s.box_number, s.updated_at desc) as n ${sessionFrom} where " +
        "s.status = 'active' order by s.box_number, s.updated_at desc limit ${MAX_DASHBOARD_SESSIONS}) x), '[]'), 'closed', " +
        "coalesce((select jsonb_agg(x.json order by x.n) from (select ${sessionJson} as json, row_number() over (order by " +
        "s.ended_at desc) as n ${sessionFrom} where s.status = 'ended' and ${within("s.ended_at")} order by s.ended_at desc " +
        "limit ${MAX_DASHBOARD_SESSIONS}) x), '[]'), 'activeCount', least((select count(*) from live_sessions s where s.status = " +
        "'active'), ${MAX_DASHBOARD_SESSIONS}), 'closedCount', (select count(*) from live_sessions s where s.status = 'ended' and " +
        "${within("s.ended_at")}), 'hasMoreActive', (select count(*) from live_sessions s where s.status = 'active') > " +
        "${MAX_DASHBOARD_SESSIONS}, 'hasMoreClosed', (select count(*) from live_sessions s where s.status = 'ended' and " +
        "${within("s.ended_at")}) > ${MAX_DASHBOARD_SESSIONS})::text", []))
    let workers = objectAt(db.json("with ledger as (select l.*, row_number() over (partition by l.worker_id order by " +
        "l.complete_date desc nulls last, l.id desc) as n from (select * from worker_current_month_works l where " +
        "${within("l.complete_date")} order by l.complete_date desc nulls last limit ${MAX_LEDGER_ROWS}) l) select " +
        "jsonb_build_object('workers', coalesce((select jsonb_agg(jsonb_build_object('id', w.id, 'workerId', w.worker_id, 'name', " +
        "w.name, 'speciality', w.speciality, 'earned', coalesce((select round(sum(g.labor_cost), 2) from ledger g where " +
        "g.worker_id = w.id), 0), 'workCount', (select count(*) from ledger g where g.worker_id = w.id), 'lifetimeEarned', " +
        "w.total_earned, 'lifetimePaid', w.total_paid, 'outstanding', w.total_earned - w.total_paid, 'works', coalesce((select " +
        "jsonb_agg(jsonb_build_object('workId', g.work_id, 'title', coalesce(g.title, rw.service_type), 'amount', g.labor_cost, " +
        "'completedAt', g.complete_date, 'client', r.client_name, 'car', jsonb_build_object('make', r.client_car_make, 'model', " +
        "r.client_car_model, 'plate', r.client_car_license_plate, 'vinTail', case when r.client_car_license_plate is null then " +
        "upper(right(r.client_car_vin, 6)) end)) order by g.n) from ledger g left join reservation_repair_works rw on rw.work_id = " +
        "g.work_id left join reservations r on r.id = rw.reservation_id where g.worker_id = w.id and g.n <= ${MAX_WORKER_WORKS}), " +
        "'[]'), 'hasMoreWorks', (select count(*) from ledger g where g.worker_id = w.id) > ${MAX_WORKER_WORKS}) order by " +
        "coalesce((select sum(g.labor_cost) from ledger g where g.worker_id = w.id), 0) desc, w.name) from workers w), '[]'), " +
        "'totalEarned', coalesce((select round(sum(labor_cost), 2) from ledger), 0), 'totalWorkCount', (select count(*) from " +
        "ledger), 'ledgerTruncated', (select count(*) from ledger) >= ${MAX_LEDGER_ROWS})::text", []))
    let recent = db.json("select coalesce(jsonb_agg(x.json order by x.at desc nulls last), '[]')::text from (select " +
        "o.purchase_date as at, jsonb_build_object('id', 'part_order:' || o.id, 'recordId', o.id, 'sourceId', o.order_id, " +
        "'orderDate', o.purchase_date, 'attached', o.reservation_id is not null, 'client', jsonb_build_object('name', u.name, " +
        "'phone', u.phone), 'itemCount', count(i.id), 'total', sum(i.price * i.quantity)) as json from part_orders o join users u " +
        "on u.id = o.user_id join part_order_items i on i.part_order_id = o.id where ${within("o.purchase_date")} group by o.id, " +
        "u.id order by o.purchase_date desc nulls last limit ${MAX_RECENT_ORDERS}) x", [])
    let window = objectAt(db.json("select jsonb_build_object('startDate', case when $1::int > 0 then ((now() at time zone " +
        "${tzLiteral()})::date - ($1::int - 1))::text end, 'endDate', (now() at time zone ${tzLiteral()})::date::text)::text",
        [days.toString()]))
    let partsRevenue = number(parts, "revenue")
    let repairRevenue = number(repair, "revenue")
    let total = partsRevenue + repairRevenue
    jsonOf([("period", jsonOf([("key", JsonString(period)), ("days", if (days == 0) { JsonNull() } else { JsonInt(days) }),
        ("startDate", window.get("startDate") ?? JsonNull()), ("endDate", window.get("endDate") ?? JsonNull()),
        ("timeZone", JsonString(businessTimeZone()))])), ("revenue", jsonOf([("parts", JsonFloat(partsRevenue)),
        ("repair", JsonFloat(repairRevenue)), ("total", JsonFloat(total)), ("partsShare", JsonFloat(if (total > 0.0) {
        partsRevenue / total } else { 0.0 }))])), ("parts", parts), ("repair", repair), ("sessions", sessions),
        ("workers", workers), ("recentOrders", recent)])
}

struct RecordField {
    RecordField(let column: String, let kind: String, let nullable!: Bool = false, let max!: Int64 = 500,
        let low!: Int64 = 0, let high!: Int64 = 0, let values!: Array<String> = []) {}
}

let PART_STATUSES = ["pending", "ordered", "shipped", "received", "installed"]
let REPAIR_ITEM_STATUSES = ["pending", "ordered", "received", "installed"]
let COST_STATUSES = ["pending", "estimated", "final"]
let RESERVATION_STATUSES = ["scheduled", "in-progress", "completed", "cancelled"]

let RECORD_FIELDS: Array<(String, Array<RecordField>)> = [
    ("reservation", [RecordField("date", "time"), RecordField("start_time", "text", max: 32),
        RecordField("end_time", "text", nullable: true, max: 32), RecordField("client_phone", "text", max: 64),
        RecordField("client_name", "text", max: 200), RecordField("client_email", "text", nullable: true, max: 320),
        RecordField("client_car_vin", "text", max: 64), RecordField("client_car_make", "text", nullable: true, max: 120),
        RecordField("client_car_model", "text", nullable: true, max: 120),
        RecordField("client_car_year", "int", nullable: true, low: 1886, high: 2100),
        RecordField("client_car_color", "text", nullable: true, max: 80),
        RecordField("client_car_license_plate", "text", nullable: true, max: 40),
        RecordField("status", "enum", values: RESERVATION_STATUSES), RecordField("amount_paid", "money"),
        RecordField("notes", "list")]),
    ("reservation_work", [RecordField("service_type", "text", max: 200), RecordField("description", "text", max: 2000),
        RecordField("status", "enum", values: WORK_STATUSES), RecordField("cost", "money"),
        RecordField("cost_status", "enum", values: COST_STATUSES),
        RecordField("assigned_worker_id", "int", nullable: true, low: 1, high: 2147483647),
        RecordField("payment_method", "enum", nullable: true, values: PAYMENT_METHODS), RecordField("notes", "list")]),
    ("reservation_item", [RecordField("name", "text", max: 300), RecordField("part_number", "text", max: 160),
        RecordField("quantity", "int", low: 1, high: 10000), RecordField("unit_price", "money"),
        RecordField("total_price", "money"), RecordField("price_status", "enum", values: COST_STATUSES),
        RecordField("purchase_date", "time", nullable: true), RecordField("arrival_date", "time", nullable: true),
        RecordField("status", "enum", values: REPAIR_ITEM_STATUSES)]),
    ("part_order", [RecordField("purchase_date", "time", nullable: true)]),
    ("part_order_item", [RecordField("name", "text", max: 300), RecordField("brand", "text", max: 160),
        RecordField("article", "text", max: 160), RecordField("quantity", "int", low: 1, high: 10000),
        RecordField("price", "money"), RecordField("vendor_price", "money", nullable: true),
        RecordField("source", "text", max: 120), RecordField("arrival_date", "time", nullable: true),
        RecordField("status", "enum", values: PART_STATUSES), RecordField("oem_number", "text", nullable: true, max: 160),
        RecordField("oem_brand", "text", nullable: true, max: 160),
        RecordField("delivery_label", "text", nullable: true, max: 300), RecordField("delivery_date", "time", nullable: true),
        RecordField("vin", "text", nullable: true, max: 64),
        RecordField("payment_method", "enum", nullable: true, values: PAYMENT_METHODS)])]

func recordError(message: String): ApiError {
    workspaceError(400, "invalid_mutation", message)
}

func fieldValue(field: RecordField, value: JsonValue): (?String, String) {
    let name = field.column
    if (value is JsonNull || (jsonScalar(Some(value)) == "" && field.kind != "text" && field.kind != "list")) {
        if (field.nullable) {
            return (None, "")
        }
        if (value is JsonNull) {
            throw recordError("${name} cannot be empty")
        }
    }
    match (field.kind) {
        case "text" =>
            let text = jsonScalar(Some(value))
            if (text == "" && field.nullable) {
                return (None, "::text")
            }
            if (text == "" || text.toRuneArray().size > field.max) {
                throw recordError("${name} must be 1-${field.max} characters")
            }
            (text, "::text")
        case "int" =>
            let number = Int64.tryParse(jsonScalar(Some(value))) ?? throw recordError("${name} must be an integer")
            if (number < field.low || number > field.high) {
                throw recordError("${name} must be an integer between ${field.low} and ${field.high}")
            }
            (number.toString(), "::int")
        case "money" =>
            let text = jsonScalar(Some(value))
            if (text == "0" || text == "0.0" || text == "0.00") {
                return ("0", "::numeric")
            }
            let minor = parseAmountMinor(text) ?? throw recordError("${name} must be a non-negative money amount")
            (amountText(minor), "::numeric")
        case "enum" =>
            let text = jsonScalar(Some(value))
            if (!field.values.contains(text)) {
                throw recordError("${name} has an unsupported value")
            }
            (text, "::text")
        case "time" =>
            let text = jsonScalar(Some(value))
            if (text.size < 10 || !isIsoDate(text[..10])) {
                throw recordError("${name} must be an ISO date-time")
            }
            (text, "::timestamptz")
        case _ =>
            let list = match (value) {
                case found: JsonArray where found.size() <= 50 => found
                case _ => throw recordError("${name} must be a list with at most 50 entries")
            }
            let clean = JsonArray()
            for (entry in list.getItems()) {
                let text = jsonScalar(Some(entry))
                if (text == "" || text.toRuneArray().size > MAX_WORK_DESCRIPTION) {
                    throw recordError("${name} entries must be 1-2000 characters")
                }
                clean.add(JsonString(text))
            }
            (clean.toString(), "list")
    }
}

public struct RecordEdit {
    public RecordEdit(public let recordType: String, public let recordId: String, public let parentId: ?Int64,
        public let contextId: String, public let assignments: Array<(String, ?String, String)>) {}

    public func has(column: String): Bool {
        assignments |> any { a: (String, ?String, String) => a[0] == column }
    }

    public func value(column: String): ?String {
        (assignments |> filter { a: (String, ?String, String) => a[0] == column } |> first<(String, ?String, String)>)
            .flatMap { a: (String, ?String, String) => a[1] }
    }
}

func recordIdOf(recordType: String, body: JsonObject): String {
    let raw = jsonScalar(body.get("recordId"))
    if (recordType == "reservation" || recordType == "part_order" || recordType == "part_order_item") {
        (positiveId(raw) ?? throw recordError("recordId must be a positive integer")).toString()
    } else if (raw == "" || raw.size > 160) {
        throw recordError("recordId must be text")
    } else {
        raw
    }
}

public func parseRecordEdit(body: JsonObject): RecordEdit {
    let recordType = jsonText(body, "recordType")
    let fields = (RECORD_FIELDS |> filter { r: (String, Array<RecordField>) => r[0] == recordType } |>
        first<(String, Array<RecordField>)>).map { r: (String, Array<RecordField>) => r[1] } ??
        throw recordError("Unsupported record type")
    let parentId = if (recordType == "reservation" || recordType == "part_order") { None<Int64> } else {
        positiveId(jsonScalar(body.get("parentId"))) ?? throw recordError("parentId must be a positive integer") }
    let contextId = if (recordType == "reservation_item") { jsonScalar(body.get("contextId")) } else { "" }
    if (recordType == "reservation_item" && (contextId == "" || contextId.size > 160)) {
        throw recordError("contextId must be text")
    }
    let patch = match (body.get("patch")) {
        case Some(found: JsonObject) where found.getFields().size > 0 => found
        case _ => throw recordError("patch cannot be empty")
    }
    let assignments = ArrayList<(String, ?String, String)>()
    for ((key, value) in patch.getFields()) {
        let field = (fields |> filter { f: RecordField => f.column == key } |> first<RecordField>) ??
            throw recordError("patch contains an unsupported or immutable field")
        let (text, cast) = fieldValue(field, value)
        assignments.add((key, text, cast))
    }
    RecordEdit(recordType, recordIdOf(recordType, body), parentId, contextId, assignments.toArray())
}

func setClause(edit: RecordEdit, params: SqlParams): String {
    let parts = edit.assignments |> map { a: (String, ?String, String) =>
        let placeholder = match (a[1]) {
            case Some(text) => params.bind(text)
            case None => "null"
        }
        if (a[2] == "list") {
            "${a[0]} = array(select jsonb_array_elements_text(${placeholder}::jsonb))"
        } else if (placeholder == "null") {
            "${a[0]} = null"
        } else {
            "${a[0]} = ${placeholder}${a[2]}"
        }
    } |> collectArray
    String.join(parts, delimiter: ", ")
}

func workRow(db: Db, reservationId: Int64, workBusinessId: String): JsonObject {
    objectAt(db.json("select ${RESERVATION_WORK_ROW}::text from reservation_repair_works w where w.reservation_id = $1::int and " +
        "w.work_id = $2 for update", [reservationId.toString(), workBusinessId]))
}

public func applyRecordEdit(db: Db, edit: RecordEdit): ?Int64 {
    db.transaction<?Int64> {
        let params = SqlParams([])
        let set = setClause(edit, params)
        match (edit.recordType) {
            case "reservation" =>
                let id = params.bind(edit.recordId)
                firstId(db.query("update reservations set ${set}, updated_at = now() where id = ${id}::int returning id::text",
                    params.array()))
            case "reservation_work" => editReservationWork(db, edit, set, params)
            case "reservation_item" =>
                let work = workRow(db, edit.parentId.getOrThrow(), edit.contextId)
                let workId = integer(work, "id") ?? return None
                let item = params.bind(edit.recordId)
                let owner = params.bind(workId.toString())
                let updated = firstId(db.query("update reservation_repair_items set ${set} where reservation_repair_work_id = " +
                    "${owner}::int and item_id = ${item} returning id::text", params.array()))
                if (let Some(rowId) <- updated) {
                    if ((edit.has("unit_price") || edit.has("quantity")) && !edit.has("total_price")) {
                        db.query("update reservation_repair_items set total_price = unit_price * quantity where id = $1::int",
                            [rowId.toString()])
                    }
                    if ((edit.has("unit_price") || edit.has("total_price") || edit.has("status") || edit.has("quantity")) &&
                        !edit.has("price_status")) {
                        db.query("update reservation_repair_items set price_status = case when unit_price <= 0 and total_price " +
                            "<= 0 then 'pending' when status = 'installed' then 'final' else 'estimated' end where id = $1::int",
                            [rowId.toString()])
                    }
                }
                updated
            case "part_order" =>
                let id = params.bind(edit.recordId)
                firstId(db.query("update part_orders set ${set} where id = ${id}::int returning id::text", params.array()))
            case _ =>
                let id = params.bind(edit.recordId)
                let parent = params.bind(edit.parentId.getOrThrow().toString())
                let paid = if (edit.has("payment_method")) { ", paid = ${edit.value("payment_method").isSome()}" } else { "" }
                let updated = firstId(db.query("update part_order_items set ${set}${paid} where id = ${id}::int and " +
                    "part_order_id = ${parent}::int returning id::text", params.array()))
                if (updated.isSome() && edit.has("price")) {
                    syncLinkedRepairItems(db, edit.recordId)
                }
                updated
        }
    }
}

func firstId(rows: Array<?String>): ?Int64 {
    rows.get(0).flatMap { v: ?String => v }.flatMap { v: String => Int64.tryParse(v) }
}

func editReservationWork(db: Db, edit: RecordEdit, set: String, params: SqlParams): ?Int64 {
    let reservationId = edit.parentId.getOrThrow()
    let work = workRow(db, reservationId, edit.recordId)
    let workId = integer(work, "id") ?? return None
    if (let Some(worker) <- edit.value("assigned_worker_id")) {
        if (!db.query("select 1::text from workers where id = $1::int and archived_at is not null", [worker]).isEmpty()) {
            throw workspaceError(409, "worker_archived", "Мастер в архиве — назначить работу нельзя")
        }
    }
    if (let Some(cost) <- edit.value("cost")) {
        rebaseWorkerCredit(db, edit.recordId, integer(work, "costMinor") ?? 0, parseAmountMinor(cost) ?? 0)
    }
    let id = params.bind(workId.toString())
    db.query("update reservation_repair_works set ${set} where id = ${id}::int", params.array())
    if ((edit.has("cost") || edit.has("status")) && !edit.has("cost_status")) {
        db.query("update reservation_repair_works set cost_status = case when cost <= 0 then 'pending' when status = " +
            "'completed' then 'final' else 'estimated' end where id = $1::int", [workId.toString()])
    }
    if (let Some(worker) <- edit.value("assigned_worker_id")) {
        let session = db.query("select id::text from live_sessions where reservation_id = $1::int and status = 'active'",
            [reservationId.toString()])
        if (let Some(Some(sessionId)) <- session.get(0)) {
            if (let Some(found) <- workerRow(db, Int64.parse(worker))) {
                addSessionWorker(db, Int64.parse(sessionId), found)
            }
        }
    }
    workId
}

public func deleteRecord(db: Db, body: JsonObject): ?Int64 {
    let recordType = jsonText(body, "recordType")
    let parentId = positiveId(jsonScalar(body.get("parentId"))) ?? throw recordError("parentId must be a positive integer")
    db.transaction<?Int64> {
        match (recordType) {
            case "part_order_item" =>
                let id = positiveId(jsonScalar(body.get("recordId"))) ?? throw recordError("recordId must be a positive integer")
                firstId(db.query("delete from part_order_items where id = $1::int and part_order_id = $2::int returning id::text",
                    [id.toString(), parentId.toString()]))
            case "reservation_work" =>
                let work = workRow(db, parentId, jsonScalar(body.get("recordId")))
                let workId = integer(work, "id") ?? return None
                removeReservationWork(db, work)
                workId
            case _ => throw recordError("Unsupported deletable record type")
        }
    }
}

func notifyReservationStatus(db: Db, events: Events, reservationId: Int64, status: String): Unit {
    let row = objectAt(db.json("select jsonb_build_object('user', client_id, 'car', nullif(concat_ws(' ', client_car_make, " +
        "client_car_model, client_car_license_plate), ''))::text from reservations where id = $1::int", [reservationId.toString()]))
    if (let Some(userId) <- integer(row, "user")) {
        if (let Some(message) <- buildNotification("reservation", reservationId, status, jsonText(row, "car"))) {
            notifyCustomer(db, events, userId, message)
        }
    }
}

func relatedSessions(db: Db, reservationId: ?Int64, orderId: ?Int64): Array<Int64> {
    db.query("select s.id::text from live_sessions s where s.status = 'active' and (s.reservation_id = $1::int or " +
        "s.reservation_id = (select reservation_id from part_orders where id = $2::int))",
        [reservationId.map { v: Int64 => v.toString() }, orderId.map { v: Int64 => v.toString() }]) |>
        map { v: ?String => Int64.parse(v.getOrThrow()) } |> collectArray
}

public class CommandCenterRoutes {
    public CommandCenterRoutes(let db: Db, let auth: Auth, let events: Events) {}

    public func register(router: Router): Unit {
        router.get("/api/admin/bookings", bookings)
        router.get("/api/admin/bookings/:id", booking)
        router.get("/api/admin/dashboard", dashboard)
        router.get("/api/admin/part-orders", partOrders)
        router.patch("/api/admin/repair-records", editRecord)
        router.delete("/api/admin/repair-records", deleteRecordRoute)
    }

    func pageParam(request: Request, name: String, fallback: Int64, cap: Int64): Int64 {
        let raw = request.query(name) ?? ""
        if (raw == "") {
            return fallback
        }
        if (raw.size > 6 || !(raw.toRuneArray() |> all { c: Rune => c.isAsciiNumber() })) {
            throw workspaceError(400, "invalid_pagination", "Invalid pagination parameters")
        }
        min(Int64.parse(raw), cap)
    }

    func enumParam(request: Request, name: String, allowed: Array<String>, fallback: String): String {
        let raw = request.query(name) ?? ""
        if (raw == "") {
            return fallback
        }
        if (!allowed.contains(raw)) {
            throw workspaceError(400, "invalid_query", "Invalid query parameters")
        }
        raw
    }

    func bookings(request: Request): Response {
        auth.requireAdmin(request)
        if (request.query("scope") != Some("all")) {
            return ok(todayBookings(db))
        }
        let query = BookingQuery(pageParam(request, "offset", 0, 999999), pageParam(request, "limit", BOOKING_PAGE_LIMIT,
            MAX_BOOKING_PAGE), request.query("search") ?? "", enumParam(request, "sort", BOOKING_SORTS, "date"),
            enumParam(request, "direction", ["asc", "desc"], ""), enumParam(request, "status", ["all"].concat(BOOKING_STATUSES),
            "all"))
        let page = bookingsPage(db, query)
        page.put("scope", JsonString("all"))
        page.put("offset", JsonInt(query.offset))
        page.put("limit", JsonInt(query.limit))
        page.put("search", JsonString(query.search.trimAscii()))
        page.put("status", JsonString(query.status))
        ok(page)
    }

    func booking(request: Request): Response {
        auth.requireAdmin(request)
        let id = positiveId(request.param("id")) ?? throw workspaceError(400, "invalid_request", "Invalid booking id")
        ok(jsonOf([("booking", bookingDetail(db, id) ?? throw workspaceError(404, "not_found", "Booking not found"))]))
    }

    func dashboard(request: Request): Response {
        auth.requireAdmin(request)
        ok(operationsDashboard(db, request.query("period").flatMap { p: String => p.emptyToNone() } ?? "today"))
    }

    func partOrders(request: Request): Response {
        auth.requireAdmin(request)
        let all = request.query("scope") == Some("all")
        let page = if (all) {
            partOrdersPage(db, false, pageParam(request, "offset", 0, 999999), pageParam(request, "limit", BOOKING_PAGE_LIMIT,
                MAX_BOOKING_PAGE))
        } else {
            partOrdersPage(db, true, 0, TODAY_ORDER_LIMIT)
        }
        page.put("scope", JsonString(if (all) { "all" } else { "today" }))
        ok(page)
    }

    func published(recordType: String, recordId: String, parentId: ?Int64): Unit {
        let entity = parentId ?? Int64.tryParse(recordId) ?? 0
        if (recordType.startsWith("reservation")) {
            events.publish("booking.updated", entity)
            for (sessionId in relatedSessions(db, Some(entity), None)) {
                events.publish("session.updated", sessionId)
            }
        } else {
            events.publish("order.updated", entity)
            for (sessionId in relatedSessions(db, None, Some(entity))) {
                events.publish("session.updated", sessionId)
            }
        }
    }

    func editRecord(request: Request): Response {
        auth.requireAdmin(request)
        let edit = parseRecordEdit(request.json())
        let id = applyRecordEdit(db, edit) ?? throw workspaceError(404, "not_found", "Record not found")
        published(edit.recordType, edit.recordId, edit.parentId)
        if (let Some(status) <- edit.value("status")) {
            if (edit.recordType == "reservation") {
                notifyReservationStatus(db, events, Int64.parse(edit.recordId), status)
            } else if (edit.recordType == "part_order_item") {
                notifyPartOrderStatus(db, events, edit.parentId.getOrThrow(), status)
            }
        }
        ok(jsonOf([("ok", JsonBool(true)), ("action", JsonString("updated")), ("recordType", JsonString(edit.recordType)),
            ("id", JsonInt(id))]))
    }

    func deleteRecordRoute(request: Request): Response {
        auth.requireAdmin(request)
        let body = request.json()
        let id = deleteRecord(db, body) ?? throw workspaceError(404, "not_found", "Record not found")
        let recordType = jsonText(body, "recordType")
        published(recordType, jsonScalar(body.get("recordId")), positiveId(jsonScalar(body.get("parentId"))))
        ok(jsonOf([("ok", JsonBool(true)), ("action", JsonString("deleted")), ("recordType", JsonString(recordType)),
            ("id", JsonInt(id))]))
    }
}
