package carmax_server.services

import std.collection.*
import std.convert.*
import std.time.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

const MAX_NAME = 120
const MIN_NAME = 2
const MAX_MAKE = 60
const MAX_MODEL = 80
const MIN_PLATE = 2
const MAX_PLATE_LENGTH = 16
const MAX_COMMENT = 500
const MAX_AMOUNT_TEXT = 24

let CONFLICTS = "select coalesce(jsonb_agg(x.conflict order by x.rank, x.id), '[]')::text from (" +
    "select 0 as rank, u.id, jsonb_build_object('kind', 'phone', 'blocking', true, 'customer', " +
    "jsonb_build_object('id', u.id, 'name', u.name, 'phone', u.phone)) as conflict from users u " +
    "where $1::text is not null and u.phone = $1 and u.id <> $4::int " +
    "union all select 1, u.id, jsonb_build_object('kind', 'email', 'blocking', u.email = $2, 'customer', " +
    "jsonb_build_object('id', u.id, 'name', u.name, 'phone', u.phone)) from users u " +
    "where $2::text is not null and u.id <> $4::int and u.phone is distinct from $1 and (lower(u.email) = $2 " +
    "or u.id in (select r.client_id from reservations r where lower(r.client_email) = $2)) " +
    "union all select distinct on (upper(c.vin), u.id) 2, u.id, jsonb_build_object('kind', 'vin', 'blocking', false, " +
    "'vin', upper(c.vin), 'customer', jsonb_build_object('id', u.id, 'name', u.name, 'phone', u.phone)) " +
    "from cars c join users u on u.id = c.user_id where c.unbound_at is null and upper(c.vin) = any($3::text[]) " +
    "and u.id <> $4::int) x"

public struct VehicleInput {
    public VehicleInput(public let vin: String, public let make: ?String, public let model: ?String,
        public let year: ?Int64, public let plate: ?String, public let notes: ?String) {}
}

public struct CustomerInput {
    public CustomerInput(public let name: String, public let phone: String, public let email: ?String,
        public let notes: ?String, public let vehicles: Array<VehicleInput>, public let acknowledged: Bool) {}
}

func inputError(message: String, field!: String = "", code!: String = "invalid_input", status!: UInt16 = 400): ApiError {
    workspaceError(status, code, message,
        details: if (field == "") { None } else { jsonOf([("field", JsonString(field))]) })
}

func cleanText(value: ?JsonValue, maxLength: Int64, field: String, required!: Bool = false, minLength!: Int64 = 0): ?String {
    let text = normalizeName(jsonScalar(value))
    if (text == "") {
        if (required) {
            throw inputError("Заполните поле «${field}»", field: field)
        }
        return None
    }
    let length = text.toRuneArray().size
    if (length < minLength || length > maxLength) {
        throw inputError("Поле «${field}»: от ${max(minLength, 1)} до ${maxLength} символов", field: field)
    }
    text
}

func cleanNote(value: ?JsonValue, maxLength!: Int64 = MAX_NOTE): ?String {
    let text = jsonScalar(value).trimAscii()
    if (text == "") {
        return None
    }
    if (text.toRuneArray().size > maxLength) {
        throw inputError("Комментарий длиннее ${maxLength} символов", field: "notes")
    }
    text
}

func cleanEmail(value: ?JsonValue): ?String {
    let raw = jsonScalar(value).trimAscii().toAsciiLower()
    if (raw == "") {
        return None
    }
    match (normalizeEmail(raw)) {
        case Some(email) where email.size <= MAX_EMAIL => email
        case _ => throw inputError("Некорректный email", field: "email")
    }
}

func isPlateRune(c: Rune): Bool {
    c.isAsciiNumber() || (c >= r'A' && c <= r'Z') || (c >= r'А' && c <= r'Я') || c == r'Ё' || c == r'-' || c == r' '
}

public func parseVehicleInput(input: JsonObject, index!: Int64 = 0): VehicleInput {
    let prefix = "vehicles.${index}"
    let vin = normalizeVin(jsonScalar(input.get("vin"))) ??
        throw inputError("VIN: 17 символов, латиница и цифры (без I, O, Q)", field: "${prefix}.vin", code: "invalid_vin")
    let yearText = jsonScalar(input.get("year"))
    let latest = DateTime.now().year + 1
    let year = if (yearText == "") {
        None<Int64>
    } else {
        match (Int64.tryParse(yearText)) {
            case Some(value) where value >= MIN_MODEL_YEAR && value <= latest => Some(value)
            case _ => throw inputError("Год выпуска: от ${MIN_MODEL_YEAR} до ${latest}", field: "${prefix}.year")
        }
    }
    let plateRaw = jsonScalar(input.get("plate")).toUpper()
    let plateLength = plateRaw.toRuneArray().size
    if (plateRaw != "" && (plateLength < MIN_PLATE || plateLength > MAX_PLATE_LENGTH ||
        !(plateRaw.toRuneArray() |> all(isPlateRune)))) {
        throw inputError("Госномер: буквы и цифры, до 16 символов", field: "${prefix}.plate")
    }
    VehicleInput(vin, cleanText(input.get("make"), MAX_MAKE, "Марка"), cleanText(input.get("model"), MAX_MODEL, "Модель"),
        year, if (plateRaw == "") { None } else { plateRaw.replace(" ", "") },
        cleanNote(input.get("notes"), maxLength: MAX_VEHICLE_NOTE))
}

public func parseCustomerInput(input: JsonObject): CustomerInput {
    let name = cleanText(input.get("name"), MAX_NAME, "Имя / ФИО", required: true, minLength: MIN_NAME).getOrThrow()
    let phone = normalizePhone(jsonScalar(input.get("phone"))) ??
        throw inputError("Укажите корректный номер телефона", field: "phone", code: "invalid_phone")
    let list = jsonObjects(input.get("vehicles"))
    if (list.size > MAX_VEHICLES_AT_ONCE) {
        throw inputError("Не больше ${MAX_VEHICLES_AT_ONCE} автомобилей за раз")
    }
    let vehicles = ArrayList<VehicleInput>()
    for (i in 0..list.size) {
        let vehicle = parseVehicleInput(list[i], index: i)
        if (vehicles |> any { v: VehicleInput => v.vin == vehicle.vin }) {
            throw inputError("VIN ${vehicle.vin} указан дважды")
        }
        vehicles.add(vehicle)
    }
    CustomerInput(name, phone, cleanEmail(input.get("email")), cleanNote(input.get("notes")), vehicles.toArray(),
        jsonTruthy(input.get("acknowledgeConflicts")))
}

func textArray(values: Array<String>): String {
    "{${String.join(values, delimiter: ",")}}"
}

public func findCustomerConflicts(db: Db, phone: ?String, email: ?String, vins: Array<String>, excludeId!: Int64 = 0): JsonArray {
    db.json(CONFLICTS, [phone, email, textArray(vins), excludeId.toString()]).asArray()
}

func insertVehicles(db: Db, userId: Int64, vehicles: Array<VehicleInput>): JsonArray {
    let created = JsonArray()
    for (vehicle in vehicles) {
        let found = db.query("insert into cars (user_id, vin, make, model, year, license_plate, notes) " +
            "values ($1::int, $2, $3, $4, $5::int, $6, $7) on conflict (user_id, vin) do nothing returning id::text",
            [userId.toString(), vehicle.vin, vehicle.make, vehicle.model, vehicle.year.map { y: Int64 => y.toString() },
                vehicle.plate, vehicle.notes])
        let carId = (if (found.isEmpty()) { None<String> } else { found[0] }) ?? throw workspaceError(409, "duplicate_vehicle", "Автомобиль ${vehicle.vin} уже есть у этого клиента")
        created.add(jsonOf([("id", JsonInt(Int64.parse(carId))), ("vin", JsonString(vehicle.vin))]))
    }
    created
}

public func createManualCustomer(db: Db, input: CustomerInput): JsonObject {
    db.query("select pg_advisory_xact_lock(hashtext($1))::text", ["crm-customer:${input.phone}"])
    let conflicts = findCustomerConflicts(db, input.phone, input.email, input.vehicles |> map { v: VehicleInput => v.vin } |>
        collectArray)
    let blocking = conflicts.getItems() |> any { c: JsonValue => jsonTruthy(c.asObject().get("blocking")) }
    if (blocking || (conflicts.size() > 0 && !input.acknowledged)) {
        throw workspaceError(409, if (blocking) { "duplicate_customer" } else { "possible_duplicate" },
            if (blocking) { "Клиент с этим телефоном или email уже есть" } else { "Найдены совпадения — проверьте перед созданием" },
            details: jsonOf([("conflicts", conflicts)]))
    }
    let userId = Int64.parse(db.query("insert into users (phone, name, email, is_verified, chat_source, chat_external_id, " +
        "notes) values ($1, $2, $3, false, 'manual', 'manual-' || gen_random_uuid(), $4) returning id::text",
        [input.phone, input.name, input.email, input.notes])[0].getOrThrow())
    jsonOf([("id", JsonInt(userId)), ("vehicles", insertVehicles(db, userId, input.vehicles)),
        ("conflictsAcknowledged", JsonInt(conflicts.size()))])
}

func customerRow(db: Db, userId: Int64): JsonObject {
    match (db.json("select to_jsonb(u)::text from (select id, chat_source, name, phone, email, notes from users " +
        "where id = $1::int) u", [userId.toString()])) {
        case found: JsonObject => found
        case _ => throw workspaceError(404, "not_found", "Клиент не найден")
    }
}

public func updateCustomerContact(db: Db, userId: Int64, patch: JsonObject): JsonObject {
    let row = customerRow(db, userId)
    let manual = jsonText(row, "chat_source") == MANUAL_SOURCE
    let after = JsonObject()
    let before = JsonObject()
    if (patch.get("notes").isSome()) {
        after.put("notes", jsonOrNull(cleanNote(patch.get("notes"))))
    }
    if (patch.get("name").isSome() || patch.get("email").isSome()) {
        if (!manual) {
            throw workspaceError(409, "not_editable", "Имя и email меняет сам клиент (аккаунт или чат)")
        }
        if (patch.get("name").isSome()) {
            after.put("name", JsonString(cleanText(patch.get("name"), MAX_NAME, "Имя / ФИО", required: true,
                minLength: MIN_NAME).getOrThrow()))
        }
        if (patch.get("email").isSome()) {
            let email = cleanEmail(patch.get("email"))
            if (let Some(taken) <- email) {
                if (!db.query("select 1::text from users where lower(email) = $1 and id <> $2::int",
                    [taken, userId.toString()]).isEmpty()) {
                    throw workspaceError(409, "email_taken", "Этот email уже указан у другого клиента")
                }
            }
            after.put("email", jsonOrNull(email))
        }
    }
    if (after.size() == 0) {
        throw inputError("Нечего сохранять")
    }
    for ((field, _) in after.getFields()) {
        before.put(field, row.get(field) ?? JsonNull())
    }
    let value = { field: String =>
        match (after.get(field)) {
            case Some(v: JsonString) => Some(v.getValue())
            case _ => None<String>
        }
    }
    db.query("update users set notes = case when $2 then $3 else notes end, name = case when $4 then $5 else name end, " +
        "email = case when $6 then $7 else email end, updated_at = now() where id = $1::int",
        [userId.toString(), after.get("notes").isSome().toString(), value("notes"), after.get("name").isSome().toString(),
            value("name"), after.get("email").isSome().toString(), value("email")])
    jsonOf([("userId", JsonInt(userId)), ("before", before), ("after", after)])
}

public func addCustomerVehicle(db: Db, userId: Int64, input: JsonObject): JsonObject {
    let vehicle = parseVehicleInput(input)
    customerRow(db, userId)
    let conflicts = findCustomerConflicts(db, None, None, [vehicle.vin], excludeId: userId)
    if (conflicts.size() > 0 && !jsonTruthy(input.get("acknowledgeConflicts"))) {
        throw workspaceError(409, "possible_duplicate", "Этот VIN уже привязан к другому клиенту",
            details: jsonOf([("conflicts", conflicts)]))
    }
    let created = insertVehicles(db, userId, [vehicle])
    jsonOf([("carId", created[0].asObject().get("id").getOrThrow()), ("userId", JsonInt(userId)),
        ("vin", JsonString(vehicle.vin))])
}

let VEHICLE_FIELDS = [("make", "make"), ("model", "model"), ("year", "year"), ("plate", "license_plate"), ("notes", "notes")]

public func updateCustomerVehicle(db: Db, userId: Int64, carId: Int64, patch: JsonObject): JsonObject {
    let car = match (db.json("select to_jsonb(c)::text from cars c where c.id = $1::int and c.user_id = $2::int",
        [carId.toString(), userId.toString()])) {
        case found: JsonObject => found
        case _ => throw workspaceError(404, "not_found", "Автомобиль не найден")
    }
    let merged = jsonOf([("vin", car.get("vin").getOrThrow())])
    let before = JsonObject()
    for ((field, column) in VEHICLE_FIELDS) {
        before.put(field, car.get(column) ?? JsonNull())
        merged.put(field, if (patch.get(field).isSome()) { patch.get(field).getOrThrow() } else { car.get(column) ?? JsonNull() })
    }
    let next = parseVehicleInput(merged)
    db.query("update cars set make = $2, model = $3, year = $4::int, license_plate = $5, notes = $6 where id = $1::int",
        [carId.toString(), next.make, next.model, next.year.map { y: Int64 => y.toString() }, next.plate, next.notes])
    let after = jsonOf([("make", jsonOrNull(next.make)), ("model", jsonOrNull(next.model)),
        ("plate", jsonOrNull(next.plate)), ("notes", jsonOrNull(next.notes))])
    after.put("year", match (next.year) {
        case Some(year) => JsonInt(year)
        case None => JsonNull()
    })
    jsonOf([("carId", JsonInt(carId)), ("before", before), ("after", after)])
}

public func parseAmountMinor(raw: String): ?Int64 {
    let text = raw.replace(" ", "").replace("\u{a0}", "").replace("₸", "").replace(",", ".")
    let parts = text.split(".")
    if (text == "" || text.size > MAX_AMOUNT_TEXT || parts.size > 2 || parts[0] == "" ||
        !(parts[0].toRuneArray() |> all { c: Rune => c.isAsciiNumber() })) {
        return None
    }
    let fraction = if (parts.size == 2) { parts[1] } else { "" }
    if (parts.size == 2 && (fraction.size == 0 || fraction.size > 2 ||
        !(fraction.toRuneArray() |> all { c: Rune => c.isAsciiNumber() }))) {
        return None
    }
    let whole = Int64.tryParse(parts[0]) ?? return None
    let minor = whole * 100 + Int64.parse(fraction.padEnd(2, padding: "0"))
    if (minor > 0) { minor } else { None }
}

public func amountText(minor: Int64): String {
    "${minor / 100}.${pad2(minor % 100)}"
}

public struct LedgerPayment {
    public LedgerPayment(public let userId: Int64, public let amountMinor: Int64, public let method: String,
        public let paidAt: ?String, public let comment: ?String, public let document: ?String, public let actor: String,
        public let submissionKey: String) {}
}

struct PayableDocument {
    PayableDocument(let kind: String, let id: Int64, let ref: String, let owedMinor: Int64) {}

    prop key: String {
        get() { "${kind}:${id}" }
    }
}

func payableDocuments(db: Db, userId: Int64): Array<PayableDocument> {
    let rows = db.json("select coalesce(jsonb_agg(jsonb_build_object('kind', d.kind, 'id', d.id, 'ref', ${DOCUMENT_REF}, " +
        "'owed', (d.outstanding * 100)::bigint) order by d.at asc nulls last, d.kind, d.id), '[]')::text " +
        "from document_balances d where d.user_id = $1::int and d.outstanding > 0", [userId.toString()])
    jsonObjects(rows) |> map { row: JsonObject => PayableDocument(jsonText(row, "kind"), integer(row, "id") ?? 0,
        jsonText(row, "ref"), integer(row, "owed") ?? 0) } |> collectArray
}

public func parseDocumentKey(key: String): ?(String, Int64) {
    let parts = key.split(":")
    if (parts.size != 2 || (parts[0] != "order" && parts[0] != "visit")) {
        return None
    }
    positiveId(parts[1]).map { id: Int64 => (parts[0], id) }
}

func maxMinorDetails(minor: Int64): JsonObject {
    jsonOf([("maxMinor", JsonInt(minor))])
}

func documentAllocation(db: Db, input: LedgerPayment, document: String, payable: Array<PayableDocument>): Array<(PayableDocument, Int64)> {
    let (kind, id) = parseDocumentKey(document) ?? throw workspaceError(400, "invalid_document", "Документ не указан")
    let owner = if (kind == "order") {
        db.json("select jsonb_build_object('reservationId', reservation_id)::text from part_orders where id = $1::int " +
            "and user_id = $2::int", [id.toString(), input.userId.toString()])
    } else {
        db.json("select jsonb_build_object('reservationId', null)::text from reservations where id = $1::int " +
            "and client_id = $2::int", [id.toString(), input.userId.toString()])
    }
    let owned = match (owner) {
        case found: JsonObject => found
        case _ => throw workspaceError(403, "document_not_owned", "Документ не принадлежит этому клиенту")
    }
    if (let Some(reservation) <- integer(owned, "reservationId")) {
        throw workspaceError(409, "counted_in_visit",
            "Заказ входит в счёт ремонта #${reservation} — примите оплату по этому ремонту",
            details: jsonOf([("visit", JsonString("visit:${reservation}"))]))
    }
    let doc = (payable |> filter { d: PayableDocument => d.kind == kind && d.id == id } |> first) ??
        throw workspaceError(409, "nothing_owed", "По этому документу нет задолженности")
    if (input.amountMinor > doc.owedMinor) {
        throw workspaceError(409, "amount_too_large",
            "Сумма больше остатка по документу. Максимум: ${ruMoney(Float64(doc.owedMinor) / CENTS)}",
            details: maxMinorDetails(doc.owedMinor))
    }
    [(doc, input.amountMinor)]
}

func allocateOldestFirst(amountMinor: Int64, payable: Array<PayableDocument>): (Array<(PayableDocument, Int64)>, Int64) {
    var left = amountMinor
    let allocations = ArrayList<(PayableDocument, Int64)>()
    for (doc in payable) {
        if (left <= 0) {
            break
        }
        let take = min(left, doc.owedMinor)
        allocations.add((doc, take))
        left -= take
    }
    (allocations.toArray(), left)
}

public func refreshOrderCompletion(db: Db, orderIds: Array<Int64>): Unit {
    if (orderIds.isEmpty()) {
        return
    }
    db.query("with s as (select o.id, exists (select 1 from part_order_items i where i.part_order_id = o.id) " +
        "and not exists (select 1 from part_order_items i where i.part_order_id = o.id and i.handed_over_at is null) " +
        "and coalesce(case when o.reservation_id is null then (select b.outstanding from order_balances b where b.id = o.id) " +
        "else (select v.outstanding from visit_balances v where v.id = o.reservation_id) end, 0) <= 0 as complete " +
        "from part_orders o where o.id = any($1::int[])) update part_orders p set completed_at = case when s.complete " +
        "then coalesce(p.completed_at, now()) end from s where s.id = p.id and s.complete <> (p.completed_at is not null)",
        [textArray(orderIds |> map { id: Int64 => id.toString() } |> collectArray)])
}

public func recordCustomerPayment(db: Db, input: LedgerPayment): JsonObject {
    if (!LEDGER_METHODS.contains(input.method)) {
        throw workspaceError(400, "invalid_method", "Выберите способ оплаты")
    }
    db.query("select pg_advisory_xact_lock(hashtext($1))::text", ["ledger:${input.userId}"])
    let payable = payableDocuments(db, input.userId)
    let allocations = match (input.document) {
        case Some(document) => documentAllocation(db, input, document, payable)
        case None =>
            let total = payable |> fold(0) { sum: Int64, d: PayableDocument => sum + d.owedMinor }
            if (total <= 0) {
                throw workspaceError(409, "nothing_owed", "У клиента нет задолженности")
            }
            let (planned, leftover) = allocateOldestFirst(input.amountMinor, payable)
            if (leftover > 0) {
                throw workspaceError(409, "amount_too_large",
                    "Сумма больше задолженности клиента. Максимум: ${ruMoney(Float64(total) / CENTS)}",
                    details: maxMinorDetails(total))
            }
            planned
    }
    let payment = db.json("insert into customer_payments (user_id, amount, method, paid_at, comment, scope, scope_document, " +
        "recorded_by, submission_key) values ($1::int, $2::numeric, $3, coalesce($4::timestamptz, now()), $5, $6, $7, $8, $9) " +
        "returning jsonb_build_object('id', id, 'amount', amount, 'method', method, 'paidAt', paid_at, 'scope', scope)::text",
        [input.userId.toString(), amountText(input.amountMinor), input.method, input.paidAt, input.comment,
            if (input.document.isSome()) { "document" } else { "balance" }, input.document, input.actor,
            input.submissionKey]).asObject()
    let paymentId = (integer(payment, "id") ?? 0).toString()
    let orders = ArrayList<Int64>()
    let visits = ArrayList<Int64>()
    let summary = JsonArray()
    for ((doc, minor) in allocations) {
        let amount = amountText(minor)
        if (doc.kind == "order") {
            db.query("insert into customer_payment_allocations (payment_id, document_kind, part_order_id, amount) " +
                "values ($1::int, 'order', $2::int, $3::numeric)", [paymentId, doc.id.toString(), amount])
            db.query("update part_orders set amount_paid = amount_paid + $2::numeric where id = $1::int", [doc.id.toString(), amount])
            if (minor == doc.owedMinor) {
                db.query("update part_order_items set paid = true, payment_method = $2, settled_by_payment_id = $3::int " +
                    "where part_order_id = $1::int and not paid",
                    [doc.id.toString(), if (input.method == "cash") { "cash" } else { "kaspi" }, paymentId])
            }
            orders.add(doc.id)
        } else {
            db.query("insert into customer_payment_allocations (payment_id, document_kind, reservation_id, amount) " +
                "values ($1::int, 'visit', $2::int, $3::numeric)", [paymentId, doc.id.toString(), amount])
            db.query("update reservations set amount_paid = amount_paid + $2::numeric, updated_at = now() where id = $1::int",
                [doc.id.toString(), amount])
            visits.add(doc.id)
        }
        summary.add(jsonOf([("document", JsonString(doc.key)), ("ref", JsonString(doc.ref)),
            ("amount", JsonFloat(Float64(minor) / CENTS)), ("settles", JsonBool(minor == doc.owedMinor))]))
    }
    for (row in db.query("select id::text from part_orders where reservation_id = any($1::int[])",
        [textArray(visits |> map { id: Int64 => id.toString() } |> collectArray)])) {
        orders.add(Int64.parse(row.getOrThrow()))
    }
    refreshOrderCompletion(db, orders.toArray())
    let ids = { list: ArrayList<Int64> =>
        let out = JsonArray()
        for (id in list) {
            out.add(JsonInt(id))
        }
        out
    }
    jsonOf([("payment", payment), ("allocations", summary), ("orderIds", ids(orders)), ("reservationIds", ids(visits))])
}

public func validPaidAt(db: Db, raw: String): Bool {
    try {
        db.query("select ($1::timestamptz <= now() + interval '${FUTURE_PAYMENT_GRACE_MINUTES} minutes')::text", [raw])[0] ==
            Some("true")
    } catch (_: PgError) {
        false
    }
}

public func recordLinePayments(db: Db, userId: Int64, method: String, targets: ArrayList<JsonObject>): JsonObject {
    if (!LINE_PAYMENT_METHODS.contains(method)) {
        throw workspaceError(400, "invalid_payment", "Проверьте данные оплаты")
    }
    if (targets.isEmpty() || targets.size > MAX_TARGETS) {
        throw workspaceError(400, "invalid_payment", "Проверьте данные оплаты")
    }
    let seen = HashSet<String>()
    let labels = JsonArray()
    let orders = ArrayList<Int64>()
    let reservations = ArrayList<Int64>()
    var amountMinor = 0
    for (target in targets) {
        let kind = jsonText(target, "kind")
        if (kind == "part") {
            let itemId = integer(target, "itemId") ?? throw workspaceError(400, "invalid_payment", "Проверьте данные оплаты")
            let orderId = integer(target, "orderId") ?? throw workspaceError(400, "invalid_payment", "Проверьте данные оплаты")
            let line = match (db.json("select jsonb_build_object('name', i.name, 'paid', i.paid, " +
                "'amount', (i.price * i.quantity * 100)::bigint)::text from part_order_items i join part_orders o " +
                "on o.id = i.part_order_id where i.id = $1::int and o.id = $2::int and (o.user_id = $3::int or " +
                "o.reservation_id in (select r.id from reservations r where r.client_id = $3::int))",
                [itemId.toString(), orderId.toString(), userId.toString()])) {
                case found: JsonObject => found
                case _ => throw workspaceError(403, "target_not_owned", "Позиция не принадлежит этому клиенту")
            }
            if (jsonTruthy(line.get("paid"))) {
                throw workspaceError(409, "already_paid", "«${jsonText(line, "name")}» уже отмечена оплаченной")
            }
            if (!seen.add("p${itemId}")) {
                throw workspaceError(400, "duplicate_target", "Позиция указана дважды")
            }
            db.query("update part_order_items set paid = true, payment_method = $2 where id = $1::int",
                [itemId.toString(), method])
            amountMinor += integer(line, "amount") ?? 0
            labels.add(JsonString(jsonText(line, "name")))
            orders.add(orderId)
        } else if (kind == "work") {
            let workId = jsonText(target, "workId")
            let reservationId = integer(target, "reservationId") ??
                throw workspaceError(400, "invalid_payment", "Проверьте данные оплаты")
            let work = match (db.json("select jsonb_build_object('id', w.id, 'name', coalesce(nullif(w.service_type, ''), " +
                "w.description), 'status', r.status, 'method', w.payment_method, 'costStatus', w.cost_status, " +
                "'amount', (w.cost * 100)::bigint)::text from reservation_repair_works w join reservations r " +
                "on r.id = w.reservation_id where w.work_id = $1 and r.id = $2::int and r.client_id = $3::int",
                [workId, reservationId.toString(), userId.toString()])) {
                case found: JsonObject => found
                case _ => throw workspaceError(403, "target_not_owned", "Работа не принадлежит этому клиенту")
            }
            let name = jsonText(work, "name")
            if (jsonText(work, "status") == "cancelled") {
                throw workspaceError(409, "visit_cancelled", "Визит отменён")
            }
            if (jsonText(work, "method") != "") {
                throw workspaceError(409, "already_paid", "«${name}» уже отмечена оплаченной")
            }
            if (jsonText(work, "costStatus") == "pending") {
                throw workspaceError(409, "price_pending", "У работы «${name}» ещё нет цены")
            }
            if (!seen.add("w${reservationId}:${workId}")) {
                throw workspaceError(400, "duplicate_target", "Позиция указана дважды")
            }
            db.query("update reservation_repair_works set payment_method = $2 where id = $1::int",
                [jsonScalar(work.get("id")), method])
            amountMinor += integer(work, "amount") ?? 0
            labels.add(JsonString(name))
            reservations.add(reservationId)
        } else {
            throw workspaceError(400, "invalid_payment", "Проверьте данные оплаты")
        }
    }
    for (row in db.query("select id::text from part_orders where reservation_id = any($1::int[])",
        [textArray(reservations |> map { id: Int64 => id.toString() } |> collectArray)])) {
        orders.add(Int64.parse(row.getOrThrow()))
    }
    refreshOrderCompletion(db, orders.toArray())
    jsonOf([("recorded", JsonInt(targets.size)), ("amount", JsonFloat(Float64(amountMinor) / CENTS)),
        ("method", JsonString(method)), ("lines", labels)])
}

public class AdminCustomers {
    public AdminCustomers(let db: Db, let auth: Auth, let events: Events) {}

    public func register(router: Router): Unit {
        router.get("/api/admin/workspace/crm", crm)
        router.post("/api/admin/workspace/crm", createCustomer)
        router.post("/api/admin/workspace/crm/check", checkCustomer)
        router.patch("/api/admin/workspace/crm/:id", updateContact)
        router.post("/api/admin/workspace/crm/:id/vehicles", addVehicle)
        router.patch("/api/admin/workspace/crm/:id/vehicles", updateVehicle)
        router.get("/api/admin/workspace/customers", customers)
        router.get("/api/admin/workspace/customers/:id", customer)
        router.post("/api/admin/workspace/customers/:id/payments", ledgerPayment)
        router.post("/api/admin/workspace/payments", linePayments)
    }

    func customerId(request: Request): Int64 {
        positiveId(request.param("id")) ?? throw workspaceError(400, "invalid_customer", "Клиент не найден")
    }

    func audited(session: Session, action: String, entity: String, body: JsonObject,
        mutate: () -> (String, JsonValue)): (Bool, JsonValue) {
        runAudited(db, AuditedMutation(adminActor(session), action, "customer", jsonText(body, "submissionKey"),
            jsonOf([("customerId", JsonString(entity)), ("body", body)])), mutate)
    }

    func changed(duplicate: Bool): Unit {
        if (!duplicate) {
            events.publish("customer.updated", 0)
        }
    }

    func crm(request: Request): Response {
        auth.requireAdmin(request)
        let filter = choice(request.query("filter"), CRM_FILTERS)
        let q = searchText(request)
        let page = listCrmCustomers(db, filter, q, pageOffset(request), pageLimit(request, CRM_PAGE_SIZE))
        page.put("summary", crmSummary(db))
        page.put("filters", jsonOf([("q", JsonString(q)), ("filter", JsonString(filter))]))
        ok(page)
    }

    func createCustomer(request: Request): Response {
        let session = auth.requireAdmin(request)
        let body = request.json()
        let input = parseCustomerInput(body)
        let (duplicate, result) = audited(session, "customer.create", input.phone, body) {
            let created = createManualCustomer(db, input)
            (jsonScalar(created.get("id")), created)
        }
        changed(duplicate)
        ok(jsonOf([("duplicate", JsonBool(duplicate)), ("customer", result)]), status: if (duplicate) { 200 } else { 201 })
    }

    func checkCustomer(request: Request): Response {
        auth.requireAdmin(request)
        let body = request.json()
        let vins = jsonArrayOf(body.get("vins")) |> map { v: JsonValue => normalizeVin(jsonScalar(v)) } |>
            filter { v: ?String => v.isSome() } |> map { v: ?String => v.getOrThrow() } |> collectArray
        let email = normalizeEmail(jsonText(body, "email")).flatMap { e: String => if (e.size <= MAX_EMAIL) { Some(e) } else { None<String> } }
        ok(jsonOf([("conflicts", findCustomerConflicts(db, normalizePhone(jsonText(body, "phone")), email,
            vins[0..min(vins.size, MAX_VEHICLES_AT_ONCE)], excludeId: integer(body, "excludeId") ?? 0))]))
    }

    func updateContact(request: Request): Response {
        let session = auth.requireAdmin(request)
        let id = customerId(request)
        let body = request.json()
        let patch = match (body.get("patch")) {
            case Some(found: JsonObject) => found
            case _ => JsonObject()
        }
        let (duplicate, result) = audited(session, "customer.update", id.toString(), body) {
            (id.toString(), updateCustomerContact(db, id, patch))
        }
        changed(duplicate)
        ok(jsonOf([("duplicate", JsonBool(duplicate)), ("result", result)]))
    }

    func addVehicle(request: Request): Response {
        let session = auth.requireAdmin(request)
        let id = customerId(request)
        let body = request.json()
        let vehicle = match (body.get("vehicle")) {
            case Some(found: JsonObject) => found
            case _ => JsonObject()
        }
        let (duplicate, result) = audited(session, "customer.vehicle.add", id.toString(), body) {
            (id.toString(), addCustomerVehicle(db, id, vehicle))
        }
        changed(duplicate)
        ok(jsonOf([("duplicate", JsonBool(duplicate)), ("vehicle", result)]), status: if (duplicate) { 200 } else { 201 })
    }

    func updateVehicle(request: Request): Response {
        let session = auth.requireAdmin(request)
        let id = customerId(request)
        let body = request.json()
        let carId = positiveId(jsonScalar(body.get("carId"))) ??
            throw workspaceError(400, "invalid_vehicle", "Автомобиль не найден")
        let patch = match (body.get("patch")) {
            case Some(found: JsonObject) => found
            case _ => JsonObject()
        }
        let (duplicate, result) = audited(session, "customer.vehicle.update", id.toString(), body) {
            (id.toString(), updateCustomerVehicle(db, id, carId, patch))
        }
        changed(duplicate)
        ok(jsonOf([("duplicate", JsonBool(duplicate)), ("vehicle", result)]))
    }

    func customers(request: Request): Response {
        auth.requireAdmin(request)
        let kind = choice(request.query("kind"), CUSTOMER_KINDS)
        let debt = choice(request.query("debt"), CUSTOMER_DEBTS)
        let q = searchText(request)
        let page = listBalanceCustomers(db, kind, debt, q, pageOffset(request), pageLimit(request, CUSTOMER_PAGE_SIZE))
        page.put("filters", jsonOf([("q", JsonString(q)), ("kind", JsonString(kind)), ("debt", JsonString(debt))]))
        ok(page)
    }

    func customer(request: Request): Response {
        auth.requireAdmin(request)
        let detail = customerDetail(db, customerId(request)) ?? return fail(404, "Клиент не найден",
            data: jsonOf([("code", JsonString("not_found"))]))
        ok(jsonOf([("customer", detail)]))
    }

    func ledgerPayment(request: Request): Response {
        let session = auth.requireAdmin(request)
        let id = customerId(request)
        let body = request.json()
        let amount = parseAmountMinor(jsonScalar(body.get("amount"))) ??
            throw workspaceError(400, "invalid_amount", "Укажите сумму больше нуля (не более двух знаков после запятой)")
        let paidAt = jsonText(body, "paidAt")
        if (paidAt != "" && !validPaidAt(db, paidAt)) {
            throw workspaceError(400, "future_payment", "Дата оплаты не может быть в будущем")
        }
        let comment = jsonText(body, "comment").trimAscii()
        if (comment.toRuneArray().size > MAX_COMMENT) {
            throw workspaceError(400, "invalid_payment", "Проверьте данные оплаты")
        }
        let document = jsonText(body, "document")
        let input = LedgerPayment(id, amount, jsonText(body, "method"), if (paidAt == "") { None } else { paidAt },
            if (comment == "") { None } else { comment }, if (document == "") { None } else { document },
            adminActor(session), jsonText(body, "submissionKey"))
        let (duplicate, result) = audited(session, "payment.ledger", id.toString(), body) {
            if (!customerExists(db, id)) {
                throw workspaceError(404, "not_found", "Клиент не найден")
            }
            (id.toString(), recordCustomerPayment(db, input))
        }
        if (!duplicate) {
            publishLedger(result)
        }
        let response = jsonOf([("duplicate", JsonBool(duplicate))])
        if (let Some(fields) <- (result as JsonObject)) {
            for ((key, value) in fields.getFields()) {
                response.put(key, value)
            }
        }
        ok(response)
    }

    func publishLedger(result: JsonValue): Unit {
        if (let Some(fields) <- (result as JsonObject)) {
            for (id in jsonArrayOf(fields.get("orderIds"))) {
                events.publish("order.updated", id.asInt().getValue())
            }
            for (id in jsonArrayOf(fields.get("reservationIds"))) {
                events.publish("booking.updated", id.asInt().getValue())
            }
        }
        events.publish("customer.updated", 0)
    }

    func linePayments(request: Request): Response {
        let session = auth.requireAdmin(request)
        let body = request.json()
        let id = positiveId(jsonScalar(body.get("customerId"))) ??
            throw workspaceError(400, "invalid_customer", "Клиент не выбран")
        let targets = jsonObjects(body.get("targets"))
        let (duplicate, result) = audited(session, "payment.record", id.toString(), body) {
            (id.toString(), recordLinePayments(db, id, jsonText(body, "method"), targets))
        }
        if (!duplicate) {
            for (target in targets) {
                match (jsonText(target, "kind")) {
                    case "part" => events.publish("order.updated", integer(target, "orderId") ?? 0)
                    case _ => events.publish("booking.updated", integer(target, "reservationId") ?? 0)
                }
            }
            events.publish("customer.updated", 0)
        }
        ok(jsonOf([("duplicate", JsonBool(duplicate)), ("payment", result)]))
    }
}

func jsonArrayOf(value: ?JsonValue): Array<JsonValue> {
    match (value) {
        case Some(list: JsonArray) => list.getItems().toArray()
        case _ => []
    }
}

func jsonOrNull(value: ?String): JsonValue {
    match (value) {
        case Some(text) => JsonString(text)
        case None => JsonNull()
    }
}
