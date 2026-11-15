package carmax_server.services

import std.collection.*
import std.regex.*
import std.time.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.parts.*
import carmax_server.util.*

public let CUSTOMER_STATUS_CATEGORIES = ["part_orders", "reservations", "live_sessions"]
const PRE_RESOLVED_STATUS_CALL = "call_preresolved_customer_status"
const RECENT_ACTIVITY = 5
const VIN_TAIL = 4
const GROUP_DIVIDER = "\n\n──────────\n\n"
let STATUS_LABELS = HashMap<String, String>([("pending", "ожидает оформления"), ("ordered", "заказан"),
    ("shipped", "в пути"), ("received", "прибыл"), ("installed", "установлен"), ("scheduled", "запланирована"),
    ("in-progress", "в работе"), ("completed", "завершена"), ("cancelled", "отменена"), ("appointed", "назначена"),
    ("active", "идёт сейчас"), ("ended", "завершён")])
let ORDER_RANK = ["pending", "ordered", "shipped", "received", "installed"]

let MENTIONS_ORDER = [Regex("(?:^| )(?:мой|мои|моего|наши|наш) заказ(?: |$)"),
    Regex("(?:^| )(?:заказ|заказы|заказа|заказе|заказом|заказов|запчасть|запчасти|запчастей|деталь|детали)(?: |$)"),
    Regex("\\b(?:my order|my orders|part order|parts order)\\b")]
let CHECKS_ORDER = [Regex("(?:статус|где|когда|покажи|список|приех|пришел|пришла|пришли|достав|получен|получили|в пути|готов|" +
    "забрат|ожида|что (?:там )?(?:с|по) (?:моим |моему |моего |моей )?заказ)"),
    Regex("\\b(?:status|arriv|delivered|delivery|where|ready|shipped|received|pick up)\\b")]
let CREATES_ORDER = [Regex("(?:хочу|нужно|надо|можно) (?:заказать|купить|взять)|(?:оформи|закажи) "),
    Regex("\\b(?:want|need|place|make) (?:an? )?(?:new )?order\\b")]
let STILL_ASKS_ORDER = Regex("статус|приех|где|когда")
let MENTIONS_RESERVATION = [Regex("(?:запись|записи|записан|записана|бронь|брони|бронирован|резервац|визит|прием)"),
    Regex("\\b(?:appointment|booking|reservation|visit)\\b")]
let CHECKS_RESERVATION = [Regex("(?:статус|когда|на когда|какое время|во сколько|покажи|есть ли|подтверж|актуал|перенес|отмен)"),
    Regex("\\b(?:status|when|what time|show|confirmed|active|cancelled)\\b")]
let CREATES_RESERVATION = [Regex("(?:хочу|нужно|можно) записаться|(?:запиши|забронируй|оформи запись)"),
    Regex("\\b(?:book|make|create) (?:an? )?(?:appointment|booking|reservation)\\b")]
let STILL_ASKS_RESERVATION = Regex("статус|когда|на когда|во сколько")
let CHECKS_LIVE_SESSION = [Regex("(?:как (?:идет|проходит) ремонт|как там (?:моя )?(?:машина|авто|ремонт)|" +
    "статус (?:ремонта|машины|авто)|что (?:там )?(?:сейчас )?(?:с|по|делают с) (?:моей |моему )?" +
    "(?:машиной|машина|авто|автомобилем|ремонту|ремонтом)|(?:машина|авто|автомобиль) (?:уже )?готов|" +
    "готова ли (?:машина|авто)|когда (?:можно )?забрать (?:машину|авто|автомобиль)|ремонт (?:уже )?" +
    "(?:готов|закончен|завершен)|машину (?:уже )?сделали|(?:покажи|список) (?:моих )?(?:ремонтов|ремонта)|что уже сделали)"),
    Regex("\\b(?:repair status|how is (?:the |my )?(?:repair|car)|is (?:the |my )?car ready|" +
        "when can i pick up (?:the |my )?car|what are you doing (?:to|with) (?:the |my )?car)\\b")]

func anyMatch(patterns: Array<Regex>, text: String): Bool {
    patterns |> any { pattern: Regex => pattern.find(text).isSome() }
}

func statusText(value: String): String {
    let words = StringBuilder()
    var pendingSpace = false
    for (rune in value.toLower().toRuneArray()) {
        let kept = if (rune == r'ё') { r'е' } else { rune }
        if (kept.isLetter() || kept.isNumber()) {
            if (pendingSpace && words.size > 0) {
                words.append(r' ')
            }
            pendingSpace = false
            words.append(kept)
        } else {
            pendingSpace = true
        }
    }
    words.toString()
}

public func detectCustomerStatusIntent(text: String): ?Array<String> {
    let input = statusText(text)
    if (input == "") {
        return None
    }
    let categories = ArrayList<String>()
    if (anyMatch(MENTIONS_ORDER, input) && anyMatch(CHECKS_ORDER, input) &&
        (!anyMatch(CREATES_ORDER, input) || STILL_ASKS_ORDER.find(input).isSome())) {
        categories.add("part_orders")
    }
    if (anyMatch(MENTIONS_RESERVATION, input) && anyMatch(CHECKS_RESERVATION, input) &&
        (!anyMatch(CREATES_RESERVATION, input) || STILL_ASKS_RESERVATION.find(input).isSome())) {
        categories.add("reservations")
    }
    if (anyMatch(CHECKS_LIVE_SESSION, input)) {
        categories.add("live_sessions")
    }
    if (categories.isEmpty()) { None } else { categories.toArray() }
}

public func normalizeStatusCategories(value: ?JsonValue): Array<String> {
    let requested = match (value) {
        case Some(list: JsonArray) => list.getItems() |> map { item: JsonValue => (item as JsonString)?.getValue() ?? "" } |>
            collectArray
        case _ => Array<String>()
    }
    let valid = ArrayList<String>()
    for (category in requested where CUSTOMER_STATUS_CATEGORIES.contains(category) && !valid.contains(category)) {
        valid.add(category)
    }
    if (valid.isEmpty()) { CUSTOMER_STATUS_CATEGORIES } else { valid.toArray() }
}

public func preResolvedStatusCall(categories: Array<String>): JsonObject {
    let arguments = jsonOf([("categories", JsonArray(categories |> map { c: String => (JsonString(c) as JsonValue).getOrThrow() } |>
        collectArrayList))])
    let call = jsonOf([("id", JsonString(PRE_RESOLVED_STATUS_CALL)), ("type", JsonString("function")),
        ("function", jsonOf([("name", JsonString("check_customer_status")), ("arguments", JsonString(arguments.toString()))]))])
    jsonOf([("role", JsonString("assistant")), ("content", JsonString("")), ("tool_calls", JsonArray([call]))])
}

public func customerStatusTool(): JsonObject {
    JsonValue.fromStr("""
{"type": "function", "function": {"name": "check_customer_status",
 "description": "Read the current customer's existing part-order, service-reservation, and live-repair status. Use for direct or colloquial questions such as 'мой заказ приехал?', 'когда у меня запись?', 'как идёт ремонт?', or 'машина готова?'. This is read-only and returns every owned matching record grouped by registered car. Never ask for or invent an object id.",
 "parameters": {"type": "object", "properties": {"categories": {"type": "array",
   "items": {"type": "string", "enum": ["part_orders", "reservations", "live_sessions"]}, "minItems": 1, "uniqueItems": true,
   "description": "Every kind of existing status the customer asked to see. part_orders is parts/delivery, reservations is appointments, and live_sessions is work happening to the car."}},
  "required": ["categories"]}}}
""").asObject()
}

class StatusGroup {
    let orders = ArrayList<JsonObject>()
    let reservations = ArrayList<JsonObject>()
    let sessions = ArrayList<JsonObject>()

    StatusGroup(var vehicle: ?JsonObject) {}

    prop empty: Bool {
        get() { orders.isEmpty() && reservations.isEmpty() && sessions.isEmpty() }
    }
}

func upperVin(value: String): String {
    value.trimAscii().toAsciiUpper()
}

func vehicleKey(vehicle: JsonObject): String {
    match (vehicle.get("id")) {
        case Some(id: JsonInt) => "car:${id.getValue()}"
        case _ =>
            let vin = upperVin(jsonText(vehicle, "vin"))
            if (vin == "") { "unassigned" } else { "vin:${vin}" }
    }
}

func groupStatusByVehicle(snapshot: JsonObject, categories: Array<String>): ArrayList<StatusGroup> {
    let groups = HashMap<String, StatusGroup>()
    let order = ArrayList<String>()
    let byVin = HashMap<String, String>()
    let byId = HashMap<Int64, String>()
    let ensure = { key: String, vehicle: ?JsonObject =>
        match (groups.get(key)) {
            case Some(group) =>
                if (group.vehicle.isNone()) {
                    group.vehicle = vehicle
                }
                group
            case None =>
                let group = StatusGroup(vehicle)
                groups[key] = group
                order.add(key)
                group
        }
    }
    for (car in jsonObjects(snapshot.get("garage"))) {
        let key = vehicleKey(car)
        ensure(key, car)
        let vin = upperVin(jsonText(car, "vin"))
        if (vin != "") {
            byVin[vin] = key
        }
        if (let Some(id: JsonInt) <- car.get("id")) {
            byId[id.getValue()] = key
        }
    }
    let forVehicle = { vehicle: JsonObject =>
        let byCarId = match (vehicle.get("id")) {
            case Some(id: JsonInt) => byId.get(id.getValue())
            case _ => None<String>
        }
        ensure(byCarId ?? byVin.get(upperVin(jsonText(vehicle, "vin"))) ?? vehicleKey(vehicle), vehicle)
    }
    if (categories.contains("part_orders")) {
        for (entry in jsonObjects(snapshot.get("orders"))) {
            let vins = jsonStrings(entry.get("vehicle_vins")) |> map { v: String => upperVin(v) } |>
                filter { v: String => v != "" } |> collectArray
            if (vins.isEmpty()) {
                ensure("unassigned", None).orders.add(entry)
            }
            for (vin in vins) {
                forVehicle(jsonOf([("vin", JsonString(vin))])).orders.add(entry)
            }
        }
    }
    if (categories.contains("reservations")) {
        for (visit in jsonObjects(snapshot.get("visits"))) {
            forVehicle(jsonOf([("vin", JsonString(jsonText(visit, "client_car_vin"))),
                ("make", visit.get("client_car_make") ?? JsonNull()), ("model", visit.get("client_car_model") ?? JsonNull()),
                ("year", visit.get("client_car_year") ?? JsonNull()),
                ("license_plate", visit.get("client_car_license_plate") ?? JsonNull())])).reservations.add(visit)
        }
    }
    if (categories.contains("live_sessions")) {
        for (session in jsonObjects(snapshot.get("sessions"))) {
            forVehicle(((session.get("vehicle") ?? JsonObject()) as JsonObject) ?? JsonObject()).sessions.add(session)
        }
    }
    order |> map { key: String => groups[key] } |> collectArrayList
}

func statusLabelRu(value: String): String {
    STATUS_LABELS.get(value) ?? (if (value == "") { "неизвестен" } else { value })
}

func shopDate(value: ?JsonValue, withTime!: Bool = false): ?String {
    let raw = match (value) {
        case Some(text: JsonString) => text.getValue()
        case _ => return None
    }
    let millis = timestamp(raw)
    if (millis == Int64.Max) {
        return None
    }
    let local = DateTime.ofEpoch(second: millis / 1000, nanosecond: 0).inTimeZone(TimeZone.load(businessTimeZone()))
    let date = "${pad2(Int64(local.dayOfMonth))}.${pad2(Int64(local.month.toInteger()))}.${local.year}"
    if (withTime) { "${date}, ${pad2(Int64(local.hour))}:${pad2(Int64(local.minute))}" } else { date }
}

func pad2(value: Int64): String {
    if (value < 10) { "0${value}" } else { "${value}" }
}

func moneyRu(value: ?JsonValue): ?String {
    let amount = match (value) {
        case Some(found: JsonInt) => Float64(found.getValue())
        case Some(found: JsonFloat) => found.getValue()
        case _ => return None
    }
    let whole = Int64(amount)
    let cents = Int64((amount - Float64(whole)) * 100.0 + 0.5)
    let fraction = if (cents == 0) { "" } else if (cents % 10 == 0) { ",${cents / 10}" } else { ",${pad2(cents)}" }
    "${groupThousands(whole)}${fraction} ₸"
}

func vehicleLabel(vehicle: ?JsonObject, index: Int64): String {
    let found = vehicle ?? return "Без привязки к автомобилю"
    let model = ["year", "make", "model"] |> map { key: String => jsonScalar(found.get(key)) } |>
        filter { part: String => part != "" } |> collectArray
    let vin = upperVin(jsonText(found, "vin"))
    let details = ArrayList<String>([if (model.isEmpty()) { "Автомобиль" } else { String.join(model, delimiter: " ") }])
    let plate = jsonText(found, "license_plate").trimAscii()
    if (plate != "") {
        details.add(plate)
    }
    if (vin != "") {
        details.add("VIN …${vin[vin.size - min(VIN_TAIL, vin.size)..]}")
    }
    "Автомобиль ${index + 1}: ${String.join(details.toArray(), delimiter: " · ")}"
}

func orderStatusOf(entry: JsonObject): String {
    let statuses = jsonObjects(entry.get("items")) |> map { item: JsonObject => jsonText(item, "status") } |> collectArray
    if (statuses.isEmpty()) {
        return "pending"
    }
    var lowest = ORDER_RANK.size
    for (status in statuses) {
        lowest = min(lowest, (0..ORDER_RANK.size |> filter { i: Int64 => ORDER_RANK[i] == status } |> first) ?? 0)
    }
    ORDER_RANK[lowest]
}

func orderLines(entry: JsonObject): String {
    let lines = ArrayList<String>(["Заказ №${jsonScalar(entry.get("id"))} — ${statusLabelRu(orderStatusOf(entry))}"])
    shopDate(entry.get("purchase_date"), withTime: true).map { date: String => lines.add("Оформлен: ${date}") }
    moneyRu(entry.get("total")).map { total: String => lines.add("Сумма: ${total}") }
    for (item in jsonObjects(entry.get("items"))) {
        let timing = if (let Some(arrival) <- shopDate(item.get("arrival_date"))) { arrival } else {
            shopDate(item.get("delivery_date"))
        }
        lines.add("• ${jsonText(item, "name")} × ${jsonScalar(item.get("quantity"))} — ${statusLabelRu(jsonText(item, "status"))}" +
            (timing.map { t: String => ", дата поступления ${t}" } ?? "") +
            (if (jsonTruthy(item.get("paid"))) { ", оплачено" } else { ", не оплачено" }))
    }
    String.join(lines.toArray(), delimiter: "\n")
}

func workName(work: JsonObject): String {
    let name = jsonText(work, "name")
    if (name != "") { name } else if (jsonText(work, "service_type") != "") { jsonText(work, "service_type") } else {
        jsonText(work, "description")
    }
}

func reservationLines(visit: JsonObject): String {
    let lines = ArrayList<String>(["Запись №${jsonScalar(visit.get("id"))} — ${statusLabelRu(jsonText(visit, "status"))}"])
    if (let Some(date) <- shopDate(visit.get("date"))) {
        let time = [jsonText(visit, "start_time"), jsonText(visit, "end_time")] |> filter { t: String => t != "" } |> collectArray
        lines.add("Дата: ${date}${if (time.isEmpty()) { "" } else { ", ${String.join(time, delimiter: "–")}" }}")
    }
    for (work in jsonObjects(visit.get("works"))) {
        let cost = if (jsonText(work, "cost_status") == "pending") { None<String> } else { moneyRu(work.get("cost")) }
        lines.add("• ${workName(work)} — ${statusLabelRu(jsonText(work, "status"))}" + (cost.map { c: String => ", ${c}" } ??
            ", цена уточняется"))
    }
    let paid = match (visit.get("amount_paid")) {
        case Some(found: JsonInt) => Float64(found.getValue())
        case Some(found: JsonFloat) => found.getValue()
        case _ => 0.0
    }
    if (paid > 0.0) {
        moneyRu(visit.get("amount_paid")).map { amount: String => lines.add("Оплачено: ${amount}") }
    }
    String.join(lines.toArray(), delimiter: "\n")
}

func liveSessionLines(session: JsonObject): String {
    let lines = ArrayList<String>(["Ремонт №${jsonScalar(session.get("id"))} — ${statusLabelRu(jsonText(session, "status"))}"])
    shopDate(session.get("created_at"), withTime: true).map { t: String => lines.add("Начат: ${t}") }
    shopDate(session.get("updated_at"), withTime: true).map { t: String => lines.add("Последнее обновление: ${t}") }
    shopDate(session.get("ended_at"), withTime: true).map { t: String => lines.add("Завершён: ${t}") }
    if (let Some(process: JsonObject) <- session.get("process")) {
        lines.add("Готово работ: ${jsonScalar(process.get("completed"))} из ${jsonScalar(process.get("total"))}")
    }
    if (jsonText(session, "next_step") != "") {
        lines.add("Следующий шаг: ${jsonText(session, "next_step")}")
    }
    for (work in jsonObjects(session.get("works"))) {
        let stage = match (jsonText(work, "stage")) {
            case "current" => "делают сейчас"
            case "next" => "следующая"
            case "done" => "готово"
            case _ => statusLabelRu(jsonText(work, "status"))
        }
        let cost = if (jsonText(work, "cost_status") == "pending") { None<String> } else { moneyRu(work.get("cost")) }
        lines.add("• ${workName(work)} — ${stage}" + (cost.map { c: String => ", ${c}" } ?? ", цена уточняется"))
        for (part in jsonObjects(work.get("parts"))) {
            lines.add("  Деталь: ${jsonText(part, "name")} × ${jsonScalar(part.get("quantity"))} — " +
                statusLabelRu(jsonText(part, "status")))
        }
    }
    for (part in jsonObjects(session.get("unassigned_parts"))) {
        lines.add("• Деталь без назначенной работы: ${jsonText(part, "name")} × ${jsonScalar(part.get("quantity"))} — " +
            statusLabelRu(jsonText(part, "status")))
    }
    if (let Some(totals: JsonObject) <- session.get("totals")) {
        if (let Some(total) <- moneyRu(totals.get("total"))) {
            let pending = (totals.get("pending_lines").flatMap { v: JsonValue => (v as JsonInt)?.getValue() } ?? 0) > 0
            lines.add("Итого: ${total}${if (pending) { " (есть суммы на уточнении)" } else { "" }}")
        }
    }
    let activity = jsonObjects(session.get("activity"))
    if (!activity.isEmpty()) {
        lines.add("Последние события:")
        for (event in activity.toArray()[max(0, activity.size - RECENT_ACTIVITY)..]) {
            lines.add("• ${jsonText(event, "label")}" + (shopDate(event.get("created_at"), withTime: true).map { t: String =>
                " — ${t}" } ?? ""))
        }
    }
    String.join(lines.toArray(), delimiter: "\n")
}

public func formatCustomerStatus(snapshot: JsonObject, categories: Array<String>): String {
    let groups = groupStatusByVehicle(snapshot, categories)
    if (groups |> all { group: StatusGroup => group.empty }) {
        let nouns = ArrayList<String>()
        if (categories.contains("part_orders")) {
            nouns.add("заказов на запчасти")
        }
        if (categories.contains("reservations")) {
            nouns.add("записей")
        }
        if (categories.contains("live_sessions")) {
            nouns.add("ремонтов в сервисе")
        }
        return "Пока не нашёл у вас ${String.join(nouns.toArray(), delimiter: ", ")}."
    }
    let rendered = ArrayList<String>()
    for (i in 0..groups.size) {
        let group = groups[i]
        let sections = ArrayList<String>([vehicleLabel(group.vehicle, i)])
        if (categories.contains("part_orders")) {
            sections.add(if (group.orders.isEmpty()) { "Заказов на запчасти нет." } else {
                "Заказы на запчасти:\n" + String.join(group.orders |> map { o: JsonObject => orderLines(o) } |> collectArray,
                    delimiter: "\n\n")
            })
        }
        if (categories.contains("reservations")) {
            sections.add(if (group.reservations.isEmpty()) { "Записей в сервис нет." } else {
                "Записи в сервис:\n" + String.join(group.reservations |> map { v: JsonObject => reservationLines(v) } |>
                    collectArray, delimiter: "\n\n")
            })
        }
        if (categories.contains("live_sessions")) {
            sections.add(if (group.sessions.isEmpty()) { "Активного или завершённого ремонта нет." } else {
                "Ремонт в сервисе:\n" + String.join(group.sessions |> map { s: JsonObject => liveSessionLines(s) } |>
                    collectArray, delimiter: "\n\n")
            })
        }
        rendered.add(String.join(sections.toArray(), delimiter: "\n\n"))
    }
    String.join(rendered.toArray(), delimiter: GROUP_DIVIDER)
}
