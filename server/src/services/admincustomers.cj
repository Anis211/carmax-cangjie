package carmax_server.services

import std.collection.*
import std.convert.*
import std.sort.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

public const CRM_PAGE_SIZE = 25
public const CUSTOMER_PAGE_SIZE = 30
public let CRM_FILTERS = ["all", "active_orders", "in_repair", "account", "no_account", "inactive"]
public let CUSTOMER_KINDS = ["all", "orders", "repairs", "unlinked"]
public let CUSTOMER_DEBTS = ["all", "with", "without"]
public let LEDGER_METHODS = ["cash", "bank"]
public let LINE_PAYMENT_METHODS = ["kaspi", "cash"]
const MANUAL_SOURCE = "manual"
const MAX_SEARCH = 80
const MIN_PHONE_SEARCH_DIGITS = 4
const MAX_VEHICLES_AT_ONCE = 10
const MAX_NOTE = 2000
const MAX_VEHICLE_NOTE = 1000
const MAX_EMAIL = 160
const MIN_MODEL_YEAR = 1950
const MAX_TARGETS = 100
const FUTURE_PAYMENT_GRACE_MINUTES = 5
const CENTS = 100.0

let MIRRORED_ITEM = "exists (select 1 from part_order_items m join part_orders mo on mo.id = m.part_order_id " +
    "where m.id = p.part_order_item_id and mo.reservation_id = r.id)"

let CUSTOMER_ROWS = "with customer_rows as (select u.id, u.name, u.phone, u.email, u.notes, u.created_at, " +
    "u.chat_source = 'manual' as manual, " +
    "(u.chat_source = 'website' or exists (select 1 from auth_sessions s where s.user_id = u.id)) as account, " +
    "a.orders, a.active_orders, a.visits + a.walk_ins as repairs, a.in_work as repairs_in_work, " +
    "greatest(a.last_order, a.last_visit, a.last_walk_in) as last_at, b.total, b.paid, b.outstanding, b.incomplete, " +
    "b.unpaid, b.oldest_unpaid, ve.vehicles, ve.vehicle_count, " +
    "concat_ws(' ', u.name, u.email, ve.vtext, a.visit_names) as search_text from users u " +
    "cross join lateral (select " +
    "(select count(*) from part_orders o where o.user_id = u.id)::int as orders, " +
    "(select count(*) from part_orders o where o.user_id = u.id and exists (select 1 from part_order_items i " +
    "where i.part_order_id = o.id and i.status in ('pending', 'ordered', 'shipped')))::int as active_orders, " +
    "(select max(o.purchase_date) from part_orders o where o.user_id = u.id) as last_order, " +
    "(select count(*) from reservations r where r.client_id = u.id and r.status <> 'cancelled')::int as visits, " +
    "(select max(least(coalesce(r.date, r.created_at), now())) from reservations r where r.client_id = u.id " +
    "and r.status <> 'cancelled') as last_visit, " +
    "(select string_agg(r.client_name, ' ') from reservations r where r.client_id = u.id) as visit_names, " +
    "(select count(*) from live_sessions s where s.user_id = u.id and s.reservation_id is null)::int as walk_ins, " +
    "(select max(s.created_at) from live_sessions s where s.user_id = u.id and s.reservation_id is null) as last_walk_in, " +
    "(select count(*) from reservations r where r.client_id = u.id and (r.status = 'in-progress' or exists " +
    "(select 1 from live_sessions s where s.reservation_id = r.id and s.status = 'active')))::int " +
    "+ (select count(*) from live_sessions s where s.user_id = u.id and s.reservation_id is null " +
    "and s.status = 'active')::int as in_work) a " +
    "cross join lateral (select coalesce(sum(d.total), 0) as total, coalesce(sum(d.paid), 0) as paid, " +
    "coalesce(sum(d.outstanding), 0) as outstanding, count(*) filter (where not d.complete)::int as incomplete, " +
    "count(*) filter (where d.outstanding > 0)::int as unpaid, " +
    "min(d.at) filter (where d.outstanding > 0) as oldest_unpaid from document_balances d where d.user_id = u.id) b " +
    "cross join lateral (select coalesce(jsonb_agg(jsonb_build_object('label', v.label, 'plate', v.plate, 'vin', v.vin) " +
    "order by v.rank, v.id), '[]') as vehicles, count(*)::int as vehicle_count, string_agg(v.text, ' ') as vtext " +
    "from (select distinct on (upper(s.vin)) upper(s.vin) as vin, nullif(concat_ws(' ', s.make, s.model, s.year), '') " +
    "as label, s.plate, s.rank, s.id, concat_ws(' ', upper(s.vin), upper(s.plate), s.make, s.model) as text from (" +
    "select c.vin, c.make, c.model, c.year::text as year, c.license_plate as plate, 0 as rank, c.id from cars c " +
    "where c.user_id = u.id and c.unbound_at is null union all select r.client_car_vin, r.client_car_make, " +
    "r.client_car_model, r.client_car_year::text, r.client_car_license_plate, 1, r.id from reservations r " +
    "where r.client_id = u.id and r.status <> 'cancelled' and btrim(coalesce(r.client_car_vin, '')) <> '') s " +
    "order by upper(s.vin), s.rank, s.id) v) ve) "

let CUSTOMER_ROW_JSON = "jsonb_build_object('id', c.id, 'name', c.name, 'phone', c.phone, 'account', c.account, " +
    "'manual', c.manual, 'vehicles', jsonb_path_query_array(c.vehicles, '$[0 to 2]'), 'vehicleCount', c.vehicle_count, " +
    "'orders', c.orders, 'activeOrders', c.active_orders, 'repairs', c.repairs, 'repairsInWork', c.repairs_in_work, " +
    "'documents', c.orders + c.repairs, 'lastActivity', c.last_at, 'balance', jsonb_build_object('total', c.total, " +
    "'paid', c.paid, 'outstanding', c.outstanding, 'incompleteDocuments', c.incomplete), 'unpaidCount', c.unpaid, " +
    "'oldestUnpaidAt', c.oldest_unpaid)"

let VEHICLE_OF_ITEM = "(select nullif(concat_ws(' ', c.make, c.model, c.year), '') from cars c " +
    "where c.user_id = o.user_id and upper(c.vin) = upper(i.vin) order by c.id limit 1)"

let ORDER_LINES = "coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'name', i.name, 'brand', i.brand, " +
    "'article', i.article, 'quantity', i.quantity, 'price', i.price, 'total', i.price * i.quantity, 'status', i.status, " +
    "'paid', i.paid, 'paymentMethod', i.payment_method, 'handedOverAt', i.handed_over_at, 'installedAt', i.installed_at, " +
    "'settledByPayment', i.settled_by_payment_id is not null, 'supplier', i.source, 'destination', case " +
    "when o.reservation_id is not null then jsonb_build_object('kind', 'repair', 'label', 'Ремонт #' || o.reservation_id, " +
    "'reservationId', o.reservation_id) " +
    "when coalesce(i.vin, '') <> '' then jsonb_build_object('kind', 'vehicle', 'label', " +
    "coalesce(${VEHICLE_OF_ITEM} || ' · ', 'VIN ') || i.vin, 'vin', i.vin, 'linked', exists (select 1 from cars c " +
    "where c.user_id = o.user_id and upper(c.vin) = upper(i.vin))) " +
    "else jsonb_build_object('kind', 'none', 'label', 'Не привязано к автомобилю') end) order by i.id) " +
    "from part_order_items i where i.part_order_id = o.id), '[]')"

let CUSTOMER_ORDERS = "coalesce((select jsonb_agg(jsonb_build_object('kind', 'order', 'id', o.id, 'ref', o.order_id, " +
    "'at', o.purchase_date, 'reservationId', o.reservation_id, " +
    "'countedIn', case when o.reservation_id is null then 'order' else 'visit' end, " +
    "'balance', case when o.reservation_id is null then jsonb_build_object('total', b.total, 'paid', b.paid, " +
    "'outstanding', b.outstanding, 'complete', true, 'pendingLines', 0) else jsonb_build_object('total', 0, 'paid', 0, " +
    "'outstanding', 0, 'complete', true, 'pendingLines', 0, 'countedInVisit', o.reservation_id) end, " +
    "'grossTotal', (select coalesce(sum(i.price * i.quantity), 0) from part_order_items i where i.part_order_id = o.id), " +
    "'legacyPaid', (select coalesce(sum(i.price * i.quantity), 0) from part_order_items i where i.part_order_id = o.id " +
    "and i.paid and i.settled_by_payment_id is null), " +
    "'clientDiscountPercent', o.client_discount_percent, 'completedAt', o.completed_at, " +
    "'handover', (select case when count(i.handed_over_at) = 0 then 'none' when count(i.handed_over_at) = count(*) " +
    "then 'all' else 'partial' end from part_order_items i where i.part_order_id = o.id), " +
    "'lines', ${ORDER_LINES}) order by o.purchase_date desc nulls last, o.id desc) " +
    "from part_orders o left join order_balances b on b.id = o.id where o.user_id = $1), '[]')"

let VISIT_WORKS = "coalesce((select jsonb_agg(jsonb_build_object('id', w.id, 'workId', w.work_id, " +
    "'name', coalesce(nullif(w.service_type, ''), w.description), 'status', w.status, 'cost', w.cost, " +
    "'costStatus', w.cost_status, 'paymentMethod', w.payment_method, " +
    "'items', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'article', p.part_number, " +
    "'quantity', p.quantity, 'total', p.total_price, 'priceStatus', p.price_status) order by p.id) " +
    "from reservation_repair_items p where p.reservation_repair_work_id = w.id and not ${MIRRORED_ITEM}), '[]')) " +
    "order by w.id) from reservation_repair_works w where w.reservation_id = r.id), '[]')"

let VISIT_PARTS = "coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'orderId', i.part_order_id, 'name', i.name, " +
    "'brand', i.brand, 'article', i.article, 'quantity', i.quantity, 'price', i.price, 'total', i.price * i.quantity, " +
    "'status', i.status, 'paid', i.paid, 'paymentMethod', i.payment_method, 'handedOverAt', i.handed_over_at, " +
    "'installedAt', i.installed_at) order by i.id) from part_order_items i join part_orders o " +
    "on o.id = i.part_order_id where o.reservation_id = r.id), '[]')"

let CUSTOMER_VISITS = "coalesce((select jsonb_agg(jsonb_build_object('kind', 'visit', 'id', r.id, 'ref', '#' || r.id, " +
    "'at', r.date, 'startTime', r.start_time, 'status', r.status, 'vehicle', jsonb_build_object('label', " +
    "nullif(concat_ws(' ', r.client_car_make, r.client_car_model, r.client_car_year), ''), " +
    "'plate', r.client_car_license_plate, 'vin', r.client_car_vin), " +
    "'balance', jsonb_build_object('total', v.total, 'paid', v.paid, 'outstanding', v.outstanding, 'parts', v.parts, " +
    "'labour', v.labour, 'complete', v.complete, 'pendingLines', v.pending_lines, 'cancelled', r.status = 'cancelled', " +
    "'discount', case when r.status <> 'cancelled' and v.discount_percent > 0 and v.labour > 0 then " +
    "jsonb_build_object('percent', v.discount_percent, 'saved', v.discount_saved) end, " +
    "'unspecifiedPaid', v.unspecified_paid, 'markedPaid', v.marked_paid), " +
    "'works', ${VISIT_WORKS}, 'parts', ${VISIT_PARTS}, 'createdAt', r.created_at, " +
    "'sessions', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'status', s.status, 'createdAt', s.created_at, " +
    "'endedAt', s.ended_at) order by s.id) from live_sessions s where s.reservation_id = r.id), '[]')) " +
    "order by r.date desc nulls last, r.id desc) from reservations r join visit_balances v on v.id = r.id " +
    "where r.client_id = $1), '[]')"

let CUSTOMER_VEHICLES = "coalesce((select jsonb_agg(v order by v->>'rank', (v->>'order')::int) from (" +
    "select distinct on (upper(s.vin)) jsonb_build_object('carId', s.car_id, 'vin', upper(s.vin), " +
    "'label', nullif(concat_ws(' ', s.make, s.model, s.year), ''), 'plate', s.plate, 'unbound', s.unbound, " +
    "'make', s.make, 'model', s.model, 'year', s.year, 'notes', s.notes, 'rank', s.rank, 'order', s.ord) as v from (" +
    "select c.id as car_id, c.vin, c.make, c.model, c.year, c.license_plate as plate, c.unbound_at is not null as unbound, " +
    "c.notes, 0 as rank, c.id as ord from cars c where c.user_id = $1 union all select null, r.client_car_vin, " +
    "r.client_car_make, r.client_car_model, r.client_car_year, r.client_car_license_plate, false, null, 1, r.id " +
    "from reservations r where r.client_id = $1 and btrim(coalesce(r.client_car_vin, '')) <> '') s " +
    "order by upper(s.vin), s.rank, s.ord) d), '[]')"

let CUSTOMER_WALK_INS = "coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'status', s.status, " +
    "'at', s.created_at, 'endedAt', s.ended_at, 'vehicle', jsonb_build_object('label', " +
    "nullif(concat_ws(' ', c.make, c.model, c.year), ''), 'plate', c.license_plate, 'vin', c.vin)) " +
    "order by s.created_at desc) from live_sessions s left join cars c on c.id = s.car_id " +
    "where s.user_id = $1 and s.reservation_id is null), '[]')"

let DOCUMENT_REF = "case when d.kind = 'order' then 'Заказ №' || (select o.order_id from part_orders o where o.id = d.id) " +
    "else 'Ремонт #' || d.id end"

let CUSTOMER_UNPAID = "coalesce((select jsonb_agg(jsonb_build_object('key', d.kind || ':' || d.id, 'kind', d.kind, " +
    "'id', d.id, 'ref', ${DOCUMENT_REF}, 'at', d.at, 'total', d.total, 'paid', d.paid, 'outstanding', d.outstanding) " +
    "order by d.at asc nulls last, d.kind, d.id) from document_balances d where d.user_id = $1 and d.outstanding > 0), '[]')"

let CUSTOMER_PAYMENTS = "coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'amount', p.amount, " +
    "'method', p.method, 'paidAt', p.paid_at, 'comment', p.comment, 'scope', p.scope, 'recordedBy', p.recorded_by, " +
    "'recordedAt', p.created_at, 'allocations', coalesce((select jsonb_agg(jsonb_build_object('kind', a.document_kind, " +
    "'id', coalesce(a.part_order_id, a.reservation_id), 'ref', case when a.document_kind = 'order' then 'Заказ №' || " +
    "(select o.order_id from part_orders o where o.id = a.part_order_id) else 'Ремонт #' || a.reservation_id end, " +
    "'amount', a.amount) order by a.id) from customer_payment_allocations a where a.payment_id = p.id), '[]')) " +
    "order by p.paid_at desc, p.id desc) from (select * from customer_payments where user_id = $1 " +
    "order by paid_at desc, id desc limit 500) p), '[]')"

let CUSTOMER_DETAIL = "select jsonb_build_object('id', u.id, 'name', u.name, 'phone', u.phone, 'email', u.email, " +
    "'account', case when u.chat_source = 'website' or exists (select 1 from auth_sessions s where s.user_id = u.id) " +
    "then jsonb_build_object('phoneVerified', u.is_verified, 'emailVerified', u.email_verified, 'city', u.city, " +
    "'createdAt', u.created_at) end, 'source', u.chat_source, 'manual', u.chat_source = 'manual', 'notes', u.notes, " +
    "'since', u.created_at, 'vehicles', ${CUSTOMER_VEHICLES}, 'orders', ${CUSTOMER_ORDERS}, " +
    "'visits', ${CUSTOMER_VISITS}, 'walkInSessions', ${CUSTOMER_WALK_INS}, 'unpaid', ${CUSTOMER_UNPAID}, " +
    "'payments', ${CUSTOMER_PAYMENTS}, 'balance', (select jsonb_build_object('total', coalesce(sum(d.total), 0), " +
    "'paid', coalesce(sum(d.paid), 0), 'outstanding', coalesce(sum(d.outstanding), 0), " +
    "'incompleteDocuments', count(*) filter (where not d.complete)) from document_balances d where d.user_id = u.id))::text " +
    "from users u where u.id = $1::int"

func searchClause(params: SqlParams, q: String): String {
    let digits = String(q.toRuneArray() |> filter { c: Rune => c.isAsciiNumber() } |> collectArray)
    let parts = ArrayList<String>(["c.search_text ilike ${params.bind("%${q}%")}",
        "replace(c.search_text, ' ', '') ilike ${params.bind("%${q.replace(" ", "")}%")}"])
    if (digits.size >= MIN_PHONE_SEARCH_DIGITS) {
        parts.add("regexp_replace(coalesce(c.phone, ''), '[^0-9]', '', 'g') like ${params.bind("%${digits}%")}")
        if (let Some(phone) <- normalizePhone(q)) {
            parts.add("c.phone = ${params.bind(phone)}")
        }
    }
    "(${String.join(parts.toArray(), delimiter: " or ")})"
}

func whereOf(clauses: ArrayList<String>): String {
    if (clauses.isEmpty()) { "" } else { "where ${String.join(clauses.toArray(), delimiter: " and ")}" }
}

public func searchText(request: Request): String {
    let runes = (request.query("q") ?? "").trimAscii().toRuneArray()
    String(runes[0..min(runes.size, MAX_SEARCH)])
}

public func choice(value: ?String, allowed: Array<String>): String {
    match (value) {
        case Some(found) where allowed.contains(found) => found
        case _ => allowed[0]
    }
}

func customerPage(db: Db, condition: String, params: SqlParams, order: String, offset: Int64, limit: Int64): JsonObject {
    let limitParam = params.bind(limit.toString())
    let offsetParam = params.bind(offset.toString())
    db.json(CUSTOMER_ROWS + "select jsonb_build_object('customers', (select coalesce(jsonb_agg(p.row order by p.n), '[]') " +
        "from (select ${CUSTOMER_ROW_JSON} as row, row_number() over (order by ${order}) as n from customer_rows c " +
        "${condition} order by ${order} limit ${limitParam}::int offset ${offsetParam}::int) p), " +
        "'total', (select count(*) from customer_rows c ${condition}), 'offset', ${offsetParam}::int, " +
        "'limit', ${limitParam}::int)::text", params.array()).asObject()
}

public func listCrmCustomers(db: Db, filter: String, q: String, offset: Int64, limit: Int64): JsonObject {
    let params = SqlParams([])
    let clauses = ArrayList<String>()
    match (filter) {
        case "active_orders" => clauses.add("c.active_orders > 0")
        case "in_repair" => clauses.add("c.repairs_in_work > 0")
        case "account" => clauses.add("c.account")
        case "no_account" => clauses.add("not c.account")
        case "inactive" => clauses.add("c.last_at is null")
        case _ => ()
    }
    if (q != "") {
        clauses.add(searchClause(params, q))
    }
    customerPage(db, whereOf(clauses), params, "c.last_at desc nulls last, c.name asc nulls last, c.id", offset, limit)
}

public func crmSummary(db: Db): JsonValue {
    db.json(CUSTOMER_ROWS + "select jsonb_build_object('total', count(*), " +
        "'withActiveOrders', count(*) filter (where active_orders > 0), " +
        "'withRepairInWork', count(*) filter (where repairs_in_work > 0), " +
        "'withDebt', count(*) filter (where outstanding > 0), 'outstanding', coalesce(sum(outstanding), 0))::text " +
        "from customer_rows", [])
}

public func listBalanceCustomers(db: Db, kind: String, debt: String, q: String, offset: Int64, limit: Int64): JsonObject {
    let params = SqlParams([])
    let clauses = ArrayList<String>(["(c.orders > 0 or c.repairs > 0)"])
    match (kind) {
        case "orders" => clauses.add("c.orders > 0")
        case "repairs" => clauses.add("c.repairs > 0")
        case "unlinked" => clauses.add("c.phone is null")
        case _ => ()
    }
    if (q != "") {
        clauses.add(searchClause(params, q))
    }
    let counts = db.json(CUSTOMER_ROWS + "select jsonb_build_object('all', count(*), " +
        "'with', count(*) filter (where c.outstanding > 0), 'without', count(*) filter (where c.outstanding <= 0))::text " +
        "from customer_rows c ${whereOf(clauses)}", params.array())
    match (debt) {
        case "with" => clauses.add("c.outstanding > 0")
        case "without" => clauses.add("c.outstanding <= 0")
        case _ => ()
    }
    let page = customerPage(db, whereOf(clauses), params,
        "c.outstanding > 0 desc, c.outstanding desc, c.last_at desc nulls last, c.id", offset, limit)
    page.put("counts", counts)
    page
}

public func customerDetail(db: Db, userId: Int64): ?JsonObject {
    match (db.json(CUSTOMER_DETAIL, [userId.toString()])) {
        case found: JsonObject =>
            found.put("history", customerHistory(found))
            found
        case _ => None
    }
}

public func customerExists(db: Db, userId: Int64): Bool {
    !db.query("select 1::text from users where id = $1::int", [userId.toString()]).isEmpty()
}

func ruMoney(value: Float64): String {
    moneyRu(Some(JsonFloat(value))) ?? "0 ₸"
}

func historyEvent(id: String, at: ?JsonValue, kind: String, title: String, detail: String,
    amount!: ?JsonValue = None, tone!: String = "", link!: ?JsonObject = None, lines!: Array<String> = []): JsonObject {
    let event = jsonOf([("id", JsonString(id)), ("at", at ?? JsonNull()), ("kind", JsonString(kind)),
        ("title", JsonString(title)), ("detail", JsonString(detail)), ("amount", amount ?? JsonNull()),
        ("tone", if (tone == "") { JsonNull() } else { JsonString(tone) }), ("link", link ?? JsonNull())])
    event.put("lines", stringArray(lines))
    event
}

func joined(parts: Array<String>, delimiter!: String = " · "): String {
    String.join(parts |> filter { part: String => part != "" } |> collectArray, delimiter: delimiter)
}

func linkTo(kind: String, id: Int64): JsonObject {
    jsonOf([("type", JsonString(kind)), ("id", JsonInt(id))])
}

func instantText(value: ?JsonValue): String {
    match (value) {
        case Some(found: JsonString) => found.getValue()
        case _ => ""
    }
}

func orderHistory(order: JsonObject, events: ArrayList<JsonObject>): Unit {
    let id = integer(order, "id") ?? 0
    let ref = jsonScalar(order.get("ref"))
    let link = jsonOf([("type", JsonString("order")), ("id", JsonInt(id)), ("ref", JsonString(ref))])
    let lines = jsonObjects(order.get("lines"))
    let reservation = integer(order, "reservationId")
    let legacy = number(order, "legacyPaid")
    events.add(historyEvent("order:${id}", order.get("at"), "order", "Заказ запчастей №${ref}",
        joined(["${lines.size} поз.", if (let Some(r) <- reservation) { "в счёте ремонта #${r}" } else { "" },
            if (legacy > 0.0) { "оплата ${ruMoney(legacy)} отмечена на позициях (дата не записана)" } else { "" }]),
        amount: if (reservation.isSome()) { None } else { order.get("grossTotal") }, link: link,
        lines: lines |> map { line: JsonObject => "${jsonText(line, "name")} × ${jsonScalar(line.get("quantity"))}" } |>
            collectArray))
    let handed = ArrayList<(String, ArrayList<String>)>()
    for (line in lines) {
        let at = instantText(line.get("handedOverAt"))
        if (at == "") {
            continue
        }
        match (handed |> filter { group: (String, ArrayList<String>) => group[0] == at } |> first) {
            case Some(group) => group[1].add(jsonText(line, "name"))
            case None => handed.add((at, ArrayList<String>([jsonText(line, "name")])))
        }
    }
    for ((at, names) in handed) {
        events.add(historyEvent("handover:${id}:${at}", JsonString(at), "handover",
            if (names.size == lines.size) { "Заказ №${ref} выдан клиенту" } else { "Выдано клиенту по заказу №${ref}" },
            String.join(names.toArray(), delimiter: ", "), tone: "success", link: link))
    }
    for (line in lines) {
        let at = instantText(line.get("installedAt"))
        if (at != "") {
            events.add(historyEvent("install:${integer(line, "id") ?? 0}", JsonString(at), "install",
                "Установлено: ${jsonText(line, "name")}",
                if (let Some(r) <- reservation) { "ремонт #${r}" } else { "" },
                link: if (let Some(r) <- reservation) { linkTo("visit", r) } else { link }))
        }
    }
    let completed = instantText(order.get("completedAt"))
    if (completed != "") {
        events.add(historyEvent("closed:${id}", JsonString(completed), "closed", "Заказ №${ref} закрыт",
            "выдан полностью и оплачен — перенесён в историю заказов", tone: "success", link: link))
    }
}

let VISIT_STATUS_RU = HashMap<String, String>([("scheduled", "запланирован"), ("in-progress", "в работе"),
    ("completed", "завершён"), ("cancelled", "отменён")])

func vehicleText(vehicle: ?JsonValue): String {
    match (vehicle) {
        case Some(found: JsonObject) => joined([jsonText(found, "label"), jsonText(found, "plate")])
        case _ => ""
    }
}

func visitHistory(visit: JsonObject, ledger: HashMap<Int64, Float64>, events: ArrayList<JsonObject>): Unit {
    let id = integer(visit, "id") ?? 0
    let ref = jsonText(visit, "ref")
    let status = jsonText(visit, "status")
    let link = linkTo("visit", id)
    let vehicle = vehicleText(visit.get("vehicle"))
    let balance = match (visit.get("balance")) {
        case Some(found: JsonObject) => found
        case _ => JsonObject()
    }
    let lump = number(balance, "unspecifiedPaid") - (ledger.get(id) ?? 0.0)
    let legacy = max(0.0, lump) + number(balance, "markedPaid")
    let lines = ArrayList<String>()
    let works = jsonObjects(visit.get("works"))
    for (work in works) {
        let name = jsonText(work, "name")
        lines.add("Работа: ${if (name == "") { "без названия" } else { name }}" +
            if (jsonText(work, "status") == "completed") { " (выполнена)" } else { "" })
    }
    for (work in works) {
        for (item in jsonObjects(work.get("items"))) {
            lines.add("Деталь: ${jsonText(item, "name")} × ${jsonScalar(item.get("quantity"))}")
        }
    }
    for (part in jsonObjects(visit.get("parts"))) {
        lines.add("Запчасть: ${jsonText(part, "name")} × ${jsonScalar(part.get("quantity"))}")
    }
    let cancelled = status == "cancelled"
    events.add(historyEvent("visit:${id}", visit.get("at"), "visit",
        "Ремонт ${ref}${if (cancelled) { " — отменён" } else { "" }}",
        joined([vehicle, VISIT_STATUS_RU.get(status) ?? "",
            if (legacy > 0.0) { "оплата ${ruMoney(legacy)} отмечена в ремонте (дата не записана)" } else { "" }]),
        amount: if (cancelled) { None } else { balance.get("total") }, tone: if (cancelled) { "neutral" } else { "" },
        link: link, lines: lines.toArray()))
    for (session in jsonObjects(visit.get("sessions"))) {
        let sessionId = integer(session, "id") ?? 0
        events.add(historyEvent("checkin:${sessionId}", session.get("createdAt"), "checkin",
            "Автомобиль принят в ремонт ${ref}", vehicle, link: link))
        let ended = instantText(session.get("endedAt"))
        if (ended != "") {
            events.add(historyEvent("done:${sessionId}", JsonString(ended), "repair_done", "Ремонт ${ref} завершён",
                vehicle, tone: "success", link: link))
        }
    }
}

func paymentHistory(payment: JsonObject, events: ArrayList<JsonObject>): Unit {
    let allocations = jsonObjects(payment.get("allocations"))
    let method = jsonText(payment, "method")
    let comment = jsonText(payment, "comment")
    let recordedBy = jsonText(payment, "recordedBy")
    events.add(historyEvent("payment:${integer(payment, "id") ?? 0}", payment.get("paidAt"), "payment",
        "Оплата · ${if (method == "cash") { "Наличные" } else if (method == "bank") { "Банк" } else { method }}",
        joined([String.join(allocations |> map { a: JsonObject => "${jsonText(a, "ref")}: ${ruMoney(number(a, "amount"))}" } |>
            collectArray, delimiter: ", "), if (comment == "") { "" } else { "«${comment}»" },
            if (recordedBy == "") { "" } else { "принял ${recordedBy}" }]),
        amount: payment.get("amount"), tone: "success",
        link: if (allocations.size == 1) {
            linkTo(jsonText(allocations[0], "kind"), integer(allocations[0], "id") ?? 0)
        } else {
            None
        }))
}

public func customerHistory(detail: JsonObject): JsonArray {
    let events = ArrayList<JsonObject>()
    for (order in jsonObjects(detail.get("orders"))) {
        orderHistory(order, events)
    }
    let ledger = HashMap<Int64, Float64>()
    for (payment in jsonObjects(detail.get("payments"))) {
        for (allocation in jsonObjects(payment.get("allocations"))) {
            if (jsonText(allocation, "kind") == "visit") {
                let id = integer(allocation, "id") ?? 0
                ledger[id] = (ledger.get(id) ?? 0.0) + number(allocation, "amount")
            }
        }
    }
    for (visit in jsonObjects(detail.get("visits"))) {
        visitHistory(visit, ledger, events)
    }
    for (session in jsonObjects(detail.get("walkInSessions"))) {
        let id = integer(session, "id") ?? 0
        let vehicle = vehicleText(session.get("vehicle"))
        events.add(historyEvent("walkin:${id}", session.get("at"), "checkin", "Визит без записи С-${id}", vehicle,
            link: linkTo("session", id)))
        let ended = instantText(session.get("endedAt"))
        if (ended != "") {
            events.add(historyEvent("walkin-done:${id}", JsonString(ended), "repair_done", "Визит С-${id} завершён", "",
                tone: "success", link: linkTo("session", id)))
        }
    }
    for (payment in jsonObjects(detail.get("payments"))) {
        paymentHistory(payment, events)
    }
    sort(events, by: { a: JsonObject, b: JsonObject =>
        let left = instantText(a.get("at"))
        let right = instantText(b.get("at"))
        if (left != right) {
            if (left == "") { Ordering.GT } else if (right == "") { Ordering.LT } else { right.compare(left) }
        } else {
            jsonText(a, "id").compare(jsonText(b, "id"))
        }
    }, stable: true)
    let history = JsonArray()
    for (event in events) {
        history.add(event)
    }
    history
}
