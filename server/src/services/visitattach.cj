package carmax_server.services

import std.collection.*
import std.convert.*
import std.regex.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

const ASTANA_CITY = "Астана"
let VISIT_ATTACH_TAG = Regex("\\[SYSTEM_META:\\s*visit_attach=\"([0-9]+):([0-9]+):([0-9]+)\"\\]")
let GENITIVE_MONTHS = ["января", "февраля", "марта", "апреля", "мая", "июня", "июля", "августа", "сентября", "октября", "ноября",
    "декабря"]
let VISIT_ATTACH_DECLINED = "Хорошо, оставляю деталь отдельным заказом — сообщу, когда она придёт."
let VISIT_ATTACH_REPLIES = HashMap<String, String>([
    ("attached", "Готово — деталь записана на этот визит, работа по её установке добавлена. Отдельно приезжать не нужно."),
    ("already_on_this_visit", "Эта деталь уже записана на тот же визит — всё в порядке, ничего делать не нужно."),
    ("already_on_another_visit", "Эта деталь уже привязана к другому вашему визиту — там её и поставим."),
    ("visit_closed", "Тот визит уже закрыт, так что привязать к нему деталь не получилось. Заказ остаётся в силе — напишите, " +
        "когда вам удобно приехать, и я запишу вас заново."),
    ("session_ended", "Работы по этому визиту уже завершены, поэтому добавить деталь в него не вышло. Заказ остаётся в силе — " +
        "скажите, когда вам удобно приехать."),
    ("no_longer_in_time", "Похоже, визит перенесли — деталь не успевает приехать к новой дате, так что оставляю её отдельным " +
        "заказом. Сообщу, когда она придёт."),
    ("order_empty", "Не получилось привязать заказ к визиту — в нём не оказалось позиций. Напишите мне, и я разберусь."),
    ("not_found", "Не получилось найти этот заказ, чтобы привязать его к визиту. Напишите мне, и я разберусь.")])

public class AttachableVisit {
    public AttachableVisit(public let reservationId: Int64, public let sessionId: ?Int64, public let date: String,
        public let startTime: String) {}
}

public class AttachItem {
    public AttachItem(public let name: String, public let arrivalDay: String, public let city: String) {}
}

public class VisitOffer {
    public VisitOffer(public let proposal: String, public let tag: String) {}
}

public func itemsReadyForVisit(visit: AttachableVisit, items: Array<AttachItem>, today: String): Bool {
    let visitDay = if (visit.sessionId.isSome()) { today } else { visit.date }
    !items.isEmpty() && visitDay != "" && (items |> all { item: AttachItem => item.arrivalDay != "" &&
        (if (item.city == ASTANA_CITY) { item.arrivalDay <= visitDay } else { item.arrivalDay < visitDay }) })
}

func russianDate(day: String): String {
    let parts = day.split("-")
    if (parts.size != 3) {
        return ""
    }
    match ((Int64.tryParse(parts[1]), Int64.tryParse(parts[2]))) {
        case (Some(month), Some(date)) where month >= 1 && month <= 12 => "${date} ${GENITIVE_MONTHS[month - 1]}"
        case _ => ""
    }
}

public func visitAttachProposal(visit: AttachableVisit, items: Array<AttachItem>): String {
    let availability = { item: AttachItem =>
        if (item.city == ASTANA_CITY) {
            "в Астане"
        } else if (russianDate(item.arrivalDay) != "") {
            "к ${russianDate(item.arrivalDay)}"
        } else {
            "к визиту"
        }
    }
    let name = { item: AttachItem => if (item.name.trimAscii() == "") { "Деталь" } else { item.name.trimAscii() } }
    let parts = if (items.size == 1) {
        "Деталь «${name(items[0])}» доступна ${availability(items[0])}."
    } else {
        let listed = String.join(items |> map { item: AttachItem => "«${name(item)}» — ${availability(item)}" } |> collectArray,
            delimiter: "; ")
        "Детали: ${listed}."
    }
    let when = if (visit.sessionId.isSome()) {
        "Автомобиль сейчас в сервисе."
    } else if (russianDate(visit.date) != "") {
        let time = visit.startTime.trimAscii()
        let at = if (time == "") { "" } else { " в ${time}" }
        "Визит записан на ${russianDate(visit.date)}${at}."
    } else {
        "Визит уже запланирован."
    }
    "${parts} ${when} Поставить ${if (items.size == 1) { "её" } else { "их" }} в тот же визит? Ответьте «да» или «нет»."
}

func visitOf(row: JsonObject, sessionId: ?Int64): AttachableVisit {
    AttachableVisit(integer(row, "id") ?? 0, sessionId, jsonText(row, "date"), jsonText(row, "time"))
}

public func findAttachableVisit(db: Db, userId: Int64, vins: Array<String>, today: String): ?AttachableVisit {
    let session = objectAt(db.json("select jsonb_build_object('session', s.id, 'id', r.id, 'date', to_char(r.date at time zone " +
        "$2, 'YYYY-MM-DD'), 'time', r.start_time, 'vin', upper(trim(r.client_car_vin)), 'open', r.status in " +
        "${OPEN_VISIT_STATUSES})::text from live_sessions s join reservations r on r.id = s.reservation_id where s.user_id = " +
        "$1::int and s.status = 'active' order by s.created_at desc, s.id desc limit 1", [userId.toString(), businessTimeZone()]))
    if (let Some(sessionId) <- integer(session, "session") && jsonTruthy(session.get("open")) &&
        (vins.isEmpty() || jsonText(session, "vin") == "" || vins.contains(jsonText(session, "vin")))) {
        return visitOf(session, sessionId)
    }
    let open = jsonObjects(db.json("select coalesce(jsonb_agg(jsonb_build_object('id', id, 'date', to_char(date at time zone $2, " +
        "'YYYY-MM-DD'), 'time', start_time, 'vin', upper(trim(client_car_vin))) order by date, id), '[]')::text from " +
        "reservations where client_id = $1::int and status in ${OPEN_VISIT_STATUSES} and (date at time zone $2)::date >= " +
        "$3::date - 1", [userId.toString(), businessTimeZone(), today]))
    if (open.isEmpty()) {
        return None
    }
    if (!vins.isEmpty()) {
        if (let Some(matched) <- (open |> filter { row: JsonObject => vins.contains(jsonText(row, "vin")) } |> first)) {
            return visitOf(matched, None)
        }
        if (open |> any { row: JsonObject => jsonText(row, "vin") != "" }) {
            return None
        }
    }
    if (open.size != 1 || db.query("select count(*)::text from cars where user_id = $1::int", [userId.toString()])[0] != Some("1")) {
        return None
    }
    visitOf(open[0], None)
}

func orderAttachItems(db: Db, orderId: Int64): ArrayList<JsonObject> {
    jsonObjects(db.json("select coalesce(jsonb_agg(jsonb_build_object('id', id, 'partId', part_id, 'name', name, 'article', " +
        "article, 'quantity', quantity, 'price', price, 'arrival', to_char(coalesce(arrival_date, delivery_date) at time zone $2, " +
        "'YYYY-MM-DD'), 'arrivalAt', coalesce(arrival_date, delivery_date), 'label', coalesce(delivery_label, ''), 'status', " +
        "status, 'vin', upper(trim(coalesce(vin, '')))) order by id), '[]')::text from part_order_items where part_order_id = $1::int",
        [orderId.toString(), businessTimeZone()]))
}

func attachItemOf(row: JsonObject): AttachItem {
    AttachItem(jsonText(row, "name"), jsonText(row, "arrival"), cityFromPlace(jsonText(row, "label")))
}

public func offerVisitAttachment(db: Db, userId: Int64, orderId: Int64): ?VisitOffer {
    try {
        let rows = orderAttachItems(db, orderId)
        let vins = HashSet<String>(rows |> map { row: JsonObject => jsonText(row, "vin") } |> filter { vin: String => vin != "" } |>
            collectArray).toArray()
        let today = describeBusinessNow().date
        let visit = findAttachableVisit(db, userId, vins, today) ?? return None
        let items = rows |> map { row: JsonObject => attachItemOf(row) } |> collectArray
        if (!itemsReadyForVisit(visit, items, today)) {
            return None
        }
        VisitOffer(visitAttachProposal(visit, items), "[SYSTEM_META: visit_attach=\"${orderId}:${visit.reservationId}:" +
            "${visit.sessionId ?? 0}\"]")
    } catch (e: Exception) {
        eprintln("[VisitAttach] lookup skipped: ${e.message}")
        None
    }
}

public func attachOrderFromChat(db: Db, userId: Int64, orderId: Int64, reservationId: Int64, sessionId: ?Int64): String {
    db.transaction<String> {
        let reservation = objectAt(db.json("select jsonb_build_object('id', id, 'open', status in ${OPEN_VISIT_STATUSES}, 'date', " +
            "to_char(date at time zone $2, 'YYYY-MM-DD'), 'time', start_time)::text from reservations where id = $1::int for update",
            [reservationId.toString(), businessTimeZone()]))
        if (integer(reservation, "id").isNone()) {
            return "not_found"
        }
        if (!jsonTruthy(reservation.get("open"))) {
            return "visit_closed"
        }
        if (let Some(id) <- sessionId) {
            if (db.query("select id::text from live_sessions where id = $1::int and status = 'active' and reservation_id = $2::int",
                [id.toString(), reservationId.toString()]).isEmpty()) {
                return "session_ended"
            }
        }
        let rows = orderAttachItems(db, orderId)
        if (rows.isEmpty()) {
            return "order_empty"
        }
        if (!itemsReadyForVisit(visitOf(reservation, sessionId), rows |> map { row: JsonObject => attachItemOf(row) } |> collectArray,
            describeBusinessNow().date)) {
            return "no_longer_in_time"
        }
        let claimed = db.query("update part_orders set reservation_id = $3::int where id = $1::int and user_id = $2::int and " +
            "reservation_id is null returning coalesce(purchase_date::text, '')", [orderId.toString(), userId.toString(),
            reservationId.toString()])
        if (claimed.isEmpty()) {
            let existing = objectAt(db.json("select jsonb_build_object('user', user_id, 'reservation', reservation_id)::text from " +
                "part_orders where id = $1::int", [orderId.toString()]))
            if (integer(existing, "user") != Some(userId)) {
                return "not_found"
            }
            return if (integer(existing, "reservation") == Some(reservationId)) { "already_on_this_visit" } else {
                "already_on_another_visit"
            }
        }
        let pending = ArrayList<JsonObject>(rows)
        let (works, _) = derivePerPartWorks(rows |> map { row: JsonObject => jsonText(row, "name") } |> collectArray)
        var placed = 0
        for (work in works) {
            let index = match (((0..pending.size) |> filter { i: Int64 => jsonText(pending[i], "name").trimAscii() == work.partName } |>
                first)) {
                case Some(found) => found
                case None => continue
            }
            let item = pending.remove(at: index)
            let workId = jsonScalar(db.json("insert into reservation_repair_works (reservation_id, work_id, service_type, " +
                "description, cost, cost_status) values ($1::int, 'pending', $2, $3, 0, 'pending') returning id::text",
                [reservationId.toString(), work.serviceType, "Установка: ${jsonText(item, "name")}"]))
            db.query("update reservation_repair_works set work_id = id::text where id = $1::int", [workId])
            let status = if (jsonText(item, "status") == "shipped") { "ordered" } else { jsonText(item, "status") }
            db.query("insert into reservation_repair_items (reservation_repair_work_id, part_order_item_id, item_id, name, " +
                "part_number, quantity, unit_price, total_price, price_status, purchase_date, arrival_date, status) values " +
                "($1::int, $2::int, $3, $4, $5, $6::int, $7::numeric, $7::numeric * $6::int, case when $7::numeric > 0 then case " +
                "when $10 = 'installed' then 'final' else 'estimated' end else 'pending' end, nullif($8, '')::timestamptz, " +
                "nullif($9, '')::timestamptz, $10)", [workId, jsonScalar(item.get("id")), jsonText(item, "partId"),
                jsonText(item, "name"), jsonText(item, "article"), jsonScalar(item.get("quantity")), jsonScalar(item.get("price")),
                claimed[0] ?? "", jsonText(item, "arrivalAt"), status])
            placed++
        }
        if (placed != rows.size) {
            throw IllegalStateException("derived ${placed} work(s) for ${rows.size} order line(s)")
        }
        if (let Some(id) <- sessionId) {
            appendSessionEvent(db, id, "admin", "part_order_attached", jsonOf([("orderId", JsonInt(orderId)),
                ("itemCount", JsonInt(rows.size))]), externalEventId: "part-order:attached:${id}:${orderId}")
        }
        "attached"
    }
}

public func settleVisitAttachReply(db: Db, events: ?Events, userId: ?Int64, lastAssistant: String, text: String): ?String {
    let found = VISIT_ATTACH_TAG.find(lastAssistant) ?? return None
    let answer = readYesNoReply(text) ?? return None
    if (answer == "declined") {
        return VISIT_ATTACH_DECLINED
    }
    let user = userId ?? return VISIT_ATTACH_REPLIES["not_found"]
    let whole = found.matchString()
    let ids = whole[(whole.indexOf("\"") ?? 0) + 1..(whole.lastIndexOf("\"") ?? whole.size)].split(":") |>
        map { id: String => Int64.parse(id) } |> collectArray
    let (orderId, reservationId, session) = (ids[0], ids[1], ids[2])
    let status = try {
        attachOrderFromChat(db, user, orderId, reservationId, if (session > 0) { session } else { None })
    } catch (e: Exception) {
        eprintln("[VisitAttach] settlement failed: ${e.message}")
        return None
    }
    if (status == "attached") {
        if (let Some(stream) <- events) {
            stream.publish("order.updated", orderId)
            stream.publish("booking.updated", reservationId)
            if (session > 0) {
                stream.publish("session.updated", session)
            }
        }
    }
    VISIT_ATTACH_REPLIES.get(status) ?? VISIT_ATTACH_REPLIES["not_found"]
}
