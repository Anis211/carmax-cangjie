package carmax_server.services

import std.collection.*
import std.convert.*
import std.math.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

const MAX_SELECTION_QUANTITY = 99
const MAX_SELECTION_COST = 50000000.0
let DEMO_NOTICE = "Демонстрационный режим — заказ поставщику не отправляется"
let DEMO_DONE_MESSAGE = "Предпросмотр завершён. Реальный заказ не отправлен."
let SELECTION_CURRENCY = "₸"

func selectionError(status: UInt16, code: String, message: String, details!: ?JsonValue = None): ApiError {
    workspaceError(status, code, message, details: details)
}

public func cleanSelectionVin(value: String): String {
    let runes = value.toUpper().toRuneArray() |> filter { c: Rune => (c >= r'A' && c <= r'Z') || (c >= r'0' && c <= r'9') } |>
        collectArray
    String(runes[..min(runes.size, VIN_LENGTH)])
}

public func isCatalogVin(vin: String): Bool {
    vin.size == VIN_LENGTH && (vin.toRuneArray() |> all { c: Rune => c != r'I' && c != r'O' && c != r'Q' })
}

public func orderSelectionContext(db: Db, orderId: Int64): ?JsonObject {
    let order = objectAt(db.json("select jsonb_build_object('orderId', o.id, 'ref', coalesce(o.order_id, o.id::text), 'orderedAt', " +
        "o.purchase_date, 'userId', o.user_id, 'repairId', o.reservation_id, 'clientDiscountPercent', o.client_discount_percent, " +
        "'name', coalesce(nullif(u.name, ''), r.client_name, 'Без имени'), 'phone', u.phone, 'visitVin', upper(r.client_car_vin), " +
        "'visitLabel', nullif(concat_ws(' ', r.client_car_make, r.client_car_model, r.client_car_year), ''), 'lines', " +
        "coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'name', i.name, 'brand', i.brand, 'article', i.article, " +
        "'quantity', i.quantity, 'status', i.status, 'vin', upper(i.vin)) order by i.id) from part_order_items i where " +
        "i.part_order_id = o.id), '[]'))::text from part_orders o join users u on u.id = o.user_id left join reservations r on " +
        "r.id = o.reservation_id where o.id = $1::int", [orderId.toString()]))
    let lines = jsonObjects(order.get("lines"))
    if (integer(order, "orderId").isNone() || lines.isEmpty()) {
        return None
    }
    let vins = ArrayList<String>()
    let cleanLines = JsonArray()
    for (line in lines) {
        let vin = cleanSelectionVin(jsonText(line, "vin"))
        if (isCatalogVin(vin) && !vins.contains(vin)) {
            vins.add(vin)
        }
        let copy = jsonCopy(line)
        copy.put("vin", jsonOrNull(vin.emptyToNone()))
        cleanLines.add(copy)
    }
    let visitVin = cleanSelectionVin(jsonText(order, "visitVin"))
    if (vins.isEmpty() && isCatalogVin(visitVin)) {
        vins.add(visitVin)
    }
    let vehicles = JsonArray()
    for (vin in vins) {
        let car = objectAt(db.json("select jsonb_build_object('id', id, 'label', nullif(concat_ws(' ', make, model, year), ''), " +
            "'plate', license_plate)::text from cars where user_id = $1::int and upper(vin) = $2 order by id limit 1",
            [jsonScalar(order.get("userId")), vin]))
        let lineIds = JsonArray()
        for (line in jsonObjects(cleanLines) where jsonText(line, "vin") == vin) {
            lineIds.add(line.get("id").getOrThrow())
        }
        let fromVisit = vin == visitVin && lineIds.size() == 0
        let label = car.get("label").flatMap { v: JsonValue => if (v is JsonNull) { None } else { v } } ??
            (if (fromVisit) { order.get("visitLabel") ?? JsonNull() } else { JsonNull() })
        vehicles.add(jsonOf([("key", JsonString("order:${vin}")), ("kind", JsonString("order")), ("vin", JsonString(vin)),
            ("carId", car.get("id") ?? JsonNull()), ("label", label), ("plate", car.get("plate") ?? JsonNull()),
            ("linked", JsonBool(integer(car, "id").isSome())), ("lineIds", lineIds)]))
    }
    Some(jsonOf([("orderId", order.get("orderId").getOrThrow()), ("ref", order.get("ref").getOrThrow()),
        ("orderedAt", order.get("orderedAt") ?? JsonNull()), ("customer", jsonOf([("userId", order.get("userId").getOrThrow()),
        ("name", order.get("name").getOrThrow()), ("phone", order.get("phone") ?? JsonNull())])),
        ("repairId", order.get("repairId") ?? JsonNull()), ("clientDiscountPercent", order.get("clientDiscountPercent") ??
        JsonInt(0)), ("vehicles", vehicles), ("lines", cleanLines)]))
}

func contextLines(context: JsonObject): ArrayList<JsonObject> {
    jsonObjects(context.get("lines"))
}

func discountOf(context: JsonObject): Float64 {
    match (context.get("clientDiscountPercent")) {
        case Some(v: JsonFloat) => v.getValue()
        case Some(v: JsonInt) => Float64(v.getValue())
        case _ => 0.0
    }
}

public func resolveSelectionVehicle(db: Db, context: JsonObject, raw: JsonObject): JsonObject {
    let kind = jsonText(raw, "kind")
    let vin = cleanSelectionVin(jsonText(raw, "vin"))
    let own = jsonObjects(context.get("vehicles")) |> filter { v: JsonObject => jsonText(v, "vin") == vin } |> first<JsonObject>
    match (kind) {
        case "order" =>
            let vehicle = own ?? throw selectionError(400, "vehicle_not_in_order", "Этого VIN нет в заказе")
            jsonOf([("key", vehicle.get("key").getOrThrow()), ("kind", JsonString("order")), ("vin", JsonString(vin)),
                ("label", vehicle.get("label") ?? JsonNull()), ("carId", vehicle.get("carId") ?? JsonNull()),
                ("referenceId", JsonNull())])
        case "entered" =>
            if (!isCatalogVin(vin)) {
                throw selectionError(400, "invalid_vin", "Проверьте VIN: 17 латинских букв и цифр без I, O, Q")
            }
            if (let Some(vehicle) <- own) {
                return resolveSelectionVehicle(db, context, jsonOf([("kind", JsonString("order")), ("vin", JsonString(vin))]))
            }
            let label = normalizeName(jsonText(raw, "label")).toRuneArray()
            jsonOf([("key", JsonString("entered:${vin}")), ("kind", JsonString("entered")), ("vin", JsonString(vin)),
                ("label", jsonOrNull(String(label[..min(label.size, 120)]).emptyToNone())), ("carId", JsonNull()),
                ("referenceId", JsonNull())])
        case "reference" =>
            let referenceId = integer(raw, "referenceId") ?? throw selectionError(400, "invalid_reference",
                "Выберите автомобиль из базы VIN")
            let record = objectAt(db.json("select jsonb_build_object('type', identifier_type, 'compact', identifier_compact, " +
                "'title', coalesce(nullif(concat_ws(' ', make, model), ''), name, 'Справочный автомобиль'), 'yearText', year_text)" +
                "::text from reference_vehicles where id = $1::int and archived_at is null", [referenceId.toString()]))
            if (jsonText(record, "type") == "") {
                throw selectionError(400, "invalid_reference", "Запись базы VIN не найдена или в архиве")
            }
            let recordVin = cleanSelectionVin(jsonText(record, "compact"))
            if (jsonText(record, "type") != "vin" || !isCatalogVin(recordVin) || recordVin != vin) {
                throw selectionError(400, "invalid_reference", "Запись базы VIN не соответствует этому VIN")
            }
            let parts = [jsonText(record, "title"), jsonText(record, "yearText")] |> filter { p: String => p != "" } |> collectArray
            jsonOf([("key", JsonString("reference:${referenceId}")), ("kind", JsonString("reference")), ("vin", JsonString(vin)),
                ("label", JsonString(String.join(parts, delimiter: ", "))), ("carId", JsonNull()), ("referenceId",
                JsonInt(referenceId))])
        case _ => throw selectionError(400, "vehicle_required", "Выберите автомобиль для подбора")
    }
}

public func openOrderPartsRequest(db: Db, context: JsonObject, vehicle: JsonObject, actor: String): JsonObject {
    let orderId = integer(context, "orderId").getOrThrow()
    let vin = jsonText(vehicle, "vin")
    let customer = objectAt(context.get("customer"))
    let plate = jsonObjects(context.get("vehicles")) |> filter { v: JsonObject => jsonText(v, "vin") == vin } |>
        map { v: JsonObject => jsonText(v, "plate") } |> first<String>
    let inserted = db.query("insert into parts_requests (part_order_id, customer_user_id, customer_name, customer_phone, car_id, " +
        "vin, license_plate, vehicle_label, vin_kind, reference_vehicle_id, published_by) values ($1::int, $2::int, left($3, 160), " +
        "left($4, 32), $5::int, $6, $7, left($8, 160), $9, $10::int, $11) on conflict do nothing returning id::text",
        [orderId.toString(), jsonScalar(customer.get("userId")), jsonText(customer, "name"), jsonText(customer, "phone").emptyToNone(),
            jsonScalar(vehicle.get("carId")).emptyToNone(), vin.emptyToNone(), (plate ?? "").emptyToNone(),
            jsonText(vehicle, "label").emptyToNone(), jsonText(vehicle, "kind"), jsonScalar(vehicle.get("referenceId")).emptyToNone(),
            actor])
    let created = !inserted.isEmpty()
    let requestId = Int64.parse(if (created) { inserted[0].getOrThrow() } else {
        db.query("select id::text from parts_requests where part_order_id = $1::int and coalesce(vin, '') = $2",
            [orderId.toString(), vin])[0].getOrThrow() })
    let all = contextLines(context)
    let own = if (jsonText(vehicle, "kind") == "order") {
        all |> filter { l: JsonObject => jsonText(l, "vin") == vin || jsonText(l, "vin") == "" } |> collectArray
    } else {
        all |> filter { l: JsonObject => jsonText(l, "vin") == "" } |> collectArray
    }
    let lines = if (own.isEmpty()) { all.toArray() } else { own }
    var queued = 0
    for (i in 0..lines.size) {
        let line = lines[i]
        let note = [jsonText(line, "brand"), jsonText(line, "article")] |> filter { p: String => p != "" } |> collectArray
        let quantity = integer(line, "quantity") ?? 0
        let added = db.query("insert into parts_request_lines (request_id, draft_local_id, sort_order, name, quantity, notes, " +
            "order_item_id, in_basket) values ($1::int, $2, $3::int, left($4, 200), $5::int, left($6, 300), $7::int, $8::bool) " +
            "on conflict do nothing returning in_basket::text", [requestId.toString(), "order_item:${jsonScalar(line.get("id"))}",
            i.toString(), jsonText(line, "name").emptyToNone() ?? "Деталь", if (quantity >= 1 && quantity <= MAX_SELECTION_QUANTITY) {
                quantity.toString() } else { None<String> }, if (note.isEmpty()) { None<String> } else {
                "В заказе: ${String.join(note, delimiter: " · ")}" }, jsonScalar(line.get("id")),
            (jsonText(line, "status") == "pending").toString()])
        if (added.get(0) == Some(Some("true"))) {
            queued++
        }
    }
    jsonOf([("requestId", JsonInt(requestId)), ("created", JsonBool(created)), ("queued", JsonInt(queued))])
}

func selectionText(value: String, maxLength: Int64): ?String {
    let runes = normalizeName(value).toRuneArray()
    if (runes.isEmpty()) { None } else { String(runes[..min(runes.size, maxLength)]) }
}

func selectionMoney(value: ?JsonValue): ?Float64 {
    let amount = match (value) {
        case Some(v: JsonInt) => Float64(v.getValue())
        case Some(v: JsonFloat) => v.getValue()
        case Some(v: JsonString) => Float64.tryParse(v.getValue()) ?? return None
        case _ => return None
    }
    if (amount <= 0.0 || amount > MAX_SELECTION_COST || amount.isNaN()) { None } else { round(amount * 100.0) / 100.0 }
}

func selectionDelivery(value: String): ?String {
    let text = selectionText(value, 64) ?? return None
    if (text.size >= 10 && isIsoDate(text[..10])) { text } else { None }
}

func selectionImage(value: String): ?String {
    let text = selectionText(value, 500) ?? return None
    let safe = !(text.toRuneArray() |> any { c: Rune => c == r'"' || c == r'\'' || c == r'<' || c == r'>' || c == r' ' })
    if ((text.toLower().startsWith("https://") && safe) || (text.startsWith("/api/images/") &&
        (text["/api/images/".size..].toRuneArray() |> all { c: Rune => c.isAsciiNumber() }) && text.size > "/api/images/".size)) {
        text
    } else {
        None
    }
}

public func selectionQuantity(value: ?Int64): Int64 {
    match (value) {
        case Some(q) where q >= 1 && q <= MAX_SELECTION_QUANTITY => q
        case _ => throw selectionError(400, "invalid_quantity", "Количество — от 1 до ${MAX_SELECTION_QUANTITY}")
    }
}

public func customerUnitPrice(unitCost: ?Float64, discountPercent: Float64): ?Float64 {
    let cost = unitCost ?? return None
    if (!isPriceable(cost)) { None } else { discountedPrice(applyRetailMargin(cost), discountPercent) }
}

func upperAlnum(value: String): String {
    String(value.toUpper().toRuneArray() |> filter { c: Rune => c.isLetter() || c.isNumber() } |> collectArray)
}

public func selectionLineKey(guid: String, brand: String, article: String, supplier: String, warehouse: String,
    vehicleKey: String, requestItemId: ?Int64): String {
    let identity = JsonArray()
    for (part in [guid, upperAlnum(brand), upperAlnum(article), supplier.trimAscii().toAsciiLower(),
        warehouse.trimAscii().toLower(), vehicleKey, requestItemId.map { id: Int64 => id.toString() } ?? ""]) {
        identity.add(JsonString(part))
    }
    sha256(identity.toString())
}

func requestItemFor(context: JsonObject, requestItemId: ?Int64): ?Int64 {
    let lines = contextLines(context)
    match (requestItemId) {
        case None => if (lines.size == 1) { integer(lines[0], "id") } else { None }
        case Some(id) =>
            if (!(lines |> any { l: JsonObject => integer(l, "id") == Some(id) })) {
                throw selectionError(400, "request_line_not_in_order", "Эта позиция не из этого заказа")
            }
            id
    }
}

public struct SelectionEntry {
    public SelectionEntry(public let source: String, public let guid: ?String, public let offerRef: ?String,
        public let candidateId: ?Int64, public let partsRequestLineId: ?Int64, public let brand: String,
        public let article: String, public let name: String, public let supplier: ?String, public let warehouse: ?String,
        public let deliveryStart: ?String, public let deliveryEnd: ?String, public let inventory: ?Int64,
        public let unitCost: ?Float64, public let imageUrl: ?String, public let vehicle: JsonObject,
        public let requestItemId: ?Int64) {}
}

func upsertSelection(db: Db, admin: String, context: JsonObject, entry: SelectionEntry, quantity: Int64): JsonObject {
    let orderId = jsonScalar(context.get("orderId"))
    let lineKey = selectionLineKey(entry.guid ?? "", entry.brand, entry.article, entry.supplier ?? "", entry.warehouse ?? "",
        jsonText(entry.vehicle, "key"), entry.requestItemId)
    let existing = objectAt(db.json("select jsonb_build_object('id', id, 'quantity', quantity)::text from admin_selection_items " +
        "where admin_phone = $1 and part_order_id = $2::int and line_key = $3 for update", [admin, orderId, lineKey]))
    let next = min(MAX_SELECTION_QUANTITY, (integer(existing, "quantity") ?? 0) + quantity)
    if (let Some(stock) <- entry.inventory) {
        if (stock > 0 && next > stock) {
            throw selectionError(409, "not_enough_stock", "На складе ${stock} шт", details: jsonOf([("inventory", JsonInt(stock))]))
        }
    }
    let price = customerUnitPrice(entry.unitCost, discountOf(context))
    let params: Array<?String> = [admin, orderId, lineKey, entry.source, entry.guid, entry.offerRef,
        entry.candidateId.map { v: Int64 => v.toString() }, entry.brand, entry.article, entry.name, entry.supplier,
        entry.supplier.map { s: String => vendorLabel(s) }, entry.warehouse, entry.deliveryStart, entry.deliveryEnd,
        entry.inventory.map { v: Int64 => v.toString() }, next.toString(), entry.unitCost.map { v: Float64 => v.toString() },
        price.map { v: Float64 => v.toString() }, entry.imageUrl, entry.vehicle.toString(),
        entry.requestItemId.map { v: Int64 => v.toString() }, entry.partsRequestLineId.map { v: Int64 => v.toString() }]
    let id = db.query("insert into admin_selection_items (admin_phone, part_order_id, line_key, source, product_guid, offer_ref, " +
        "candidate_id, brand, article, name, supplier, supplier_label, warehouse, delivery_start, delivery_end, inventory, " +
        "quantity, unit_cost, unit_price, image_url, vehicle, request_item_id, parts_request_line_id) values ($1, $2::int, $3, $4, " +
        "$5, $6, $7::int, $8, $9, $10, $11, $12, $13, $14, $15, $16::int, $17::int, $18::numeric, $19::numeric, $20, $21::jsonb, " +
        "$22::int, $23::int) on conflict (admin_phone, part_order_id, line_key) do update set source = excluded.source, " +
        "product_guid = excluded.product_guid, offer_ref = excluded.offer_ref, candidate_id = excluded.candidate_id, brand = " +
        "excluded.brand, article = excluded.article, name = excluded.name, supplier = excluded.supplier, supplier_label = " +
        "excluded.supplier_label, warehouse = excluded.warehouse, delivery_start = excluded.delivery_start, delivery_end = " +
        "excluded.delivery_end, inventory = excluded.inventory, quantity = excluded.quantity, unit_cost = excluded.unit_cost, " +
        "unit_price = excluded.unit_price, image_url = excluded.image_url, vehicle = excluded.vehicle, request_item_id = " +
        "excluded.request_item_id, parts_request_line_id = excluded.parts_request_line_id, updated_at = now() returning id::text",
        params)[0].getOrThrow()
    jsonOf([("itemId", JsonInt(Int64.parse(id))), ("merged", JsonBool(integer(existing, "id").isSome())),
        ("removed", JsonBool(false))])
}

public func addCatalogSelection(db: Db, admin: String, context: JsonObject, vehicle: JsonObject, offer: JsonObject,
    quantity: ?Int64, requestItemId: ?Int64): JsonObject {
    let brand = selectionText(jsonText(offer, "brand"), 128) ?? throw selectionError(400, "invalid_offer",
        "Не хватает данных предложения: бренд")
    let article = selectionText(jsonText(offer, "article"), 128) ?? throw selectionError(400, "invalid_offer",
        "Не хватает данных предложения: артикул")
    let inventory = integer(offer, "inventory").flatMap { v: Int64 => if (v >= 0) { v } else { None } }
    let supplier = jsonText(offer, "supplier").trimAscii().toAsciiLower().emptyToNone()
    let entry = SelectionEntry("catalog", selectionText(jsonText(offer, "productGuid"), 128),
        selectionText(jsonText(offer, "offerRef"), 200), None, None, brand, article,
        selectionText(jsonText(offer, "name"), 256) ?? "Деталь без описания", supplier,
        selectionText(jsonText(offer, "warehouse"), 200), selectionDelivery(jsonText(offer, "deliveryStart")),
        selectionDelivery(jsonText(offer, "deliveryEnd")), inventory, selectionMoney(offer.get("unitCost")),
        selectionImage(jsonText(offer, "imageUrl")), vehicle, requestItemFor(context, requestItemId))
    upsertSelection(db, admin, context, entry, selectionQuantity(quantity))
}

public func addCandidateSelection(db: Db, admin: String, context: JsonObject, candidateId: Int64, quantity: ?Int64): JsonObject {
    let found = objectAt(db.json("select jsonb_build_object('brand', c.brand, 'article', c.article, 'name', c.name, 'source', " +
        "c.source, 'deliveryStart', c.delivery_start, 'availability', c.availability, 'vendorPrice', c.vendor_price, 'picture', " +
        "c.pictures->>0, 'lineId', l.id, 'lineName', l.name, 'orderItemId', l.order_item_id, 'orderId', q.part_order_id, " +
        "'vinKind', q.vin_kind, 'referenceId', q.reference_vehicle_id, 'vin', q.vin, 'label', q.vehicle_label, 'carId', q.car_id)" +
        "::text from parts_search_candidates c join parts_request_lines l on l.id = c.line_id join parts_requests q on q.id = " +
        "l.request_id where c.id = $1::int", [candidateId.toString()]))
    if (integer(found, "orderId") != integer(context, "orderId")) {
        throw selectionError(404, "candidate_not_found", "Результат поиска не найден для этого заказа")
    }
    let kind = jsonText(found, "vinKind").emptyToNone() ?? "order"
    let referenceId = integer(found, "referenceId")
    let key = if (kind == "reference" && referenceId.isSome()) { "reference:${referenceId.getOrThrow()}" } else {
        "${if (kind == "entered") { "entered" } else { "order" }}:${jsonText(found, "vin")}" }
    let vehicle = jsonOf([("key", JsonString(key)), ("kind", JsonString(kind)), ("vin", found.get("vin") ?? JsonNull()),
        ("label", found.get("label") ?? JsonNull()), ("carId", found.get("carId") ?? JsonNull()),
        ("referenceId", jsonIdOrNull(referenceId))])
    let orderItem = integer(found, "orderItemId")
    let ownLine = orderItem.flatMap { id: Int64 => if (contextLines(context) |> any { l: JsonObject => integer(l, "id") == Some(id) }) {
        id } else { None } }
    let availability = integer(found, "availability").flatMap { v: Int64 => if (v > 0) { v } else { None } }
    let supplier = jsonText(found, "source").trimAscii().toAsciiLower().emptyToNone()
    let entry = SelectionEntry("maxibot", None, "candidate:${candidateId}", candidateId, integer(found, "lineId"),
        selectionText(jsonText(found, "brand"), 128) ?? throw selectionError(400, "invalid_offer", "Не хватает данных предложения: бренд"),
        selectionText(jsonText(found, "article"), 128) ?? throw selectionError(400, "invalid_offer",
            "Не хватает данных предложения: артикул"),
        selectionText(jsonText(found, "name"), 256) ?? jsonText(found, "lineName"), supplier, None,
        selectionDelivery(jsonText(found, "deliveryStart")), None, availability, selectionMoney(found.get("vendorPrice")),
        selectionImage(jsonText(found, "picture")), vehicle, if (ownLine.isSome()) { ownLine } else { requestItemFor(context, None) })
    upsertSelection(db, admin, context, entry, selectionQuantity(quantity))
}

func ownedSelection(db: Db, admin: String, orderId: Int64, itemId: Int64): JsonObject {
    let row = objectAt(db.json("select to_jsonb(s)::text from admin_selection_items s where id = $1::int and admin_phone = $2 " +
        "and part_order_id = $3::int for update", [itemId.toString(), admin, orderId.toString()]))
    if (integer(row, "id").isNone()) {
        throw selectionError(404, "item_not_found", "Позиции нет в этой корзине")
    }
    row
}

public func setSelectionQuantity(db: Db, admin: String, orderId: Int64, itemId: Int64, quantity: ?Int64): JsonObject {
    let row = ownedSelection(db, admin, orderId, itemId)
    let next = selectionQuantity(quantity)
    if (let Some(stock) <- integer(row, "inventory")) {
        if (stock > 0 && next > stock) {
            throw selectionError(409, "not_enough_stock", "На складе ${stock} шт", details: jsonOf([("inventory", JsonInt(stock))]))
        }
    }
    db.query("update admin_selection_items set quantity = $2::int, updated_at = now() where id = $1::int",
        [itemId.toString(), next.toString()])
    jsonOf([("itemId", JsonInt(itemId)), ("merged", JsonBool(false)), ("removed", JsonBool(false))])
}

public func removeSelection(db: Db, admin: String, orderId: Int64, itemId: Int64): JsonObject {
    ownedSelection(db, admin, orderId, itemId)
    db.query("delete from admin_selection_items where id = $1::int", [itemId.toString()])
    jsonOf([("itemId", JsonInt(itemId)), ("merged", JsonBool(false)), ("removed", JsonBool(true))])
}

public func setSelectionRequestLine(db: Db, admin: String, context: JsonObject, itemId: Int64, requestItemId: ?Int64): JsonObject {
    let orderId = integer(context, "orderId").getOrThrow()
    let row = ownedSelection(db, admin, orderId, itemId)
    let target = match (requestItemId) {
        case None => None<Int64>
        case Some(_) => requestItemFor(context, requestItemId)
    }
    let lineKey = selectionLineKey(jsonText(row, "product_guid"), jsonText(row, "brand"), jsonText(row, "article"),
        jsonText(row, "supplier"), jsonText(row, "warehouse"), jsonText(objectAt(row.get("vehicle")), "key"), target)
    if (lineKey == jsonText(row, "line_key")) {
        return jsonOf([("itemId", JsonInt(itemId)), ("merged", JsonBool(false)), ("removed", JsonBool(false))])
    }
    let twin = objectAt(db.json("select jsonb_build_object('id', id, 'quantity', quantity)::text from admin_selection_items " +
        "where admin_phone = $1 and part_order_id = $2::int and line_key = $3 for update", [admin, orderId.toString(), lineKey]))
    if (let Some(twinId) <- integer(twin, "id")) {
        db.query("update admin_selection_items set quantity = least($2::int, quantity + $3::int), updated_at = now() where " +
            "id = $1::int", [twinId.toString(), MAX_SELECTION_QUANTITY.toString(), jsonScalar(row.get("quantity"))])
        db.query("delete from admin_selection_items where id = $1::int", [itemId.toString()])
        return jsonOf([("itemId", JsonInt(twinId)), ("merged", JsonBool(true)), ("removed", JsonBool(false))])
    }
    db.query("update admin_selection_items set request_item_id = $2::int, line_key = $3, updated_at = now() where id = $1::int",
        [itemId.toString(), target.map { v: Int64 => v.toString() }, lineKey])
    jsonOf([("itemId", JsonInt(itemId)), ("merged", JsonBool(false)), ("removed", JsonBool(false))])
}

public func readSelection(db: Db, admin: String, context: JsonObject): JsonObject {
    let items = db.json("select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'source', s.source, 'productGuid', " +
        "s.product_guid, 'candidateId', s.candidate_id, 'brand', s.brand, 'article', s.article, 'name', s.name, 'supplier', " +
        "jsonb_build_object('code', s.supplier, 'label', s.supplier_label), 'warehouse', s.warehouse, 'delivery', " +
        "jsonb_build_object('start', s.delivery_start, 'end', s.delivery_end), 'inventory', s.inventory, 'quantity', s.quantity, " +
        "'unitCost', s.unit_cost, 'unitPrice', s.unit_price, 'lineCost', round(s.unit_cost * s.quantity, 2), 'linePrice', " +
        "round(s.unit_price * s.quantity, 2), 'imageUrl', s.image_url, 'vehicle', s.vehicle, 'requestItem', (select " +
        "jsonb_build_object('id', i.id, 'name', i.name, 'quantity', i.quantity) from part_order_items i where i.id = " +
        "s.request_item_id and i.part_order_id = s.part_order_id), 'updatedAt', s.updated_at) order by s.id), '[]')::text from " +
        "admin_selection_items s where s.admin_phone = $1 and s.part_order_id = $2::int",
        [admin, jsonScalar(context.get("orderId"))])
    let summary = objectAt(db.json("select jsonb_build_object('lineCount', count(*), 'itemCount', coalesce(sum(quantity), 0), " +
        "'costTotal', coalesce(round(sum(unit_cost * quantity), 2), 0), 'costUnknownLines', count(*) filter (where unit_cost is " +
        "null), 'customerTotal', coalesce(round(sum(unit_price * quantity), 2), 0), 'customerTotalComplete', count(*) filter " +
        "(where unit_price is null) = 0)::text from admin_selection_items where admin_phone = $1 and part_order_id = $2::int",
        [admin, jsonScalar(context.get("orderId"))]))
    summary.put("orderId", context.get("orderId").getOrThrow())
    summary.put("orderRef", context.get("ref").getOrThrow())
    summary.put("currency", JsonString(SELECTION_CURRENCY))
    summary.put("items", items)
    summary.put("clientDiscountPercent", context.get("clientDiscountPercent") ?? JsonInt(0))
    summary
}

func vehicleCaption(vehicle: JsonObject): String {
    let name = jsonText(vehicle, "label").emptyToNone() ?? "Автомобиль"
    let vin = jsonText(vehicle, "vin")
    match (jsonText(vehicle, "kind")) {
        case "reference" => "${name} · справочный VIN ${vin}"
        case "entered" => "${if (name == "Автомобиль") { "VIN введён вручную" } else { name }} · ${vin}"
        case _ => "${name} · ${vin}"
    }
}

public func demoOrderReview(db: Db, admin: String, context: JsonObject): JsonObject {
    let selection = readSelection(db, admin, context)
    let groups = ArrayList<(String, JsonObject)>()
    let vehicles = ArrayList<(String, JsonObject)>()
    for (item in jsonObjects(selection.get("items"))) {
        let supplier = jsonText(objectAt(item.get("supplier")), "label").emptyToNone() ?? "Поставщик не указан"
        let warehouse = jsonText(item, "warehouse").emptyToNone() ?? "Склад уточняется"
        let key = "${supplier}\u{0}${warehouse}"
        let group = match (groups |> filter { g: (String, JsonObject) => g[0] == key } |> first<(String, JsonObject)>) {
            case Some((_, found)) => found
            case None =>
                let created = jsonOf([("key", JsonString(key)), ("supplier", JsonString(supplier)), ("warehouse",
                    JsonString(warehouse)), ("items", JsonArray()), ("costTotal", JsonFloat(0.0)), ("costUnknownLines", JsonInt(0))])
                groups.add((key, created))
                created
        }
        group.get("items").getOrThrow().asArray().add(item)
        match (item.get("lineCost")) {
            case Some(cost: JsonFloat) => group.put("costTotal", JsonFloat(round((group.get("costTotal").getOrThrow().asFloat()
                .getValue() + cost.getValue()) * 100.0) / 100.0))
            case Some(cost: JsonInt) => group.put("costTotal", JsonFloat(group.get("costTotal").getOrThrow().asFloat().getValue() +
                Float64(cost.getValue())))
            case _ => group.put("costUnknownLines", JsonInt((integer(group, "costUnknownLines") ?? 0) + 1))
        }
        let vehicle = objectAt(item.get("vehicle"))
        let vehicleKey = jsonText(vehicle, "key")
        if (vehicleKey != "" && !(vehicles |> any { v: (String, JsonObject) => v[0] == vehicleKey })) {
            vehicles.add((vehicleKey, jsonOf([("key", JsonString(vehicleKey)), ("kind", vehicle.get("kind") ?? JsonNull()),
                ("caption", JsonString(vehicleCaption(vehicle)))])))
        }
    }
    let groupList = JsonArray()
    for ((_, group) in groups) {
        groupList.add(group)
    }
    let vehicleList = JsonArray()
    for ((_, vehicle) in vehicles) {
        vehicleList.add(vehicle)
    }
    let customer = objectAt(context.get("customer"))
    jsonOf([("demo", JsonBool(true)), ("notice", JsonString(DEMO_NOTICE)), ("order", jsonOf([("id", context.get("orderId")
        .getOrThrow()), ("ref", context.get("ref").getOrThrow()), ("customer", customer)])), ("vehicles", vehicleList),
        ("groups", groupList), ("lineCount", selection.get("lineCount").getOrThrow()), ("itemCount",
        selection.get("itemCount").getOrThrow()), ("costTotal", selection.get("costTotal").getOrThrow()), ("costUnknownLines",
        selection.get("costUnknownLines").getOrThrow()), ("customerTotal", selection.get("customerTotal").getOrThrow()),
        ("customerTotalComplete", selection.get("customerTotalComplete").getOrThrow())])
}

public func confirmDemoOrder(db: Db, admin: String, context: JsonObject): JsonObject {
    let review = demoOrderReview(db, admin, context)
    if ((integer(review, "lineCount") ?? 0) == 0) {
        return jsonOf([("status", JsonString("empty")), ("demo", JsonBool(true)),
            ("message", JsonString("Корзина подбора пуста — нечего показывать."))])
    }
    jsonOf([("status", JsonString("demo_complete")), ("demo", JsonBool(true)), ("message", JsonString(DEMO_DONE_MESSAGE)),
        ("notice", JsonString(DEMO_NOTICE)), ("lineCount", review.get("lineCount").getOrThrow()), ("itemCount",
        review.get("itemCount").getOrThrow()), ("costTotal", review.get("costTotal").getOrThrow())])
}

public class OrderSelectionRoutes {
    public OrderSelectionRoutes(let db: Db, let auth: Auth, let events: Events) {}

    public func register(router: Router): Unit {
        router.get("/api/admin/workspace/orders/:id/selection", selection)
        router.post("/api/admin/workspace/orders/:id/selection", change)
        router.post("/api/admin/workspace/orders/:id/parts-search", partsSearch)
        router.get("/api/admin/workspace/orders/:id/demo-order", demoPreview)
        router.post("/api/admin/workspace/orders/:id/demo-order", demoConfirm)
    }

    func context(request: Request): JsonObject {
        let orderId = positiveId(request.param("id")) ?? throw workspaceError(400, "invalid_id", "Некорректный номер заказа")
        orderSelectionContext(db, orderId) ?? throw workspaceError(404, "not_found", "Заказ не найден")
    }

    func selection(request: Request): Response {
        let admin = adminActor(auth.requireAdmin(request))
        let found = context(request)
        ok(jsonOf([("context", found), ("cart", readSelection(db, admin, found))]))
    }

    func change(request: Request): Response {
        let admin = adminActor(auth.requireAdmin(request))
        let found = context(request)
        let body = request.json()
        let kind = jsonText(body, "action")
        let vehicle = if (kind == "add_catalog") { Some(resolveSelectionVehicle(db, found, objectAt(body.get("vehicle")))) } else {
            None<JsonObject> }
        let orderId = integer(found, "orderId").getOrThrow()
        let record = jsonCopy(body)
        record.put("orderId", JsonInt(orderId))
        let (duplicate, result) = runAudited(db, AuditedMutation(admin, "order_selection.${kind}", "part_order",
            jsonText(body, "submissionKey"), record)) {
            let itemId = integer(body, "itemId") ?? 0
            let outcome = match (kind) {
                case "add_catalog" => addCatalogSelection(db, admin, found, vehicle.getOrThrow(), objectAt(body.get("offer")),
                    integer(body, "quantity"), integer(body, "requestItemId"))
                case "add_candidate" => addCandidateSelection(db, admin, found, integer(body, "candidateId") ?? 0,
                    integer(body, "quantity"))
                case "set_quantity" => setSelectionQuantity(db, admin, orderId, itemId, integer(body, "quantity"))
                case "remove" => removeSelection(db, admin, orderId, itemId)
                case "set_request_line" => setSelectionRequestLine(db, admin, found, itemId, integer(body, "requestItemId"))
                case _ => throw workspaceError(400, "invalid_request", "Некорректный запрос")
            }
            (orderId.toString(), outcome)
        }
        ok(jsonOf([("result", result), ("duplicate", JsonBool(duplicate)), ("cart", readSelection(db, admin, found))]))
    }

    func partsSearch(request: Request): Response {
        let admin = adminActor(auth.requireAdmin(request))
        let found = context(request)
        let body = request.json()
        let vehicle = resolveSelectionVehicle(db, found, objectAt(body.get("vehicle")))
        let orderId = integer(found, "orderId").getOrThrow()
        let (duplicate, result) = runAudited(db, AuditedMutation(admin, "order_selection.open_parts_search", "part_order",
            jsonText(body, "submissionKey"), jsonOf([("orderId", JsonInt(orderId)), ("vehicle", body.get("vehicle") ??
            JsonNull())]))) {
            (orderId.toString(), openOrderPartsRequest(db, found, vehicle, admin))
        }
        let fields = objectAt(result)
        if (!duplicate && jsonTruthy(fields.get("created"))) {
            events.publish("parts_request.updated", integer(fields, "requestId") ?? 0)
        }
        ok(jsonOf([("requestId", fields.get("requestId") ?? JsonNull()), ("created", JsonBool(jsonTruthy(fields.get("created"))))]))
    }

    func demoPreview(request: Request): Response {
        let admin = adminActor(auth.requireAdmin(request))
        ok(jsonOf([("review", demoOrderReview(db, admin, context(request)))]))
    }

    func demoConfirm(request: Request): Response {
        let admin = adminActor(auth.requireAdmin(request))
        if (jsonText(request.json(), "action") != "confirm_demo") {
            throw workspaceError(400, "invalid_request", "Некорректный запрос")
        }
        ok(confirmDemoOrder(db, admin, context(request)))
    }
}
