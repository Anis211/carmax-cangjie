package carmax_server.services

import std.collection.*
import std.convert.*
import std.time.*
import stdx.encoding.json.*
import stdx.net.http.*
import carmax_server.ai.*
import carmax_server.http.*
import carmax_server.models.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*
import carmax_server.vendors.*

const FIRST_CAR_YEAR = 1886
const VIN_LOOKUPS_PER_MINUTE = 8
public const VIN_LOOKUP_PATH = "/api/account/vin-lookup"
let vinLookups = FixedWindowLimiter(VIN_LOOKUPS_PER_MINUTE, Duration.minute)
const MAX_MILEAGE = 10_000_000
const MAX_LIFESPAN_PARTS = 8
const LIFESPAN_REQUESTS_PER_WINDOW = 150
const LIFESPAN_ESTIMATES_PER_WINDOW = 80
let lifespanRequests = FixedWindowLimiter(LIFESPAN_REQUESTS_PER_WINDOW, Duration.minute * 5)
let lifespanEstimates = FixedWindowLimiter(LIFESPAN_ESTIMATES_PER_WINDOW, Duration.minute * 15)
let LIFESPAN_REQUEST_BUDGET = Duration.second * 45
const MAX_MARK_IDS = 50
const EVENTS_PAGE = 100
const MAX_TEXT = 80
const MAX_COLOR = 40
const MAX_PLATE = 32
const MAX_PLACE = 80
const VEHICLE_NOT_FOUND = "Vehicle was not found"
const VEHICLE_NOT_IN_GARAGE = "That vehicle is not in your garage"
const SECONDS_PER_MONTH = 2629746
const MAX_ORDER_LINES = 20
const MAX_LINE_QUANTITY = 99

let PARTS_OF_WORK = "coalesce((select jsonb_agg(to_jsonb(p) order by p.id) from reservation_repair_items p " +
    "where p.reservation_repair_work_id = w.id), '[]')"
let WORKS_OF_VISIT = "coalesce((select jsonb_agg(to_jsonb(w) || jsonb_build_object('parts', ${PARTS_OF_WORK}) " +
    "order by w.id) from reservation_repair_works w where w.reservation_id = r.id), '[]')"
let ITEMS_OF_ORDER = "coalesce((select jsonb_agg(to_jsonb(i) - 'vendor_price' order by i.id) from part_order_items i " +
    "where i.part_order_id = o.id), '[]')"
let ORDER_TOTAL = "coalesce((select sum(i.price * i.quantity) from part_order_items i where i.part_order_id = o.id), 0)"
let ORDER_REFERENCE_TOTAL = "coalesce((select sum(coalesce(i.reference_price, i.price) * i.quantity) " +
    "from part_order_items i where i.part_order_id = o.id), 0)"
let ORDER_DISCOUNTED = "(o.repair_discount_percent > 0 and ${ORDER_REFERENCE_TOTAL} > ${ORDER_TOTAL})"
let ORDER_ACTIVE = "exists (select 1 from part_order_items i where i.part_order_id = o.id " +
    "and i.status not in ('received', 'installed'))"
let VISIT_COST = "coalesce((select sum(w.cost) from reservation_repair_works w where w.reservation_id = r.id " +
    "and w.cost_status <> 'pending'), 0) + coalesce((select sum(p.total_price) from reservation_repair_items p " +
    "join reservation_repair_works w on w.id = p.reservation_repair_work_id where w.reservation_id = r.id " +
    "and p.price_status <> 'pending'), 0)"
let PINNED_ORDER = "(exists (select 1 from reservations v where v.id = o.reservation_id and upper(v.client_car_vin) = $2) " +
    "or exists (select 1 from part_order_items i where i.part_order_id = o.id and upper(i.vin) = $2))"
let PINNED_SESSION = "(s.car_id = $3::int or exists (select 1 from reservations v where v.id = s.reservation_id " +
    "and upper(v.client_car_vin) = $2))"
let IMPORT_HISTORY = "with offered as (" +
    "select 'part' as kind, i.id as source_id, o.purchase_date as occurred_at, i.name as title, i.brand, " +
    "i.quantity, i.price as amount, i.status from part_order_items i join part_orders o on o.id = i.part_order_id " +
    "where upper(i.vin) = $2 and o.user_id <> $3 " +
    "union all select 'work', w.id, r.date, coalesce(nullif(w.service_type, ''), w.description), null, null, " +
    "w.cost, w.status from reservation_repair_works w join reservations r on r.id = w.reservation_id " +
    "where upper(r.client_car_vin) = $2 and r.client_id <> $3 and w.status = 'completed'), " +
    "inserted as (insert into car_history_imports (car_id, kind, source_id, occurred_at, title, brand, quantity, " +
    "amount, status) select $1, kind, source_id, occurred_at, title, brand, quantity, amount, status from offered " +
    "on conflict do nothing) select count(*)::text from offered"
let IMPORTED_HISTORY = "coalesce((select jsonb_agg(jsonb_build_object('id', h.id, 'kind', h.kind, " +
    "'date', h.occurred_at, 'title', h.title, 'brand', h.brand, 'quantity', h.quantity, 'status', h.status) " +
    "order by h.occurred_at desc nulls last, h.id desc) from car_history_imports h where h.car_id = $3::int), '[]')"
let ORDER_VINS = "coalesce((select jsonb_agg(distinct v.vin) from (select upper(trim(r2.client_car_vin)) as vin " +
    "from reservations r2 where r2.id = o.reservation_id union select upper(trim(i.vin)) from part_order_items i " +
    "where i.part_order_id = o.id) v where coalesce(v.vin, '') <> ''), '[]')"
let DELIVERED_ORDER = "exists (select 1 from part_order_items d where d.part_order_id = o.id " +
    "and d.status in ('received', 'installed'))"

let EVENT_LABEL = "case e.type " +
    "when 'session_started' then 'Сеанс ремонта начат' " +
    "when 'worker_assigned' then coalesce((e.payload->>'workerName') || ' подключился к ремонту', " +
    "'Мастер подключился к ремонту') " +
    "when 'box_assigned' then 'Автомобиль перемещён в ремонтный бокс' " +
    "when 'parts_proposal_sent' then 'Подготовлено предложение по запчастям' " +
    "when 'part_marked_reusable' then coalesce(e.payload->>'partName', 'Запчасть') || ': можно использовать повторно' " +
    "when 'part_marked_must_buy' then coalesce(e.payload->>'partName', 'Запчасть') || ': требуется замена' " +
    "when 'part_analogs_sent' then 'Отправлены варианты замены: ' || coalesce(e.payload->>'partName', 'запчасть') " +
    "when 'part_analog_selected' then coalesce(e.payload->>'partName', 'Запчасть на замену') || ': согласовано' " +
    "when 'part_analogs_declined' then coalesce(e.payload->>'partName', 'Запчасть на замену') || ': отклонено' " +
    "when 'repair_work_logged' then coalesce(e.payload->>'serviceType', 'Ремонтная работа') || ': добавлено' " +
    "when 'repair_work_notified' then 'Ход ремонта обновлён' " +
    "when 'repair_work_cost_corrected' then 'Стоимость ремонта обновлена' " +
    "when 'part_order_attached' then 'Заказ запчастей привязан к ремонту' " +
    "when 'part_order_detached' then 'Заказ запчастей отвязан от ремонта' " +
    "when 'session_ended' then 'Ремонтные работы завершены' " +
    "when 'pickup_notification_sent' then 'Автомобиль готов к выдаче' end"

func visits(filter: String): String {
    "coalesce((select jsonb_agg(to_jsonb(r) || jsonb_build_object('works', ${WORKS_OF_VISIT}, 'cost', ${VISIT_COST}) " +
        "order by r.date desc, r.id desc) from reservations r where ${filter}), '[]')"
}

let SESSION_WORKS = "coalesce((select jsonb_agg(jsonb_build_object('id', w.work_id, 'name', w.service_type, " +
    "'description', w.description, 'status', w.status, 'cost', w.cost, 'cost_status', w.cost_status, " +
    "'parts', coalesce((select jsonb_agg(jsonb_build_object('id', 'repair:' || p.id, 'brand', null, 'name', p.name, " +
    "'quantity', p.quantity, 'unit_price', p.unit_price, 'price', p.total_price, 'status', p.status, " +
    "'price_status', p.price_status) order by p.id) from reservation_repair_items p " +
    "where p.reservation_repair_work_id = w.id), '[]')) order by w.id) " +
    "from reservation_repair_works w where w.reservation_id = s.reservation_id), '[]')"
let SESSION_ORDERED_PARTS = "coalesce((select jsonb_agg(jsonb_build_object('id', 'order:' || i.id, " +
    "'brand', nullif(i.brand, ''), 'name', i.name, 'quantity', i.quantity, 'unit_price', i.price, " +
    "'price', i.price * i.quantity, 'status', i.status) order by i.id) from part_order_items i " +
    "join part_orders o on o.id = i.part_order_id where o.reservation_id = s.reservation_id), '[]')"
let SESSION_ACTIVITY = "coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'label', ${EVENT_LABEL}, " +
    "'created_at', e.created_at) order by e.created_at, e.id) from session_events e where e.session_id = s.id " +
    "and ${EVENT_LABEL} is not null), '[]')"

func sessions(filter: String): String {
    "coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'status', s.status, 'source', s.source, " +
        "'car_id', s.car_id, 'created_at', s.created_at, 'updated_at', s.updated_at, 'ended_at', s.ended_at, " +
        "'vehicle', jsonb_build_object('id', c.id, 'vin', coalesce(c.vin, r.client_car_vin), " +
        "'make', coalesce(c.make, r.client_car_make), 'model', coalesce(c.model, r.client_car_model), " +
        "'year', coalesce(c.year, r.client_car_year), 'license_plate', coalesce(c.license_plate, " +
        "r.client_car_license_plate)), 'works', ${SESSION_WORKS}, 'unassigned_parts', ${SESSION_ORDERED_PARTS}, " +
        "'activity', ${SESSION_ACTIVITY}) order by s.status = 'active' desc, s.updated_at desc, s.id desc) " +
        "from live_sessions s left join cars c on c.id = s.car_id left join reservations r on r.id = s.reservation_id " +
        "where s.user_id = $1 and ${filter}), '[]')"
}

func orders(filter: String): String {
    "coalesce((select jsonb_agg(to_jsonb(o) || jsonb_build_object('items', ${ITEMS_OF_ORDER}, " +
        "'total', ${ORDER_TOTAL}, 'active', ${ORDER_ACTIVE}, 'vehicle_vins', ${ORDER_VINS}, " +
        "'discount_percent', case when ${ORDER_DISCOUNTED} then o.repair_discount_percent else 0 end, " +
        "'reference_total', case when ${ORDER_DISCOUNTED} then ${ORDER_REFERENCE_TOTAL} end, " +
        "'discount_saved', case when ${ORDER_DISCOUNTED} then ${ORDER_REFERENCE_TOTAL} - ${ORDER_TOTAL} else 0 end) " +
        "order by o.purchase_date desc nulls first, o.id desc) from part_orders o where ${filter}), '[]')"
}

public class Account {
    let db: Db
    let auth: Auth
    let bus: Events
    let cars: PgRepository<Car>
    let users: PgRepository<User>

    public init(db: Db, auth: Auth, events: Events) {
        this.db = db
        this.auth = auth
        this.bus = events
        this.cars = PgRepository<Car>(db)
        this.users = PgRepository<User>(db)
    }

    public func register(router: Router): Unit {
        router.get("/api/account/overview", overview)
        router.patch("/api/account/vehicle-focus", focusVehicle)
        router.get("/api/account/profile", profile)
        router.patch("/api/account/profile", updateProfile)
        router.post("/api/account/vehicles", addVehicle)
        router.post("/api/account/vehicles/:carId/binding", bindVehicle)
        router.get("/api/account/vehicles/:carId/history", vehicleHistory)
        router.post("/api/account/vehicles/:carId/part-lifespan", partLifespan)
        router.get("/api/account/notifications", notifications)
        router.post("/api/account/notifications", markNotificationsRead)
        router.get("/api/account/discount-card", discountCard)
        router.post("/api/account/part-orders", placeOrder)
        router.get("/api/account/part-orders/:orderId/items/:itemId", partOrderItem)
        router.post("/api/account/vin-lookup", vinLookup)
        router.get("/api/account/conversations", conversations)
        router.get("/api/account/events", events)
    }

    func overview(request: Request): Response {
        let user = auth.requireUser(request)
        let pinned = db.json("select row_to_json(c)::text from users u join cars c on c.id = u.pinned_car_id " +
            "and c.user_id = u.id and c.unbound_at is null where u.id = $1", [user.id.toString()])
        let isPinned = pinned is JsonObject
        let scope = { filter: String => if (isPinned) { filter } else { "true" } }
        let unpinned = "jsonb_build_object('orders', ${orders("o.user_id = $1")}, " +
            "'visits', ${visits("r.client_id = $1")}, 'sessions', ${sessions("s.status = 'active'")})"
        let params: Array<?String> = if (isPinned) {
            let car = Car(pinned.asObject())
            [user.id.toString(), car.vin.toAsciiUpper(), car.id.toString()]
        } else {
            [user.id.toString()]
        }
        let data = db.json("select jsonb_build_object(" +
            "'garage', coalesce((select jsonb_agg(to_jsonb(c) order by c.id) from cars c " +
            "where c.user_id = $1 and c.unbound_at is null), '[]'), " +
            "'archive', coalesce((select jsonb_agg(to_jsonb(c) order by c.unbound_at desc) from cars c " +
            "where c.user_id = $1 and c.unbound_at is not null), '[]'), " +
            "'orders', ${orders("o.user_id = $1 and ${scope(PINNED_ORDER)}")}, " +
            "'visits', ${visits("r.client_id = $1 and ${scope("upper(r.client_car_vin) = $2")}")}, " +
            "'sessions', ${sessions(scope(PINNED_SESSION))}, " +
            "'priority', ${if (isPinned) { unpinned } else { "null" }})::text", params).asObject()
        data.put("profile", publicUser(user))
        data.put("channels", JsonArray([JsonString(user.chatSource)]))
        data.put("pinned_car_id", if (isPinned) { pinned.asObject().get("id").getOrThrow() } else { JsonNull() })
        data.put("reference_garage", JsonArray(loadVehicleGarage(db, user.id).referenceGarage |> map { entry: ReferenceGarageEntry =>
            (entry.toJson() as JsonValue).getOrThrow() } |> collectArrayList))
        withSessionsProgress(data)
        if (let Some(priority) <- data.get("priority")) {
            if (priority is JsonObject) {
                withSessionsProgress(withVisitDiscounts(priority.asObject()))
            }
        }
        ok(withVisitDiscounts(data))
    }

    func focusVehicle(request: Request): Response {
        let user = auth.requireUser(request)
        let carId: ?Int64 = match (request.json().get("car_id")) {
            case None => None
            case Some(v) where v is JsonNull => None
            case Some(v) where v is JsonInt && v.asInt().getValue() > 0 => v.asInt().getValue()
            case _ => throw ApiError(400, VEHICLE_NOT_IN_GARAGE)
        }
        if (let Some(id) <- carId) {
            match (cars.find(id)) {
                case Some(car) where car.userId == user.id && car.unboundAt.isNone() => ()
                case _ => throw ApiError(404, VEHICLE_NOT_IN_GARAGE)
            }
        }
        db.query("update users set pinned_car_id = $2::int, updated_at = now() where id = $1",
            [user.id.toString(), carId.map { id => id.toString() }])
        ok(jsonOf([("pinned_car_id", carId.map { id => JsonInt(id) } ?? JsonNull())]))
    }

    func profile(request: Request): Response {
        ok(jsonOf([("user", publicUser(auth.requireUser(request)))]))
    }

    func updateProfile(request: Request): Response {
        let user = auth.requireUser(request)
        let body = request.json()
        let name = body.get("name").map { _ => validName(text(body, "name")) }
        let email = contactEdit(body, "email", INVALID_EMAIL, normalizeEmail).flatMap { next: ?String =>
            if (next == user.email) { None<?String> } else { Some(next) } }
        let phone = contactEdit(body, "phone", INVALID_PHONE, normalizePhone).flatMap { next: ?String =>
            if (next == user.phone) { None<?String> } else { Some(next) } }
        checkContactFree("email", email, user, EMAIL_TAKEN)
        checkContactFree("phone", phone, user, PHONE_TAKEN)
        if ((email ?? user.email).isNone() && (phone ?? user.phone).isNone()) {
            throw ApiError(409, CONTACT_REQUIRED, data: jsonOf([("field", JsonString("contact"))]))
        }
        let city = body.get("city").map { _ => clip(text(body, "city"), MAX_PLACE) }
        let country = body.get("country").map { _ => clip(text(body, "country"), MAX_PLACE) }
        let updated = db.json("update users set name = coalesce($2, name), " +
            "email = case when $3::boolean then $4 else email end, " +
            "email_verified = email_verified and not $3::boolean, " +
            "phone = case when $5::boolean then $6 else phone end, " +
            "is_verified = is_verified and not $5::boolean, " +
            "city = case when $7::boolean then $8 else city end, " +
            "country = case when $9::boolean then $10 else country end, updated_at = now() " +
            "where id = $1 returning row_to_json(users)::text",
            [user.id.toString(), name, email.isSome().toString(), email ?? None, phone.isSome().toString(),
                phone ?? None, city.isSome().toString(), city ?? None, country.isSome().toString(), country ?? None])
        let needs = ArrayList<JsonValue>()
        if ((email ?? None).isSome()) {
            needs.add(JsonString("email"))
        }
        if ((phone ?? None).isSome()) {
            needs.add(JsonString("phone"))
        }
        ok(jsonOf([("user", publicUser(User(updated.asObject()))), ("needs_verification", JsonArray(needs))]))
    }

    func checkContactFree(column: String, change: ??String, user: User, taken: String): Unit {
        if (let Some(Some(value)) <- change) {
            if (!db.query("select 1 from users where ${column} = $1 and id <> $2", [value, user.id.toString()]).isEmpty()) {
                throw ApiError(409, taken, data: jsonOf([("field", JsonString(column))]))
            }
        }
    }

    func addVehicle(request: Request): Response {
        let user = auth.requireUser(request)
        let body = request.json()
        let vin = normalizeVin(text(body, "vin")) ?? throw ApiError(400, "Enter a valid 17-character VIN")
        let make = clip(text(body, "make"), MAX_TEXT)
        let model = clip(text(body, "model"), MAX_TEXT)
        if (make.isNone() || model.isNone()) {
            throw ApiError(400, "Make and model are required")
        }
        let year = integer(body, "year") ?? 0
        if (year < FIRST_CAR_YEAR || year > DateTime.now().year + 1) {
            throw ApiError(400, "Enter a valid vehicle year")
        }
        let mileage = integer(body, "mileage")
        if (body.get("mileage").map { v => !(v is JsonNull) } ?? false) {
            if (mileage.map { m => m < 0 || m > MAX_MILEAGE } ?? true) {
                throw ApiError(400, "Enter a valid mileage")
            }
        }
        for (car in cars.findBy("user_id", user.id.toString())) {
            if (car.vin == vin) {
                if (car.unboundAt.isNone()) {
                    return ok(jsonOf([("car", car.toJson()), ("created", JsonBool(false))]))
                }
                car.unboundAt = None
                return ok(jsonOf([("car", cars.update(car).toJson()), ("created", JsonBool(false)),
                    ("rebound", JsonBool(true)), ("imported_count", JsonInt(importHistory(car)))]))
            }
        }
        let draft = Car()
        draft.userId = user.id
        draft.vin = vin
        draft.make = make
        draft.model = model
        draft.year = year
        draft.mileage = mileage
        draft.color = clip(text(body, "color"), MAX_COLOR)
        draft.licensePlate = clip(text(body, "license_plate"), MAX_PLATE)
        draft.engine = clip(text(body, "engine"), MAX_TEXT)
        draft.transmission = clip(text(body, "transmission"), MAX_TEXT)
        draft.driveType = clip(text(body, "drive_type"), MAX_TEXT)
        draft.fuelType = clip(text(body, "fuel_type"), MAX_TEXT)
        let car = cars.insert(draft)
        ok(jsonOf([("car", car.toJson()), ("created", JsonBool(true)), ("imported_count", JsonInt(importHistory(car)))]),
            status: 201)
    }

    func importHistory(car: Car): Int64 {
        Int64.parse(db.query(IMPORT_HISTORY, [car.id.toString(), car.vin.toAsciiUpper(), car.userId.toString()])[0] ??
            "0")
    }

    func ownedCar(request: Request, user: User): Car {
        match (cars.find(request.intParam("carId"))) {
            case Some(car) where car.userId == user.id => car
            case _ => throw ApiError(404, VEHICLE_NOT_FOUND)
        }
    }

    func bindVehicle(request: Request): Response {
        let user = auth.requireUser(request)
        let bound = match (request.json().get("bound")) {
            case Some(v) where v is JsonBool => v.asBool().getValue()
            case _ => throw ApiError(400, "bound must be true or false")
        }
        let car = ownedCar(request, user)
        let updated = db.json("update cars set unbound_at = case when $2::boolean then null else now() end " +
            "where id = $1 returning row_to_json(cars)::text", [car.id.toString(), bound.toString()])
        if (bound) {
            return ok(jsonOf([("car", updated), ("imported_count", JsonInt(importHistory(car)))]))
        }
        db.query("update users set pinned_car_id = null, updated_at = now() where id = $1 and pinned_car_id = $2::int",
            [user.id.toString(), car.id.toString()])
        ok(jsonOf([("car", updated)]))
    }

    func vehicleHistory(request: Request): Response {
        let user = auth.requireUser(request)
        let car = ownedCar(request, user)
        let visitsOfCar = visits("r.client_id = $1 and r.client_car_vin = $2")
        let ordersOfCar = orders(
            "o.user_id = $1 and o.reservation_id in (select id from reservations where client_id = $1 and client_car_vin = $2)")
        let data = db.json("select jsonb_build_object('visits', ${visitsOfCar}, 'orders', ${ordersOfCar}, " +
            "'imported', ${IMPORTED_HISTORY})::text", [user.id.toString(), car.vin, car.id.toString()]).asObject()
        data.put("car", car.toJson())
        ok(withVisitDiscounts(data))
    }

    func partLifespan(request: Request): Response {
        let user = auth.requireUser(request)
        if (let Some(retryAfter) <- lifespanRequests.check("lifespan:req:${user.id}")) {
            return fail(429, "Too many requests", data: jsonOf([("retry_after_seconds", JsonInt(retryAfter))]))
        }
        let car = ownedCar(request, user)
        let ids = HashSet<Int64>()
        if (let Some(raw) <- request.json().get("part_ids")) {
            if (raw is JsonArray) {
                for (item in raw.asArray().getItems()) {
                    if (item is JsonInt && item.asInt().getValue() > 0 && ids.size < MAX_LIFESPAN_PARTS) {
                        ids.add(item.asInt().getValue())
                    }
                }
            }
        }
        if (ids.isEmpty()) {
            throw ApiError(400, "No parts requested")
        }
        let fitted = db.json("select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'elapsed_months', " +
            "extract(epoch from now() - coalesce(p.arrival_date, p.purchase_date, r.date)) / ${SECONDS_PER_MONTH}) " +
            "order by p.id)::text " +
            "from reservation_repair_items p join reservation_repair_works w on w.id = p.reservation_repair_work_id " +
            "join reservations r on r.id = w.reservation_id " +
            "where r.client_id = $1 and r.client_car_vin = $2 and p.id = any($3::int[])",
            [user.id.toString(), car.vin, "{${String.join(ids.toArray().map { id => id.toString() }, delimiter: ",")}}"])
        if (fitted is JsonNull) {
            throw ApiError(400, "Unknown parts for this vehicle")
        }
        let context = CarContext("saved_car", car.make ?? "", car.model ?? "", car.year, car.engine ?? "", [])
        let carLabel = String.join([car.make ?? "", car.model ?? "", car.year.map { y: Int64 => y.toString() } ?? ""] |>
            filter { piece: String => piece != "" } |> collectArray, delimiter: " ")
        let deadline = MonoTime.now() + LIFESPAN_REQUEST_BUDGET
        let client = genaiClient()
        let extractor = chatClient()
        let running = fitted.asArray().getItems() |> map { part: JsonValue =>
            spawn {
                let fields = part.asObject()
                let name = fields.get("name").getOrThrow().asString().getValue()
                let estimate = readLifespanCache(db, context, name, "") ?? if (let Some(_) <- lifespanEstimates.check("lifespan:est:${user.id}")) {
                    Lifespan.failed("rate_limited")
                } else {
                    let fresh = estimatePartLifespan(name, client, extractor, carLabel: carLabel, mileage: car.mileage, deadline: deadline)
                    writeLifespanCache(db, context, name, "", fresh)
                    fresh
                }
                jsonOf([("part_id", fields.get("id").getOrThrow()), ("estimate", lifespanJson(estimate, number(fields, "elapsed_months")))])
            }
        } |> collectArray
        let estimates = JsonArray()
        for (task in running) {
            estimates.add(task.get())
        }
        ok(jsonOf([("estimates", estimates)]))
    }

    func lifespanJson(estimate: Lifespan, elapsedMonths: Float64): JsonObject {
        let json = estimate.toJson()
        if (let Some(progress) <- lifespanProgress(estimate, elapsedMonths)) {
            json.put("state", JsonString(progress.state))
            json.put("label", JsonString(progress.label))
            json.put("tone", JsonString(progress.tone))
            json.put("position", JsonFloat(progress.position))
            json.put("window_start", JsonFloat(progress.windowStart))
            json.put("elapsed_months", JsonFloat(progress.elapsedMonths))
            json.put("assumes_mileage", JsonBool(progress.assumesMileage))
            json.put("remaining", progress.remainingMonths.map { m: Float64 => (JsonString(formatMonthsRu(m)) as JsonValue).getOrThrow() } ?? JsonNull())
            json.put("overrun", progress.overrunMonths.map { m: Float64 => (JsonString(formatMonthsRu(m)) as JsonValue).getOrThrow() } ?? JsonNull())
        }
        json
    }

    func notifications(request: Request): Response {
        let user = auth.requireUser(request)
        ok(db.json("select jsonb_build_object('items', coalesce((select jsonb_agg(to_jsonb(n) " +
            "order by n.created_at desc, n.id desc) from (select * from notifications where user_id = $1 " +
            "order by created_at desc, id desc limit 50) n), '[]'), 'unread_count', " +
            "(select count(*) from notifications where user_id = $1 and read_at is null))::text",
            [user.id.toString()]).asObject())
    }

    func markNotificationsRead(request: Request): Response {
        let user = auth.requireUser(request)
        let ids: ?String = match (request.json().get("ids")) {
            case Some(v) where !(v is JsonNull) => notificationIds(v)
            case _ => None
        }
        ok(db.json("with marked as (update notifications set read_at = now() where user_id = $1 and read_at is null " +
            "and ($2::int[] is null or id = any($2::int[])) returning id) select jsonb_build_object(" +
            "'marked', (select count(*) from marked), 'unread_count', (select count(*) from notifications " +
            "where user_id = $1 and read_at is null) - (select count(*) from marked))::text",
            [user.id.toString(), ids]).asObject())
    }

    func loyaltyOf(user: User): (JsonObject, LoyaltyCard) {
        loyaltyStanding(db, user.id)
    }

    func discountCard(request: Request): Response {
        let (standing, card) = loyaltyOf(auth.requireUser(request))
        let next: JsonValue = match (card.next) {
            case Some(tier) => jsonOf([("level", JsonInt(tier.level)), ("name", JsonString(tier.name)),
                ("percent", JsonInt(tier.percent)), ("purchases_remaining", JsonInt(card.purchasesRemaining)),
                ("spend_remaining", card.spendRemaining.map { s => JsonFloat(s) } ?? JsonNull())])
            case None => JsonNull()
        }
        let tiers = JsonArray()
        for (tier in LOYALTY_TIERS) {
            tiers.add(tier.toJson())
        }
        ok(jsonOf([("card", jsonOf([("level", JsonInt(card.tier.level)), ("key", JsonString(card.tier.key)),
            ("name", JsonString(card.tier.name)), ("percent", JsonInt(card.tier.percent)),
            ("has_card", JsonBool(card.hasCard)), ("progress", JsonFloat(card.progress)),
            ("next_step", JsonString(describeNextLevel(card)))])),
            ("standing", standing), ("next", next), ("tiers", tiers)]))
    }

    func placeOrder(request: Request): Response {
        let user = auth.requireUser(request)
        let invalid = ApiError(400, "Invalid order items")
        let lines = match (request.json().get("items")) {
            case Some(v) where v is JsonArray => v.asArray().getItems()
            case _ => throw invalid
        }
        if (lines.size == 0 || lines.size > MAX_ORDER_LINES) {
            throw invalid
        }
        let quoteIds = HashSet<String>()
        let rows = JsonArray()
        for (line in lines) {
            if (!(line is JsonObject)) {
                throw invalid
            }
            let fields = line.asObject()
            let quoteId = text(fields, "quote_id")
            let quantity = integer(fields, "quantity") ?? throw invalid
            if (!isQuoteId(quoteId) || quantity < 1 || quantity > MAX_LINE_QUANTITY || !quoteIds.add(quoteId)) {
                throw invalid
            }
            rows.add(jsonOf([("quote_id", JsonString(quoteId)), ("quantity", JsonInt(quantity))]))
        }
        let quoted = db.json("select coalesce(jsonb_agg(jsonb_build_object('price', q.price, 'list_price', q.list_price)), '[]')::text " +
            "from part_quotes q where q.user_id = $1 and q.expires_at > now() and q.id in " +
            "(select x->>'quote_id' from jsonb_array_elements($2::jsonb) x)", [user.id.toString(), rows.toString()]).asArray()
        let charged = quoted.getItems() |> map { entry: JsonValue =>
            let fields = entry.asObject()
            let list: ?Float64 = if (fields.get("list_price").getOrThrow() is JsonNull) { None } else { number(fields, "list_price") }
            (number(fields, "price"), list)
        } |> collectArray
        let order = db.json("with req as (select x->>'quote_id' as quote_id, (x->>'quantity')::int as quantity " +
            "from jsonb_array_elements($2::jsonb) x), live as (select q.*, req.quantity from req join part_quotes q " +
            "on q.id = req.quote_id and q.user_id = $1 and q.expires_at > now()), ok as (select count(*) = " +
            "(select count(*) from req) as all_known from live), o as (insert into part_orders " +
            "(user_id, order_id, purchase_date, client_discount_percent) select $1, " +
            "'CM-' || upper(substr(md5(random()::text), 1, 8)), now(), $3::numeric " +
            "from ok where all_known returning id, order_id), i as (insert into part_order_items " +
            "(part_order_id, part_id, name, brand, article, quantity, price, vendor_price, list_price, source, delivery_label) " +
            "select o.id, live.id, live.name, live.brand, live.article, live.quantity, live.price, live.vendor_price, " +
            "live.list_price, live.source, live.delivery_label from o, live returning price * quantity as line_total) " +
            "select json_build_object('id', o.id, 'order_id', o.order_id, 'total', (select sum(line_total) from i))::text from o",
            [user.id.toString(), rows.toString(), clientDiscountFromItems(charged).toString()])
        if (order is JsonNull) {
            throw ApiError(400, "Offer has expired. Refresh the offers and try again.")
        }
        bus.publish("order.created", order.asObject().get("id").getOrThrow().asInt().getValue())
        ok(jsonOf([("order", order)]), status: 201)
    }

    func partOrderItem(request: Request): Response {
        let user = auth.requireUser(request)
        let item = db.json("select ((to_jsonb(i) - 'vendor_price') || jsonb_build_object('order_id', o.order_id, " +
            "'purchase_date', o.purchase_date))::text from part_order_items i join part_orders o " +
            "on o.id = i.part_order_id where o.id = $1 and i.id = $2 and o.user_id = $3",
            [request.intParam("orderId").toString(), request.intParam("itemId").toString(), user.id.toString()])
        if (item is JsonNull) {
            throw ApiError(404, "Part was not found")
        }
        ok(jsonOf([("item", item)]))
    }

    func vinLookup(request: Request): Response {
        let user = auth.requireUser(request)
        if (let Some(refused) <- vinLookupRefusal(user)) {
            return refused
        }
        let (recognized, body) = lookUpVin(text(request.json(), "vin")) { _: String => }
        if (recognized) {
            ok(body)
        } else {
            fail(422, jsonText(body, "reason"), data: body)
        }
    }

    public func streamVinLookup(ctx: HttpContext, request: Request): ?Response {
        let user = (auth.session(request) ?? return fail(401, UNAUTHENTICATED)).user
        if (let Some(refused) <- vinLookupRefusal(user)) {
            return refused
        }
        let vin = text(request.json(), "vin")
        ctx.responseBuilder.status(200).header("Content-Type", "text/event-stream; charset=utf-8")
            .header("Cache-Control", "private, no-store, no-transform").header("X-Accel-Buffering", "no")
            .header("Transfer-Encoding", "chunked")
        let writer = HttpResponseWriter(ctx)
        let send = { event: String, data: JsonObject =>
            try {
                writer.write("event: ${event}\ndata: ${data.toString()}\n\n".toArray())
            } catch (_: Exception) {}
        }
        send("stage", jsonOf([("stage", JsonString("validate"))]))
        let (recognized, body) = lookUpVin(vin) { stage: String => send("stage", jsonOf([("stage", JsonString(stage))])) }
        body.put("success", JsonBool(recognized))
        send("result", body)
        None
    }

    func vinLookupRefusal(user: User): ?Response {
        let retryAfter = vinLookups.check("account:${user.id}") ?? return None
        fail(429, "rate_limited", data: jsonOf([("reason", JsonString("rate_limited")),
            ("retry_after_seconds", JsonInt(retryAfter))]))
    }

    func lookUpVin(vin: String, onStage: (String) -> Unit): (Bool, JsonObject) {
        try {
            let car = recognizeVin(db, vin, onStage: onStage)
            (true, jsonOf([("car", jsonOf([("vin", JsonString(car.vin)), ("make", JsonString(car.make)),
                ("model", JsonString(car.model)), ("year", car.year.map { y: Int64 => (JsonInt(y) as JsonValue).getOrThrow() } ?? JsonNull())]))]))
        } catch (e: VendorError) {
            (false, jsonOf([("reason", JsonString(e.code))]))
        }
    }

    func conversations(request: Request): Response {
        let user = auth.requireUser(request)
        let data = db.json("select jsonb_build_object('channel', $1::text, 'messages', coalesce((select jsonb_agg(" +
            "jsonb_build_object('text', trim(regexp_replace(m.text, '\\[SYSTEM_META:[^\\]]*\\]', '', 'g')), " +
            "'role', m.role, 'created_at', m.created_at) order by m.id) from chats c join chat_messages m " +
            "on m.chat_id = c.id where c.source = $1 and c.external_id = $2 and m.role in ('user', 'assistant')), " +
            "'[]'))::text", [user.chatSource, user.chatExternalId])
        ok(data.asObject())
    }

    func events(request: Request): Response {
        let user = auth.requireUser(request)
        let since = match (request.query("since")) {
            case Some(raw) => match (Int64.tryParse(raw)) {
                case Some(id) where id >= 0 => id
                case _ => throw ApiError(400, "since must be a non-negative event id")
            }
            case None => 0
        }
        ok(db.json("select jsonb_build_object('events', coalesce(jsonb_agg(to_jsonb(e) || jsonb_build_object(" +
            "'label', ${EVENT_LABEL}) order by e.id), '[]'), " +
            "'last_id', coalesce(max(e.id), $2::int), 'unread_notifications', (select count(*) from notifications " +
            "where user_id = $1 and read_at is null))::text from (select e.* from session_events e " +
            "join live_sessions s on s.id = e.session_id where s.user_id = $1 and e.id > $2::int " +
            "and e.type <> 'admin_note' order by e.id limit ${EVENTS_PAGE}) e",
            [user.id.toString(), since.toString()]).asObject())
    }
}

func notificationIds(value: JsonValue): String {
    let invalid = ApiError(400, "Invalid notification ids")
    if (!(value is JsonArray)) {
        throw invalid
    }
    let items = value.asArray().getItems()
    if (items.size == 0 || items.size > MAX_MARK_IDS) {
        throw invalid
    }
    let ids = ArrayList<String>()
    for (item in items) {
        if (!(item is JsonInt) || item.asInt().getValue() <= 0) {
            throw invalid
        }
        ids.add(item.asInt().getValue().toString())
    }
    "{${String.join(ids.toArray(), delimiter: ",")}}"
}

func contactEdit(body: JsonObject, key: String, invalid: String, normalize: (String) -> ?String): ??String {
    if (body.get(key).isNone()) {
        return None
    }
    let raw = text(body, key).trimAscii()
    if (raw == "") {
        return Some(None)
    }
    Some(normalize(raw) ?? throw ApiError(400, invalid, data: jsonOf([("field", JsonString(key))])))
}

func clip(value: String, maxLength: Int64): ?String {
    let runes = value.trimAscii().toRuneArray()
    if (runes.size == 0) {
        None
    } else {
        String(runes[0..min(runes.size, maxLength)])
    }
}

func integer(body: JsonObject, key: String): ?Int64 {
    match (body.get(key)) {
        case Some(v) where v is JsonInt => v.asInt().getValue()
        case _ => None
    }
}

func number(data: JsonObject, key: String): Float64 {
    match (data.get(key)) {
        case Some(v) where v is JsonInt => Float64(v.asInt().getValue())
        case Some(v) where v is JsonFloat => v.asFloat().getValue()
        case _ => 0.0
    }
}

public func customerStatusSnapshot(db: Db, userId: Int64): JsonObject {
    let data = db.json("select jsonb_build_object('garage', coalesce((select jsonb_agg(to_jsonb(c) order by c.id) " +
        "from cars c where c.user_id = $1 and c.unbound_at is null), '[]'), 'orders', ${orders("o.user_id = $1")}, " +
        "'visits', ${visits("r.client_id = $1")}, 'sessions', ${sessions("true")})::text", [userId.toString()]).asObject()
    withSessionsProgress(data)
}

func withSessionsProgress(data: JsonObject): JsonObject {
    for (session in jsonObjects(data.get("sessions"))) {
        withSessionProgress(session)
    }
    data
}

func withVisitDiscounts(data: JsonObject): JsonObject {
    if (let Some(list) <- data.get("visits")) {
        for (visit in list.asArray().getItems()) {
            let fields = visit.asObject()
            let discount = discountVisitTotal(number(fields, "cost"), number(fields, "client_discount_percent"))
            fields.put("cost", JsonFloat(discount.total))
            fields.put("list_cost", if (discount.percent > 0.0) { JsonFloat(discount.listTotal) } else { JsonNull() })
            fields.put("discount_percent", JsonFloat(discount.percent))
            fields.put("discount_saved", JsonFloat(discount.saved))
        }
    }
    data
}

func isQuoteId(value: String): Bool {
    value.size == Int64(QUOTE_ID_BYTES) * 2 && (value.toRuneArray() |> all { r: Rune => r.isAsciiNumber() || (r >= r'a' && r <= r'f') })
}

public func loyaltyStanding(db: Db, userId: Int64): (JsonObject, LoyaltyCard) {
    let standing = db.json("select jsonb_build_object(" +
        "'orders', (select count(*) from part_orders o where o.user_id = $1 and ${DELIVERED_ORDER}), " +
        "'parts_spent', coalesce((select sum(i.price * i.quantity) from part_orders o " +
        "join part_order_items i on i.part_order_id = o.id where o.user_id = $1 and ${DELIVERED_ORDER}), 0), " +
        "'visits', (select count(*) from reservations where client_id = $1 and status = 'completed'), " +
        "'labour_spent', coalesce((select sum(w.cost) from reservations r join reservation_repair_works w " +
        "on w.reservation_id = r.id where r.client_id = $1 and r.status = 'completed' " +
        "and w.cost_status <> 'pending'), 0), " +
        "'last_purchase_at', greatest((select max(o.purchase_date) from part_orders o where o.user_id = $1 " +
        "and ${DELIVERED_ORDER}), (select max(updated_at) from reservations where client_id = $1 " +
        "and status = 'completed')))::text", [userId.toString()]).asObject()
    let purchases = (integer(standing, "orders") ?? 0) + (integer(standing, "visits") ?? 0)
    let spent = number(standing, "parts_spent") + number(standing, "labour_spent")
    standing.put("purchases", JsonInt(purchases))
    standing.put("spent", JsonFloat(spent))
    (standing, resolveLoyaltyCard(purchases, spent))
}

public func loyaltyPercentOf(db: Db, userId: ?Int64): Float64 {
    match (userId) {
        case Some(id) => Float64(loyaltyStanding(db, id)[1].tier.percent)
        case None => 0.0
    }
}
