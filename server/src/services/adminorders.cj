package carmax_server.services

import std.collection.*
import std.convert.*
import std.sort.*
import std.time.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*
import carmax_server.vendors.*

public const ORDER_PAGE_SIZE = 20
public const PROCUREMENT_PAGE_SIZE = 25
const MAX_EXPORT_GROUPS = 2000
const MAX_EXPORT_LINES = 5000
const MAX_FILTER_TEXT = 80
const MAX_ARTICLE_FILTER = 64
const MAX_SUPPLIER_FILTER = 40
const MAX_WAREHOUSE_FILTER = 60
const MAX_REPAIR_DIGITS = 9
const MAX_FULFILMENT_ITEMS = 200
const MAX_PURCHASE_QUANTITY = 99
const OPEN_VISIT_STATUSES = "('scheduled', 'in-progress')"
public let PROCUREMENT_STATUSES = ["pending", "ordered", "shipped", "received", "installed"]
let LINE_FILTERS = ["all", "pending", "ordered", "shipped", "received", "installed"]
let STATUS_FILTERS = ["all", "pending", "ordered", "shipped", "received", "installed", "overdue", "blocking"]
public let ORDER_CHIPS = ["all", "pending", "ordered", "in_transit", "partial", "received", "overdue", "blocking"]
public let ORDER_SOURCES = ["all", "cart", "maxibot", "admin", "repair", "unknown"]
public let ORDER_PAYMENTS = ["all", "unpaid", "partial", "paid", "visit"]
public let ORDER_ARCHIVES = ["all", "active", "history"]
let LEGACY_STATUS_CHIPS = HashMap<String, String>([("pending", "pending"), ("ordered", "ordered"),
    ("shipped", "in_transit"), ("received", "received"), ("installed", "received"), ("overdue", "overdue"),
    ("blocking", "blocking"), ("all", "all")])

let PROCUREMENT_LINES = "lines as (select poi.id, poi.part_order_id, poi.name, poi.brand, poi.article, poi.oem_number, " +
    "poi.quantity, poi.price, poi.vendor_price, poi.source, poi.delivery_label, poi.status, poi.paid, poi.payment_method, " +
    "poi.vin, poi.settled_by_payment_id, poi.handed_over_at, poi.handed_over_by, poi.installed_at, " +
    "coalesce(poi.delivery_date, poi.arrival_date) as eta, po.order_id as order_ref, po.purchase_date, po.reservation_id, " +
    "po.user_id, po.amount_paid as order_amount_paid, po.completed_at as order_completed_at, po.origin, " +
    "u.name as user_name, u.phone as user_phone, u.chat_source, r.client_name, r.status as reservation_status, " +
    "ls.id as session_id, ls.status as session_status, ls.box_number, car.id as car_id, car.make as car_make, " +
    "car.model as car_model, car.year as car_year, car.license_plate as car_plate, " +
    "(poi.status in ('ordered', 'shipped') and coalesce(poi.delivery_date, poi.arrival_date) < now()) as overdue, " +
    "(ls.status = 'active' and poi.status in ('pending', 'ordered', 'shipped')) as blocking " +
    "from part_order_items poi join part_orders po on po.id = poi.part_order_id join users u on u.id = po.user_id " +
    "left join reservations r on r.id = po.reservation_id " +
    "left join lateral (select s.id, s.status, s.box_number from live_sessions s where s.reservation_id = po.reservation_id " +
    "order by (s.status = 'active') desc, s.id desc limit 1) ls on true " +
    "left join lateral (select c.id, c.make, c.model, c.year, c.license_plate from cars c where poi.vin is not null " +
    "and upper(c.vin) = upper(poi.vin) and c.user_id = u.id order by c.id limit 1) car on true)"

let LINE_JSON = "jsonb_build_object('id', l.id, 'orderId', l.part_order_id, 'orderRef', l.order_ref, " +
    "'orderedAt', l.purchase_date, 'part', jsonb_build_object('name', l.name, 'brand', l.brand, 'article', l.article, " +
    "'oemNumber', l.oem_number), 'quantity', l.quantity, 'unitPrice', l.price, 'total', l.price * l.quantity, " +
    "'unitCost', l.vendor_price, 'totalCost', l.vendor_price * l.quantity, 'supplier', lower(l.source), " +
    "'warehouse', l.delivery_label, 'status', l.status, 'eta', l.eta, " +
    "'flags', jsonb_build_object('overdue', l.overdue, 'blocking', l.blocking), 'paid', l.paid, " +
    "'paymentMethod', l.payment_method, 'handedOverAt', l.handed_over_at, 'handedOverBy', l.handed_over_by, " +
    "'installedAt', l.installed_at, 'customer', jsonb_build_object('id', l.user_id, 'name', " +
    "coalesce(nullif(l.user_name, ''), nullif(l.client_name, ''), 'Без имени'), 'phone', l.user_phone, " +
    "'channel', l.chat_source), 'vehicle', case when l.vin is not null then jsonb_build_object('vin', l.vin, " +
    "'carId', l.car_id, 'label', nullif(concat_ws(' ', l.car_make, l.car_model, l.car_year), ''), 'plate', l.car_plate, " +
    "'linked', l.car_id is not null) end, 'repair', case when l.reservation_id is not null then " +
    "jsonb_build_object('id', l.reservation_id, 'status', l.reservation_status, 'sessionId', l.session_id, " +
    "'sessionStatus', l.session_status, 'box', l.box_number) end)"

let ARTICLE_KEY_SQL = "regexp_replace(upper(coalesce(%s, '')), '[^[:alnum:]]', '', 'g')"

func articleKeySql(column: String): String {
    ARTICLE_KEY_SQL.replace("%s", column)
}

public func articleKey(value: String): String {
    String(value.toUpper().toRuneArray() |> filter { c: Rune => c.isLetter() || c.isNumber() } |> collectArray)
}

public class OrderFilters {
    public var from = ""
    public var to = ""
    public var article = ""
    public var supplier = ""
    public var warehouse = ""
    public var customer = ""
    public var customerId: ?Int64 = None
    public var repair: ?Int64 = None
    public var q = ""
    public var status = "all"
    public var state = "all"
    public var line = "all"
    public var source = "all"
    public var payment = "all"
    public var archive = "all"
    public var overdue = false
    public var blocking = false

    public func hasLineFilters(): Bool {
        article != "" || supplier != "" || warehouse != "" || line != "all" || overdue || blocking
    }

    public func anyActive(): Bool {
        q != "" || from != "" || to != "" || customer != "" || customerId.isSome() || repair.isSome() ||
            source != "all" || payment != "all" || hasLineFilters() || state != "all"
    }

    public func toJson(): JsonObject {
        jsonOf([("from", JsonString(from)), ("to", JsonString(to)), ("article", JsonString(article)),
            ("supplier", JsonString(supplier)), ("warehouse", JsonString(warehouse)), ("customer", JsonString(customer)),
            ("customerId", jsonIdOrNull(customerId)), ("repair", jsonIdOrNull(repair)), ("q", JsonString(q)),
            ("status", JsonString(status)), ("state", JsonString(state)), ("line", JsonString(line)),
            ("source", JsonString(source)), ("payment", JsonString(payment)), ("archive", JsonString(archive)),
            ("overdue", JsonBool(overdue)), ("blocking", JsonBool(blocking))])
    }
}

func jsonIdOrNull(value: ?Int64): JsonValue {
    match (value) {
        case Some(id) => JsonInt(id)
        case None => JsonNull()
    }
}

func clippedQuery(request: Request, name: String, limit: Int64): String {
    let runes = (request.query(name) ?? "").trimAscii().toRuneArray()
    String(runes[0..min(runes.size, limit)])
}

func isIsoDate(text: String): Bool {
    let runes = text.toRuneArray()
    runes.size == 10 && runes[4] == r'-' && runes[7] == r'-' &&
        ([0, 1, 2, 3, 5, 6, 8, 9] |> all { i: Int64 => runes[i].isAsciiNumber() })
}

func flagQuery(request: Request, name: String): Bool {
    let value = request.query(name) ?? ""
    value == "1" || value == "true"
}

public func parseOrderFilters(request: Request): OrderFilters {
    let filters = OrderFilters()
    let from = clippedQuery(request, "from", 10)
    let to = clippedQuery(request, "to", 10)
    filters.from = if (isIsoDate(from)) { from } else { "" }
    filters.to = if (isIsoDate(to)) { to } else { "" }
    filters.article = clippedQuery(request, "article", MAX_ARTICLE_FILTER)
    filters.supplier = clippedQuery(request, "supplier", MAX_SUPPLIER_FILTER).toAsciiLower()
    filters.warehouse = clippedQuery(request, "warehouse", MAX_WAREHOUSE_FILTER)
    filters.customer = clippedQuery(request, "customer", MAX_FILTER_TEXT)
    filters.customerId = positiveId(clippedQuery(request, "customerId", MAX_REPAIR_DIGITS + 1))
    let repair = clippedQuery(request, "repair", MAX_REPAIR_DIGITS + 2).trimStart("#")
    filters.repair = if (repair.size <= MAX_REPAIR_DIGITS) { positiveId(repair) } else { None }
    filters.q = clippedQuery(request, "q", MAX_FILTER_TEXT)
    filters.status = choice(request.query("status"), STATUS_FILTERS)
    let chip = clippedQuery(request, "state", 16)
    let legacy = LEGACY_STATUS_CHIPS.get(clippedQuery(request, "status", 16)) ?? "all"
    filters.state = choice(if (chip == "") { legacy } else { chip }, ORDER_CHIPS)
    filters.line = choice(request.query("line").map { v: String => v.toAsciiLower() }, LINE_FILTERS)
    filters.source = choice(request.query("source").map { v: String => v.toAsciiLower() }, ORDER_SOURCES)
    filters.payment = choice(request.query("payment").map { v: String => v.toAsciiLower() }, ORDER_PAYMENTS)
    filters.archive = choice(request.query("archive").map { v: String => v.toAsciiLower() }, ORDER_ARCHIVES)
    filters.overdue = flagQuery(request, "overdue")
    filters.blocking = flagQuery(request, "blocking")
    filters
}

func digitsOf(text: String): String {
    String(text.toRuneArray() |> filter { c: Rune => c.isAsciiNumber() } |> collectArray)
}

func customerClause(params: SqlParams, customer: String): String {
    let like = params.bind("%${customer}%")
    let digits = digitsOf(customer)
    if (digits.size >= MIN_PHONE_SEARCH_DIGITS) {
        "(l.user_name ilike ${like} or l.client_name ilike ${like} or " +
            "regexp_replace(coalesce(l.user_phone, ''), '[^0-9]', '', 'g') like ${params.bind("%${digits}%")})"
    } else {
        "(l.user_name ilike ${like} or l.client_name ilike ${like})"
    }
}

func dayStart(params: SqlParams, date: String): String {
    "(${params.bind(date)}::date)::timestamp at time zone ${params.bind(businessTimeZone())}"
}

func dayEnd(params: SqlParams, date: String): String {
    "(${params.bind(date)}::date + 1)::timestamp at time zone ${params.bind(businessTimeZone())}"
}

func articleClause(params: SqlParams, article: String): ?String {
    let key = articleKey(article)
    if (key == "") {
        return None
    }
    let like = params.bind("%${key}%")
    "(${articleKeySql("l.article")} like ${like} or ${articleKeySql("l.oem_number")} like ${like})"
}

struct OrderSql {
    OrderSql(let orderWhere: String, let lineHit: String, let qLine: String, let qOrder: String) {}
}

func orderSql(filters: OrderFilters, params: SqlParams): OrderSql {
    let order = ArrayList<String>()
    if (filters.from != "") {
        order.add("l.purchase_date >= ${dayStart(params, filters.from)}")
    }
    if (filters.to != "") {
        order.add("l.purchase_date < ${dayEnd(params, filters.to)}")
    }
    if (let Some(id) <- filters.customerId) {
        order.add("l.user_id = ${params.bind(id.toString())}::int")
    }
    if (filters.customer != "") {
        order.add(customerClause(params, filters.customer))
    }
    if (let Some(id) <- filters.repair) {
        order.add("l.reservation_id = ${params.bind(id.toString())}::int")
    }
    if (filters.source != "all") {
        order.add(if (filters.source == "unknown") { "l.origin is null" } else { "l.origin = ${params.bind(filters.source)}" })
    }
    let hit = ArrayList<String>()
    if (let Some(clause) <- articleClause(params, filters.article)) {
        hit.add(clause)
    }
    if (filters.supplier != "") {
        hit.add("lower(l.source) = ${params.bind(filters.supplier)}")
    }
    if (filters.warehouse != "") {
        hit.add("l.delivery_label ilike ${params.bind("%${filters.warehouse}%")}")
    }
    if (filters.line != "all") {
        hit.add("l.status = ${params.bind(filters.line)}")
    }
    if (filters.overdue) {
        hit.add("l.overdue")
    }
    if (filters.blocking) {
        hit.add("l.blocking")
    }
    let (qLine, qOrder) = if (filters.q == "") {
        ("false", "true")
    } else {
        let like = params.bind("%${filters.q}%")
        let digits = digitsOf(filters.q)
        let key = articleKey(filters.q)
        let phone = if (digits.size >= MIN_PHONE_SEARCH_DIGITS) {
            " or regexp_replace(coalesce(l.user_phone, ''), '[^0-9]', '', 'g') like ${params.bind("%${digits}%")}"
        } else {
            ""
        }
        let articles = if (key == "") {
            ""
        } else {
            let keyLike = params.bind("%${key}%")
            " or ${articleKeySql("l.article")} like ${keyLike} or ${articleKeySql("l.oem_number")} like ${keyLike}"
        }
        ("(l.name ilike ${like} or l.brand ilike ${like} or upper(coalesce(l.vin, '')) like " +
            "${params.bind("%${filters.q.toUpper()}%")}${articles})",
            "(l.order_ref = ${params.bind(filters.q.trimStart("#"))} or l.user_name ilike ${like} or " +
            "l.client_name ilike ${like}${phone})")
    }
    OrderSql(whereOf(order), if (hit.isEmpty()) { "true" } else { String.join(hit.toArray(), delimiter: " and ") }, qLine,
        qOrder)
}

func chipSql(state: String): String {
    match (state) {
        case "all" => "true"
        case "overdue" => "overdue"
        case "blocking" => "blocking"
        case _ => "state = '${state}'"
    }
}

func orderGroupsSql(filters: OrderFilters, parts: OrderSql): String {
    let matched = if (filters.hasLineFilters()) { "line_hit" } else { "false" }
    let payment = if (filters.payment == "all") { "true" } else { "payment = '${filters.payment}'" }
    let archive = match (filters.archive) {
        case "history" => "archived"
        case "active" => "not archived"
        case _ => "true"
    }
    "with ${PROCUREMENT_LINES}, base as (select l.*, (${parts.lineHit}) as line_hit, (${parts.qLine}) as q_line, " +
        "(${parts.qOrder}) as q_order from lines l ${parts.orderWhere}), " +
        "grouped as (select part_order_id as order_id, max(purchase_date) as purchase_date, " +
        "bool_or(reservation_id is not null) as attached, count(*)::int as n, " +
        "count(*) filter (where status in ('received', 'installed'))::int as arrived, " +
        "count(*) filter (where status = 'shipped')::int as shipped_n, count(*) filter (where status = 'ordered')::int as ordered_n, " +
        "count(*) filter (where status = 'pending')::int as pending_n, " +
        "coalesce(sum(price * quantity) filter (where paid and settled_by_payment_id is null), 0) " +
        "+ coalesce(max(order_amount_paid), 0) as paid_amount, " +
        "count(*) filter (where handed_over_at is not null)::int as handed_n, max(order_completed_at) as completed_at, " +
        "bool_or(overdue) as overdue, bool_or(blocking) as blocking, bool_or(line_hit and (q_line or q_order)) as included, " +
        "coalesce(sum(price * quantity), 0) as total, " +
        "coalesce(sum(vendor_price * quantity) filter (where vendor_price is not null), 0) as cost, " +
        "count(*) filter (where vendor_price is null)::int as cost_unknown, " +
        "coalesce(sum(price * quantity) filter (where status = 'shipped'), 0) as transit, " +
        "coalesce(sum(price * quantity) filter (where ${matched} or (q_line and line_hit)), 0) as matched " +
        "from base group by part_order_id), " +
        "groups as (select *, case when arrived = n then 'received' when arrived > 0 then 'partial' " +
        "when shipped_n > 0 then 'in_transit' when ordered_n > 0 then 'ordered' else 'pending' end as state, " +
        "case when attached then 'visit' when paid_amount <= 0 then 'unpaid' when paid_amount >= total then 'paid' " +
        "else 'partial' end as payment, (completed_at is not null and handed_n = n) as archived " +
        "from grouped where included), " +
        "scoped as (select * from groups where ${payment} and ${archive}) "
}

func hydrateOrderGroups(db: Db, ids: Array<Int64>, filters: OrderFilters): JsonArray {
    if (ids.isEmpty()) {
        return JsonArray()
    }
    let params = SqlParams([])
    let parts = orderSql(filters, params)
    let idList = params.bind(textArray(ids |> map { id: Int64 => id.toString() } |> collectArray))
    let matched = if (filters.hasLineFilters()) { "line_hit" } else { "false" }
    let found = db.json("with ${PROCUREMENT_LINES}, marked as (select l.*, ${LINE_JSON} || jsonb_build_object('matched', " +
        "(${matched} or (q_line and line_hit))) as json from (select l.*, (${parts.lineHit}) as line_hit, " +
        "(${parts.qLine}) as q_line from lines l where l.part_order_id = any(${idList}::int[])) l) " +
        "select coalesce(jsonb_agg(g.json order by array_position(${idList}::int[], g.id)), '[]')::text from (" +
        "select m.part_order_id as id, jsonb_build_object('id', m.part_order_id, 'ref', max(m.order_ref), " +
        "'createdAt', max(m.purchase_date), 'origin', coalesce(max(m.origin), 'unknown'), " +
        "'originRecorded', max(m.origin) is not null, " +
        "'customer', (array_agg(m.json->'customer' order by m.id))[1], 'repair', (array_agg(m.json->'repair' order by m.id))[1], " +
        "'vehicles', coalesce((select jsonb_agg(v.vehicle) from (select distinct on (upper(x.vin)) x.json->'vehicle' as vehicle " +
        "from marked x where x.part_order_id = m.part_order_id and x.vin is not null order by upper(x.vin), x.id) v), '[]'), " +
        "'suppliers', coalesce(jsonb_agg(distinct lower(m.source)) filter (where m.source is not null), '[]'), " +
        "'warehouses', coalesce(jsonb_agg(distinct m.delivery_label) filter (where m.delivery_label is not null), '[]'), " +
        "'state', case when count(*) filter (where m.status in ('received', 'installed')) = count(*) then 'received' " +
        "when count(*) filter (where m.status in ('received', 'installed')) > 0 then 'partial' " +
        "when bool_or(m.status = 'shipped') then 'in_transit' when bool_or(m.status = 'ordered') then 'ordered' " +
        "else 'pending' end, " +
        "'breakdown', concat_ws(' · ', 'получено ' || nullif(count(*) filter (where m.status in ('received', 'installed')), 0), " +
        "'в пути ' || nullif(count(*) filter (where m.status = 'shipped'), 0), " +
        "'заказано ' || nullif(count(*) filter (where m.status = 'ordered'), 0), " +
        "'запрос ' || nullif(count(*) filter (where m.status = 'pending'), 0)), " +
        "'payment', case when bool_or(m.reservation_id is not null) then 'visit' when max(b.paid) is null or max(b.total) <= 0 " +
        "or max(b.paid) <= 0 then 'unpaid' when max(b.paid) >= max(b.total) then 'paid' else 'partial' end, " +
        "'balance', case when bool_or(m.reservation_id is not null) then null else jsonb_build_object('total', max(b.total), " +
        "'paid', max(b.paid), 'outstanding', max(b.outstanding)) end, " +
        "'handover', case when count(m.handed_over_at) = 0 then 'none' when count(m.handed_over_at) = count(*) then 'all' " +
        "else 'partial' end, 'completedAt', case when count(m.handed_over_at) = count(*) then max(m.order_completed_at) end, " +
        "'flags', jsonb_build_object('overdue', bool_or(m.overdue), 'blocking', bool_or(m.blocking)), " +
        "'totals', jsonb_build_object('total', sum(m.price * m.quantity), 'cost', coalesce(sum(m.vendor_price * m.quantity), 0), " +
        "'costUnknownLines', count(*) filter (where m.vendor_price is null), " +
        "'matched', sum(m.price * m.quantity) filter (where (m.json->>'matched')::boolean)), " +
        "'matchedLines', count(*) filter (where (m.json->>'matched')::boolean), " +
        "'lines', jsonb_agg(m.json order by m.id)) as json from marked m left join order_balances b " +
        "on b.id = m.part_order_id group by m.part_order_id) g", params.array())
    found.asArray()
}

public func listOrders(db: Db, filters: OrderFilters, offset: Int64, limit: Int64): JsonObject {
    let params = SqlParams([])
    let cte = orderGroupsSql(filters, orderSql(filters, params))
    let chip = chipSql(filters.state)
    let limitParam = params.bind(limit.toString())
    let offsetParam = params.bind(offset.toString())
    let page = db.json(cte + "select jsonb_build_object('ids', (select coalesce(jsonb_agg(p.order_id order by p.n), '[]') " +
        "from (select order_id, row_number() over (order by purchase_date desc nulls last, order_id desc) as n from scoped " +
        "where ${chip} order by purchase_date desc nulls last, order_id desc limit ${limitParam}::int " +
        "offset ${offsetParam}::int) p), 'counts', (select jsonb_build_object('all', count(*), " +
        "'pending', count(*) filter (where state = 'pending'), 'ordered', count(*) filter (where state = 'ordered'), " +
        "'in_transit', count(*) filter (where state = 'in_transit'), 'partial', count(*) filter (where state = 'partial'), " +
        "'received', count(*) filter (where state = 'received'), 'overdue', count(*) filter (where overdue), " +
        "'blocking', count(*) filter (where blocking)) from scoped), " +
        "'summary', (select jsonb_build_object('groups', count(*), 'lines', coalesce(sum(n), 0), " +
        "'value', coalesce(sum(total), 0), 'cost', coalesce(sum(cost), 0), 'costUnknownLines', coalesce(sum(cost_unknown), 0), " +
        "'inTransit', coalesce(sum(transit), 0), 'pendingLines', coalesce(sum(pending_n), 0), " +
        "'pendingGroups', count(*) filter (where pending_n > 0), 'matchedValue', coalesce(sum(matched), 0)) " +
        "from scoped where ${chip}))::text", params.array()).asObject()
    let ids = jsonArrayOf(page.get("ids")) |> map { id: JsonValue => id.asInt().getValue() } |> collectArray
    let summary = page.get("summary").getOrThrow().asObject()
    summary.put("scope", JsonString(if (filters.anyActive()) { "filtered" } else { "all" }))
    if (!filters.hasLineFilters() && filters.q == "") {
        summary.put("matchedValue", JsonNull())
    }
    jsonOf([("groups", hydrateOrderGroups(db, ids, filters)), ("total", summary.get("groups").getOrThrow()),
        ("offset", JsonInt(offset)), ("limit", JsonInt(limit)), ("counts", page.get("counts").getOrThrow()),
        ("summary", summary), ("suppliers", supplierCodes(db))])
}

func supplierCodes(db: Db): JsonValue {
    db.json("select coalesce(jsonb_agg(distinct lower(source)), '[]')::text from part_order_items where source is not null", [])
}

public func orderGroup(db: Db, id: Int64): ?JsonObject {
    let groups = hydrateOrderGroups(db, [id], OrderFilters())
    if (groups.size() == 0) { None } else { groups[0].asObject() }
}

public func exportOrderGroups(db: Db, filters: OrderFilters): Array<JsonObject> {
    let params = SqlParams([])
    let cte = orderGroupsSql(filters, orderSql(filters, params))
    let ids = db.json(cte + "select coalesce(jsonb_agg(order_id order by purchase_date desc nulls last, order_id desc), " +
        "'[]')::text from (select order_id, purchase_date from scoped where ${chipSql(filters.state)} " +
        "order by purchase_date desc nulls last, order_id desc limit ${MAX_EXPORT_GROUPS}) p", params.array())
    let all = jsonArrayOf(ids) |> map { id: JsonValue => id.asInt().getValue() } |> collectArray
    let groups = ArrayList<JsonObject>()
    var start = 0
    while (start < all.size) {
        let chunk = all[start..min(start + 200, all.size)]
        for (group in hydrateOrderGroups(db, chunk, filters).getItems()) {
            groups.add(group.asObject())
        }
        start += 200
    }
    groups.toArray()
}

func procurementWhere(filters: OrderFilters, params: SqlParams, includeStatus: Bool): String {
    let clauses = ArrayList<String>()
    if (filters.from != "") {
        clauses.add("l.purchase_date >= ${dayStart(params, filters.from)}")
    }
    if (filters.to != "") {
        clauses.add("l.purchase_date < ${dayEnd(params, filters.to)}")
    }
    if (let Some(clause) <- articleClause(params, filters.article)) {
        clauses.add(clause)
    }
    if (filters.supplier != "") {
        clauses.add("lower(l.source) = ${params.bind(filters.supplier)}")
    }
    if (let Some(id) <- filters.customerId) {
        clauses.add("l.user_id = ${params.bind(id.toString())}::int")
    }
    if (filters.customer != "") {
        clauses.add(customerClause(params, filters.customer))
    }
    if (let Some(id) <- filters.repair) {
        clauses.add("l.reservation_id = ${params.bind(id.toString())}::int")
    }
    if (filters.q != "") {
        let like = params.bind("%${filters.q}%")
        let key = articleKey(filters.q)
        clauses.add("(l.name ilike ${like} or l.brand ilike ${like} or l.user_name ilike ${like} or " +
            "upper(coalesce(l.vin, '')) like ${params.bind("%${filters.q.toUpper()}%")} or l.order_ref = " +
            "${params.bind(filters.q)}" + if (key == "") { "" } else {
                " or ${articleKeySql("l.article")} like ${params.bind("%${key}%")}"
            } + ")")
    }
    if (includeStatus && filters.status != "all") {
        clauses.add(match (filters.status) {
            case "overdue" => "l.overdue"
            case "blocking" => "l.blocking"
            case status => "l.status = ${params.bind(status)}"
        })
    }
    whereOf(clauses)
}

public func listProcurement(db: Db, filters: OrderFilters, offset: Int64, limit: Int64): JsonObject {
    let params = SqlParams([])
    let filtered = procurementWhere(filters, params, true)
    let unfiltered = procurementWhere(filters, params, false)
    let limitParam = params.bind(limit.toString())
    let offsetParam = params.bind(offset.toString())
    let page = db.json("with ${PROCUREMENT_LINES} select jsonb_build_object('lines', (select coalesce(jsonb_agg(p.json " +
        "order by p.n), '[]') from (select ${LINE_JSON} as json, row_number() over (order by l.purchase_date desc nulls last, " +
        "l.id desc) as n from lines l ${filtered} order by l.purchase_date desc nulls last, l.id desc " +
        "limit ${limitParam}::int offset ${offsetParam}::int) p), 'counts', (select jsonb_build_object('all', count(*), " +
        "'pending', count(*) filter (where l.status = 'pending'), 'ordered', count(*) filter (where l.status = 'ordered'), " +
        "'shipped', count(*) filter (where l.status = 'shipped'), 'received', count(*) filter (where l.status = 'received'), " +
        "'installed', count(*) filter (where l.status = 'installed'), 'overdue', count(*) filter (where l.overdue), " +
        "'blocking', count(*) filter (where l.blocking)) from lines l ${unfiltered}), " +
        "'totals', (select jsonb_build_object('value', coalesce(sum(l.price * l.quantity), 0), " +
        "'cost', coalesce(sum(l.vendor_price * l.quantity), 0), 'costUnknownLines', count(*) filter (where l.vendor_price is null), " +
        "'inTransit', coalesce(sum(l.price * l.quantity) filter (where l.status = 'shipped'), 0)) from lines l ${unfiltered}))::text",
        params.array()).asObject()
    let counts = page.get("counts").getOrThrow().asObject()
    page.put("total", counts.get(filters.status) ?? JsonInt(0))
    page.put("offset", JsonInt(offset))
    page.put("limit", JsonInt(limit))
    page.put("suppliers", supplierCodes(db))
    page
}

public func procurementLine(db: Db, id: Int64): ?JsonObject {
    match (db.json("with ${PROCUREMENT_LINES} select jsonb_build_object('line', ${LINE_JSON}, " +
        "'orderLines', coalesce((select jsonb_agg(${LINE_JSON.replace("l.", "o.")} order by o.id) from lines o " +
        "where o.part_order_id = l.part_order_id and o.id <> l.id), '[]'))::text from lines l where l.id = $1::int",
        [id.toString()])) {
        case found: JsonObject => found
        case _ => None
    }
}

struct OrderForFulfilment {
    OrderForFulfilment(let id: Int64, let ref: String, let reservationId: ?Int64, let lines: Array<JsonObject>) {}
}

func lockedOrder(db: Db, orderId: Int64): OrderForFulfilment {
    let order = match (db.json("select jsonb_build_object('ref', order_id, 'reservationId', reservation_id)::text " +
        "from part_orders where id = $1::int for update", [orderId.toString()])) {
        case found: JsonObject => found
        case _ => throw workspaceError(404, "order_not_found", "Заказ не найден")
    }
    let lines = db.json("select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'status', status, " +
        "'handedOverAt', handed_over_at) order by id), '[]')::text from (select * from part_order_items " +
        "where part_order_id = $1::int order by id for update) i", [orderId.toString()])
    OrderForFulfilment(orderId, jsonText(order, "ref"), integer(order, "reservationId"), jsonObjects(lines).toArray())
}

func pickLines(lines: Array<JsonObject>, itemIds: ?Array<Int64>): Array<JsonObject> {
    let wanted = itemIds ?? return lines
    let unique = HashSet<Int64>(wanted)
    if (unique.size == 0) {
        throw workspaceError(400, "no_lines", "Не выбраны позиции")
    }
    let picked = lines |> filter { line: JsonObject => unique.contains(integer(line, "id") ?? 0) } |> collectArray
    if (picked.size != unique.size) {
        throw workspaceError(403, "line_not_in_order", "Позиция не принадлежит этому заказу")
    }
    picked
}

func namedLines(lines: Array<JsonObject>): JsonArray {
    let out = JsonArray()
    for (line in lines) {
        out.add(jsonOf([("id", line.get("id").getOrThrow()), ("name", line.get("name").getOrThrow())]))
    }
    out
}

func idArray(lines: Array<JsonObject>): String {
    textArray(lines |> map { line: JsonObject => (integer(line, "id") ?? 0).toString() } |> collectArray)
}

public func markHandedOver(db: Db, orderId: Int64, itemIds: ?Array<Int64>, actor: String): JsonObject {
    let order = lockedOrder(db, orderId)
    if (order.lines.isEmpty()) {
        throw workspaceError(409, "empty_order", "В заказе нет позиций")
    }
    let picked = pickLines(order.lines, itemIds) |> filter { line: JsonObject => instantText(line.get("handedOverAt")) == "" } |>
        collectArray
    if (picked.isEmpty()) {
        throw workspaceError(409, "already_handed_over", "Выбранные позиции уже выданы клиенту")
    }
    db.query("update part_order_items set handed_over_at = now(), handed_over_by = $2 where id = any($1::int[]) " +
        "and handed_over_at is null", [idArray(picked), actor])
    let before = db.query("select (completed_at is not null)::text from part_orders where id = $1::int", [orderId.toString()])
    refreshOrderCompletion(db, [orderId])
    let after = db.query("select (completed_at is not null)::text from part_orders where id = $1::int", [orderId.toString()])
    let handedAfter = (order.lines |> filter { line: JsonObject => instantText(line.get("handedOverAt")) != "" } |> count) +
        picked.size
    jsonOf([("orderId", JsonInt(orderId)), ("orderRef", JsonString(order.ref)), ("reservationId", jsonIdOrNull(order.reservationId)),
        ("handed", namedLines(picked)), ("whole", JsonBool(handedAfter == order.lines.size)),
        ("completed", if (before == after) { JsonNull() } else { JsonBool(after[0] == Some("true")) })])
}

public func markInstalled(db: Db, orderId: Int64, itemIds: Array<Int64>, actor: String): JsonObject {
    let order = lockedOrder(db, orderId)
    let reservation = order.reservationId ?? throw workspaceError(409, "not_workshop_order",
        "Заказ не связан с ремонтом в нашем сервисе — отметка «Установлено» недоступна")
    let picked = pickLines(order.lines, itemIds)
    for (line in picked) {
        let status = jsonText(line, "status")
        if (status == "installed") {
            throw workspaceError(409, "already_installed", "«${jsonText(line, "name")}» уже установлена")
        }
        if (status != "received") {
            throw workspaceError(409, "not_received", "«${jsonText(line, "name")}» ещё не получена от поставщика")
        }
    }
    let ids = idArray(picked)
    db.query("update part_order_items set status = 'installed', installed_at = now(), installed_by = $2 " +
        "where id = any($1::int[]) and status = 'received'", [ids, actor])
    db.query("update reservation_repair_items set status = 'installed', price_status = case when price_status = 'estimated' " +
        "then 'final' else price_status end where part_order_item_id = any($1::int[])", [ids])
    jsonOf([("orderId", JsonInt(orderId)), ("orderRef", JsonString(order.ref)), ("reservationId", JsonInt(reservation)),
        ("installed", namedLines(picked))])
}

let CSV_HEADER = ["Заказ", "Дата заказа", "Источник", "Статус заказа", "Оплата", "Клиент", "Телефон", "Ремонт",
    "Строк в заказе", "Сумма заказа, ₸", "Деталь", "Бренд", "Артикул", "Кол-во", "Цена клиенту, ₸", "Сумма строки, ₸",
    "Себестоимость строки, ₸", "Поставщик", "Склад", "Статус строки", "Срок поставки", "VIN", "Совпадает с фильтром"]
let ORIGIN_LABELS = HashMap<String, String>([("cart", "Корзина"), ("maxibot", "Maxibot"), ("admin", "Администратор"),
    ("repair", "Ремонтный центр"), ("unknown", "Источник не записан")])
let ORDER_STATE_LABELS = HashMap<String, String>([("pending", "Запрос · не закуплено"), ("ordered", "Заказано у поставщика"),
    ("in_transit", "В пути"), ("partial", "Частично получено"), ("received", "Получено")])
let PAYMENT_STATE_LABELS = HashMap<String, String>([("unpaid", "Не оплачено"), ("partial", "Частично оплачено"),
    ("paid", "Оплачено"), ("visit", "В счёте ремонта")])
let LINE_STATUS_LABELS = HashMap<String, String>([("pending", "Запрос · не закуплено"), ("ordered", "Заказано у поставщика"),
    ("shipped", "В пути"), ("received", "Получено"), ("installed", "Установлено")])
let VENDOR_LABELS = HashMap<String, String>([("rossko", "Rossko"), ("alatrade", "Alatrade"), ("shatem", "Shatem"),
    ("autotrade", "Autotrade")])

public func vendorLabel(source: String): String {
    let key = source.trimAscii().toAsciiLower()
    if (key == "") { "Источник не указан" } else { VENDOR_LABELS.get(key) ?? key }
}

public func csvCell(value: String): String {
    if (value.contains("\"") || value.contains(",") || value.contains("\n") || value.contains(";")) {
        "\"${value.replace("\"", "\"\"")}\""
    } else {
        value
    }
}

public func csvOf(header: Array<String>, rows: ArrayList<Array<String>>): String {
    let out = StringBuilder("\u{feff}")
    out.append(String.join(header |> map { cell: String => csvCell(cell) } |> collectArray, delimiter: ","))
    for (row in rows) {
        out.append("\r\n")
        out.append(String.join(row |> map { cell: String => csvCell(cell) } |> collectArray, delimiter: ","))
    }
    out.append("\r\n")
    out.toString()
}

func stamp(value: ?JsonValue): String {
    let text = instantText(value)
    if (text.size < 16) {
        return text
    }
    "${text[8..10]}.${text[5..7]}.${text[0..4]}, ${text[11..16]}"
}

func objectAt(value: ?JsonValue): JsonObject {
    match (value) {
        case Some(found: JsonObject) => found
        case _ => JsonObject()
    }
}

public func ordersCsv(groups: Array<JsonObject>): String {
    let rows = ArrayList<Array<String>>()
    for (group in groups) {
        let lines = jsonObjects(group.get("lines"))
        let customer = objectAt(group.get("customer"))
        let repair = objectAt(group.get("repair"))
        let totals = objectAt(group.get("totals"))
        for (line in lines) {
            let part = objectAt(line.get("part"))
            let vehicle = objectAt(line.get("vehicle"))
            rows.add([jsonScalar(group.get("ref")), stamp(group.get("createdAt")),
                ORIGIN_LABELS.get(jsonText(group, "origin")) ?? jsonText(group, "origin"),
                ORDER_STATE_LABELS.get(jsonText(group, "state")) ?? jsonText(group, "state"),
                PAYMENT_STATE_LABELS.get(jsonText(group, "payment")) ?? jsonText(group, "payment"),
                jsonText(customer, "name"), jsonText(customer, "phone"),
                if (let Some(id) <- integer(repair, "id")) { "#${id}" } else { "" }, "${lines.size}",
                jsonScalar(totals.get("total")), jsonText(part, "name"), jsonText(part, "brand"), jsonText(part, "article"),
                jsonScalar(line.get("quantity")), jsonScalar(line.get("unitPrice")), jsonScalar(line.get("total")),
                jsonScalar(line.get("totalCost")), vendorLabel(jsonText(line, "supplier")), jsonText(line, "warehouse"),
                LINE_STATUS_LABELS.get(jsonText(line, "status")) ?? jsonText(line, "status"), stamp(line.get("eta")),
                jsonText(vehicle, "vin"), if (jsonTruthy(line.get("matched"))) { "да" } else { "" }])
        }
    }
    csvOf(CSV_HEADER, rows)
}

public func purchaseContext(db: Db, userId: Int64): JsonObject {
    match (db.json("select jsonb_build_object('customerId', u.id, 'name', u.name, 'vehicles', ${CUSTOMER_VEHICLES}, " +
        "'visits', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'status', r.status, 'date', r.date, " +
        "'startTime', r.start_time, 'sessionId', (select s.id from live_sessions s where s.reservation_id = r.id " +
        "and s.status = 'active' limit 1), 'vin', upper(nullif(r.client_car_vin, '')), 'label', " +
        "nullif(concat_ws(' ', r.client_car_make, r.client_car_model), ''), 'plate', r.client_car_license_plate) " +
        "order by r.date desc, r.id desc) from (select * from reservations r where r.client_id = u.id and r.status in " +
        "${OPEN_VISIT_STATUSES} order by r.date desc, r.id desc limit 20) r), '[]'))::text from users u where u.id = $1::int",
        [userId.toString()])) {
        case found: JsonObject => found
        case _ => throw workspaceError(400, "invalid_customer", "Клиент не выбран")
    }
}

public func articleProducts(result: VendorResult, article: String): JsonArray {
    let requested = normalizeArticle(article)
    let seen = HashSet<String>()
    let products = ArrayList<(Bool, Int64, JsonObject)>()
    for (offer in result.analogs) {
        let guid = offer.guid.trimAscii()
        if (guid == "" || !seen.add(guid)) {
            continue
        }
        let exact = normalizeArticle(offer.article) == requested
        products.add((exact, offer.stocks.size, jsonOf([("guid", JsonString(guid)), ("brand", JsonString(offer.brand)),
            ("article", JsonString(offer.article)), ("name", JsonString(offer.name)), ("exact", JsonBool(exact)),
            ("stockCount", JsonInt(offer.stocks.size))])))
    }
    sort(products, by: { a: (Bool, Int64, JsonObject), b: (Bool, Int64, JsonObject) =>
        if (a[0] != b[0]) { if (a[0]) { Ordering.LT } else { Ordering.GT } } else { b[1].compare(a[1]) } }, stable: true)
    let out = JsonArray()
    for (product in products) {
        out.add(product[2])
    }
    out
}

public func procurementOffers(db: Db, guid: String, userId: ?Int64,
    load!: (String) -> ProductOffers = { id: String => loadProductOffers(db, id) }): JsonObject {
    let loaded = load(guid)
    let percent = loyaltyPercentOf(db, userId)
    let (rows, _) = customerOffers(loaded.offers, percent)
    let originals = JsonArray()
    let analogs = JsonArray()
    for (row in rows) {
        let json = jsonCopy(row.json)
        json.put("supplier", JsonString(row.offer.source))
        let stocks = JsonArray()
        for (stock in jsonObjects(row.json.get("stocks"))) {
            let entry = jsonCopy(stock)
            let raw = Int64.tryParse(jsonText(stock, "key")).flatMap { i: Int64 =>
                if (i < row.offer.stocks.size) { Some(row.offer.stocks[i]) } else { None<Stock> } }
            let cost = raw.flatMap { s: Stock => s.vendorPartPrice } ?? 0.0
            entry.put("warehouse", match (raw) {
                case Some(s) where s.place != "" => JsonString(s.place)
                case _ => JsonNull()
            })
            entry.put("cost", if (cost > 0.0) { JsonFloat(cost) } else { JsonNull() })
            entry.put("margin", if (cost > 0.0) { JsonFloat(number(stock, "price") - cost) } else { JsonNull() })
            stocks.add(entry)
        }
        json.put("stocks", stocks)
        if (row.offer.isOriginal) { originals.add(json) } else { analogs.add(json) }
    }
    let pricedFor = match (userId) {
        case Some(id) => db.json("select jsonb_build_object('customerId', id, 'name', name)::text from users where id = $1::int",
            [id.toString()])
        case None => JsonNull()
    }
    jsonOf([("product", loaded.product), ("originals", originals), ("analogs", analogs),
        ("discountPercent", JsonFloat(percent)), ("pricedFor", pricedFor)])
}

public class PurchaseRequest {
    public var userId = 0
    public var vin: ?String = None
    public var reservationId: ?Int64 = None
    public var guid = ""
    public var offerKey = ""
    public var stockKey = ""
    public var quantity = 1
    public var price = 0.0
    public var submissionKey = ""
}

public func parsePurchaseRequest(body: JsonObject): PurchaseRequest {
    let invalid = workspaceError(400, "invalid_purchase", "Проверьте данные закупки")
    let request = PurchaseRequest()
    request.userId = positiveId(jsonScalar(body.get("customerId"))) ?? throw invalid
    let vin = jsonText(body, "vin").trimAscii()
    request.vin = if (vin == "") { None } else { Some(normalizeVin(vin) ?? throw invalid) }
    request.reservationId = positiveId(jsonScalar(body.get("reservationId")))
    let offer = objectAt(body.get("offer"))
    request.guid = jsonText(offer, "guid").trimAscii()
    request.offerKey = jsonText(offer, "offerKey")
    request.stockKey = jsonText(offer, "stockKey")
    request.quantity = integer(offer, "quantity") ?? 0
    request.price = number(offer, "price")
    request.submissionKey = jsonText(body, "submissionKey")
    if (!validCatalogGuid(request.guid) || request.offerKey == "" || request.offerKey.size > 200 ||
        Int64.tryParse(request.stockKey).isNone() || request.stockKey.size > 3 || request.quantity < 1 ||
        request.quantity > MAX_PURCHASE_QUANTITY || request.price <= 0.0) {
        throw invalid
    }
    request
}

public func createProcurementPurchase(db: Db, request: PurchaseRequest,
    load!: (String) -> ProductOffers = { id: String => loadProductOffers(db, id) }): JsonObject {
    let context = purchaseContext(db, request.userId)
    if (let Some(vin) <- request.vin) {
        if (!(jsonObjects(context.get("vehicles")) |> any { v: JsonObject => jsonText(v, "vin") == vin })) {
            throw workspaceError(422, "vehicle_not_owned", "Этот автомобиль не принадлежит выбранному клиенту.")
        }
    }
    let visit = match (request.reservationId) {
        case Some(id) => (jsonObjects(context.get("visits")) |> filter { v: JsonObject => integer(v, "id") == Some(id) } |>
            first) ?? throw workspaceError(422, "repair_not_owned", "Этот ремонт не принадлежит клиенту или уже закрыт.")
        case None => None<JsonObject>
    }
    let loaded = load(request.guid)
    let (rows, _) = customerOffers(loaded.offers, loyaltyPercentOf(db, request.userId))
    let unavailable = workspaceError(409, "offer_unavailable", "Это предложение больше недоступно у поставщика. Обновите список.")
    let offer = (rows |> filter { row: OfferRow => offerKeyOf(row.offer) == request.offerKey } |> first)?.offer ?? throw unavailable
    let index = Int64.parse(request.stockKey)
    if (index >= offer.stocks.size) {
        throw unavailable
    }
    let stock = offer.stocks[index]
    let price = numeric(stock.partPrice)
    if (price.isNaN() || Int64(price * CENTS + 0.5) != Int64(request.price * CENTS + 0.5)) {
        throw workspaceError(409, "price_changed", "Цена изменилась после проверки. Обновите предложения и проверьте снова.")
    }
    let step = max(stock.multiplicity, 1)
    let quantity = (request.quantity + step - 1) / step * step
    if (let Some(available) <- optionalCount(Some(stock.inventory))) {
        if (available > 0 && quantity > available) {
            throw workspaceError(409, "not_enough_stock", "На складе только ${available} шт.")
        }
    }
    let line = OrderLine()
    line.partName = offer.name
    line.brand = offer.brand
    line.article = offer.article
    line.oemNumber = if (jsonTruthy(loaded.product.get("isOriginal"))) { jsonText(loaded.product, "article") } else { "" }
    line.orderQuantity = quantity
    line.partPrice = price
    line.listPartPrice = stock.listPartPrice
    line.vendorPartPrice = stock.vendorPartPrice ?? price
    line.source = offer.source
    line.deliveryLabel = stock.place
    line.arrivalDate = stock.deliveryStart
    let vin = request.vin ?? visit.map { v: JsonObject => jsonText(v, "vin") } ?? ""
    let (orderId, created) = insertPartOrder(db, request.userId, [line], vin, 0.0, "admin:${request.submissionKey}", "admin")
    if (!created) {
        throw workspaceError(409, "duplicate_submission", "Эта закупка уже создана.")
    }
    let sessionId = visit.flatMap { v: JsonObject => integer(v, "sessionId") }
    if (let Some(found) <- visit) {
        let reservation = integer(found, "id").getOrThrow()
        db.query("update part_orders set reservation_id = $2::int where id = $1::int", [orderId.toString(), reservation.toString()])
        if (let Some(session) <- sessionId) {
            db.query("insert into session_events (session_id, direction, type, payload) values ($1::int, 'admin', " +
                "'part_order_attached', jsonb_build_object('partOrderId', $2::int))", [session.toString(), orderId.toString()])
        }
    }
    let itemId = db.query("select id::text from part_order_items where part_order_id = $1::int order by id limit 1",
        [orderId.toString()])
    jsonOf([("partOrderId", JsonInt(orderId)), ("itemId", jsonIdOrNull(itemId[0].flatMap { v: String => Int64.tryParse(v) })),
        ("sessionId", jsonIdOrNull(sessionId)), ("line", jsonOf([("name", JsonString(line.partName)),
        ("brand", JsonString(line.brand)), ("article", JsonString(line.article)), ("quantity", JsonInt(quantity)),
        ("price", JsonFloat(price)), ("cost", JsonFloat(line.vendorPartPrice)), ("supplier", JsonString(vendorLabel(line.source))),
        ("warehouse", JsonString(line.deliveryLabel)), ("status", JsonString("pending"))]))])
}

public func updatePartOrderState(db: Db, orderId: Int64, body: JsonObject): (Int64, ?String) {
    let fields = body.getFields()
    if (fields.size == 0 || (fields.keys() |> any { key: String => key != "status" && key != "paymentMethod" })) {
        throw workspaceError(400, "invalid_state", "Body must contain only status and/or paymentMethod")
    }
    let status = body.get("status").map { value: JsonValue => jsonScalar(Some(value)) }
    if (let Some(next) <- status) {
        if (!PROCUREMENT_STATUSES.contains(next)) {
            throw workspaceError(400, "invalid_state", "Unsupported part order status")
        }
    }
    let method: ??String = match (body.get("paymentMethod")) {
        case Some(_: JsonNull) => Some(None)
        case Some(value) =>
            let text = jsonScalar(Some(value))
            if (!LINE_PAYMENT_METHODS.contains(text)) {
                throw workspaceError(400, "invalid_state", "Unsupported payment method")
            }
            Some(Some(text))
        case None => None
    }
    let updated = db.query("update part_order_items set status = coalesce($2, status), payment_method = case when $3::boolean " +
        "then $4 else payment_method end, paid = case when $3::boolean then $4 is not null else paid end " +
        "where part_order_id = $1::int returning id::text", [orderId.toString(), status, method.isSome().toString(),
        method ?? None])
    if (updated.isEmpty()) {
        throw workspaceError(404, "not_found", "Order not found")
    }
    (updated.size, status)
}

public class AdminOrders {
    let articleLimiter = FixedWindowLimiter(20, Duration.minute)
    let offersLimiter = FixedWindowLimiter(60, Duration.minute)

    public AdminOrders(let db: Db, let auth: Auth, let events: Events) {}

    public func register(router: Router): Unit {
        router.get("/api/admin/workspace/orders", orders)
        router.get("/api/admin/workspace/orders/export", exportOrders)
        router.get("/api/admin/workspace/orders/:id", order)
        router.post("/api/admin/workspace/orders/:id/fulfilment", fulfilment)
        router.get("/api/admin/workspace/procurement", procurement)
        router.post("/api/admin/workspace/procurement", purchase)
        router.get("/api/admin/workspace/procurement/context", context)
        router.post("/api/admin/workspace/procurement/article", article)
        router.post("/api/admin/workspace/procurement/offers", offers)
        router.get("/api/admin/workspace/procurement/:id", procurementDetail)
        router.get("/api/admin/part-orders/:key", partOrder)
        router.patch("/api/admin/part-orders/:key", partOrderState)
    }

    func partOrderId(request: Request): Int64 {
        let key = request.param("key")
        let prefix = "part_order:"
        if (!key.startsWith(prefix)) {
            throw workspaceError(400, "invalid_order", "Invalid order key")
        }
        positiveId(key[prefix.size..]) ?? throw workspaceError(400, "invalid_order", "Invalid order key")
    }

    func partOrder(request: Request): Response {
        auth.requireAdmin(request)
        ok(jsonOf([("order", orderGroup(db, partOrderId(request)) ?? throw workspaceError(404, "not_found", "Order not found"))]))
    }

    func partOrderState(request: Request): Response {
        auth.requireAdmin(request)
        let id = partOrderId(request)
        let body = request.json()
        let (itemCount, status) = updatePartOrderState(db, id, body)
        events.publish("order.updated", id)
        if (let Some(next) <- status) {
            notifyPartOrderStatus(db, events, id, next)
        }
        ok(jsonOf([("ok", JsonBool(true)), ("orderId", JsonInt(id)), ("itemCount", JsonInt(itemCount))]))
    }

    func orders(request: Request): Response {
        auth.requireAdmin(request)
        let filters = parseOrderFilters(request)
        let page = listOrders(db, filters, pageOffset(request), ORDER_PAGE_SIZE)
        page.put("filters", filters.toJson())
        ok(page)
    }

    func exportOrders(request: Request): Response {
        auth.requireAdmin(request)
        Response(200, ordersCsv(exportOrderGroups(db, parseOrderFilters(request))), headers: [
            ("Content-Type", "text/csv; charset=utf-8"), ("Content-Disposition", "attachment; filename=\"carmax-orders.csv\""),
            ("Cache-Control", "private, no-store")])
    }

    func order(request: Request): Response {
        auth.requireAdmin(request)
        let id = positiveId(request.param("id")) ?? throw workspaceError(400, "invalid_id", "Некорректный номер заказа")
        let group = orderGroup(db, id) ?? throw workspaceError(404, "not_found", "Заказ не найден")
        ok(jsonOf([("group", group)]))
    }

    func fulfilment(request: Request): Response {
        let session = auth.requireAdmin(request)
        let orderId = positiveId(request.param("id")) ?? throw workspaceError(404, "invalid_order", "Заказ не найден")
        let body = request.json()
        let action = jsonText(body, "action")
        let rawIds = body.get("itemIds")
        let itemIds = match (rawIds) {
            case Some(list: JsonArray) =>
                let ids = list.getItems() |> map { v: JsonValue => positiveId(jsonScalar(v)) ?? 0 } |> collectArray
                if (ids.isEmpty() || ids.size > MAX_FULFILMENT_ITEMS || ids.contains(0)) {
                    throw workspaceError(400, "invalid_request", "Проверьте выбранные позиции")
                }
                Some(ids)
            case _ => None<Array<Int64>>
        }
        if (action != "handover" && action != "install") {
            throw workspaceError(400, "invalid_request", "Проверьте выбранные позиции")
        }
        if (action == "install" && itemIds.isNone()) {
            throw workspaceError(400, "no_lines", "Выберите установленные позиции")
        }
        let actor = adminActor(session)
        let (duplicate, result) = runAudited(db, AuditedMutation(actor, if (action == "handover") { "order.handover" } else {
            "order.install" }, "order", jsonText(body, "submissionKey"), jsonOf([("orderId", JsonInt(orderId)),
            ("itemIds", rawIds ?? JsonNull())]))) {
            (orderId.toString(), if (action == "handover") {
                markHandedOver(db, orderId, itemIds, actor)
            } else {
                markInstalled(db, orderId, itemIds.getOrThrow(), actor)
            })
        }
        let response = jsonOf([("duplicate", JsonBool(duplicate))])
        if (let Some(fields) <- (result as JsonObject)) {
            if (!duplicate) {
                events.publish("order.updated", orderId)
                if (let Some(reservation) <- integer(fields, "reservationId")) {
                    events.publish("booking.updated", reservation)
                }
                events.publish("customer.updated", 0)
            }
            for ((key, value) in fields.getFields()) {
                response.put(key, value)
            }
        }
        ok(response)
    }

    func procurement(request: Request): Response {
        auth.requireAdmin(request)
        let filters = parseOrderFilters(request)
        let page = listProcurement(db, filters, pageOffset(request), pageLimit(request, PROCUREMENT_PAGE_SIZE))
        page.put("filters", filters.toJson())
        ok(page)
    }

    func procurementDetail(request: Request): Response {
        auth.requireAdmin(request)
        let id = positiveId(request.param("id")) ?? throw workspaceError(400, "invalid_id", "Invalid line id")
        ok(procurementLine(db, id) ?? throw workspaceError(404, "not_found", "Позиция не найдена"))
    }

    func context(request: Request): Response {
        auth.requireAdmin(request)
        let id = positiveId(request.query("customerId") ?? "") ?? throw workspaceError(400, "invalid_customer", "Клиент не выбран")
        ok(purchaseContext(db, id))
    }

    func article(request: Request): Response {
        let session = auth.requireAdmin(request)
        let article = jsonText(request.json(), "article").trimAscii()
        if (article == "" || article.size > MAX_ARTICLE_FILTER || (article.toRuneArray() |> any { c: Rune => UInt32(c) < 32 || UInt32(c) == 127 })) {
            throw workspaceError(400, "invalid_article", "Введите артикул")
        }
        throttle(articleLimiter, "admin:${adminActor(session)}")
        try {
            let mapped = mapRosskoOffers(searchRosskoArticle(db, article), article)
            ok(jsonOf([("article", JsonString(article)), ("products", articleProducts(mapped, article))]))
        } catch (e: VendorError) {
            if (e.code == "invalid_part_number") {
                throw workspaceError(400, "invalid_article", "Похоже, это не артикул")
            }
            throw catalogFailure(e)
        }
    }

    func offers(request: Request): Response {
        let session = auth.requireAdmin(request)
        let body = request.json()
        let guid = jsonText(body, "guid").trimAscii()
        if (!validCatalogGuid(guid)) {
            throw workspaceError(400, "invalid_guid", "Invalid part")
        }
        throttle(offersLimiter, "admin:${adminActor(session)}")
        try {
            ok(procurementOffers(db, guid, positiveId(jsonScalar(body.get("customerId")))))
        } catch (e: VendorError) {
            throw catalogFailure(e)
        }
    }

    func purchase(request: Request): Response {
        let session = auth.requireAdmin(request)
        let body = request.json()
        let input = parsePurchaseRequest(body)
        let (duplicate, result) = runAudited(db, AuditedMutation(adminActor(session), "procurement.purchase", "customer",
            input.submissionKey, body)) {
            (input.userId.toString(), createProcurementPurchase(db, input))
        }
        if (!duplicate) {
            if (let Some(fields) <- (result as JsonObject)) {
                events.publish("order.created", integer(fields, "partOrderId") ?? 0)
                if (let Some(sessionId) <- integer(fields, "sessionId")) {
                    events.publish("session.updated", sessionId)
                }
            }
        }
        ok(jsonOf([("duplicate", JsonBool(duplicate)), ("purchase", result)]), status: if (duplicate) { 200 } else { 201 })
    }
}

func catalogFailure(e: VendorError): ApiError {
    workspaceError(CATALOG_ERROR_STATUS.get(e.code) ?? 502, e.code, "Catalog request failed")
}
