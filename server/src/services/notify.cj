package carmax_server.services

import std.collection.*
import std.convert.*
import std.time.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.integrations.*
import carmax_server.storage.*
import carmax_server.util.*

const NOTIFICATION_SUBJECT_MAX = 120
public let NOTIFICATION_CHANNELS = ["website", "messengers", "sms"]
public let NOTIFICATION_PREFERENCES_JSON = "jsonb_build_object('website', notify_website, 'messengers', notify_messengers, " +
    "'sms', notify_sms)"

public struct NotificationCopy {
    NotificationCopy(let title: String, let body: (String) -> String) {}
}

let PART_ORDER_COPY = HashMap<String, NotificationCopy>([
    ("ordered", NotificationCopy("Заказ передан поставщику", { part: String => "${part} — заказ размещён у поставщика." })),
    ("shipped", NotificationCopy("Запчасть в пути", { part: String => "${part} — заказ отправлен и едет к нам." })),
    ("received", NotificationCopy("Запчасть на складе", { part: String => "${part} — заказ пришёл в сервис и ждёт установки." })),
    ("installed", NotificationCopy("Запчасть установлена", { part: String => "${part} — установлена на ваш автомобиль." })),
    ("price_changed", NotificationCopy("Цена детали изменена", { part: String => "${part} — цена скорректирована." }))])
let RESERVATION_COPY = HashMap<String, NotificationCopy>([
    ("in-progress", NotificationCopy("Автомобиль принят в работу", { car: String => "${car} — мы начали работы по вашей записи." })),
    ("completed", NotificationCopy("Работы по записи завершены", { car: String => "${car} — все работы по записи закрыты." })),
    ("cancelled", NotificationCopy("Запись отменена",
        { car: String => "${car} — запись отменена. Свяжитесь с нами, чтобы перенести её." }))])
let LIVE_SESSION_COPY = HashMap<String, NotificationCopy>([
    ("active", NotificationCopy("Визит начался", { car: String => "${car} — автомобиль в боксе, работы начаты." })),
    ("ended", NotificationCopy("Автомобиль готов к выдаче", { car: String => "${car} — визит завершён, можно забирать автомобиль." }))])

public struct CustomerNotification {
    public CustomerNotification(public let entityType: String, public let entityId: Int64, public let status: String,
        public let title: String, public let body: String, public let tab: String) {}

    public prop dedupeKey: String {
        get() { "${entityType}:${entityId}:${status}" }
    }
}

func notificationSubject(raw: String, fallback: String): String {
    let text = normalizeName(raw)
    if (text == "") {
        return fallback
    }
    let runes = text.toRuneArray()
    if (runes.size > NOTIFICATION_SUBJECT_MAX) { "${String(runes[0..NOTIFICATION_SUBJECT_MAX - 1])}…" } else { text }
}

public func buildNotification(entityType: String, entityId: Int64, status: String, subject: String): ?CustomerNotification {
    let (copies, tab, fallback) = match (entityType) {
        case "part_order" => (PART_ORDER_COPY, "orders", "Заказ запчастей")
        case "reservation" => (RESERVATION_COPY, "visits", "Ваш автомобиль")
        case "live_session" => (LIVE_SESSION_COPY, "sessions", "Ваш автомобиль")
        case _ => return None
    }
    if (entityId <= 0) {
        return None
    }
    let normalized = status.trimAscii().toAsciiLower()
    let copy = copies.get(normalized) ?? return None
    CustomerNotification(entityType, entityId, normalized, copy.title, copy.body(notificationSubject(subject, fallback)), tab)
}

public func partsSubject(names: Array<String>): String {
    let present = names |> filter { name: String => name != "" } |> collectArray
    if (present.isEmpty()) {
        return ""
    }
    let rest = present.size - 1
    if (rest == 0) { present[0] } else { "${present[0]} и ещё ${rest} ${if (rest == 1) { "позиция" } else { "позиции" }}" }
}

public func telegramNoticeText(message: CustomerNotification): String {
    match ((message.entityType, message.status)) {
        case ("repair_work", _) => "${message.title}\n${message.body}"
        case ("live_session", "ended") => message.body
        case _ => "${message.title}\n\n${message.body}"
    }
}

public func notifyCustomer(db: Db, events: Events, userId: Int64, message: CustomerNotification): Bool {
    let account = objectAt(db.json("select jsonb_build_object('phone', case when is_verified then phone end, 'email', case " +
        "when email_verified then email end, 'channels', ${NOTIFICATION_PREFERENCES_JSON})::text from users where id = $1::int",
        [userId.toString()]))
    let channels = objectAt(account.get("channels"))
    let wants = { channel: String => !(channels.get(channel).map { value: JsonValue =>
        value is JsonBool && !value.asBool().getValue() } ?? false) }
    if (wants("website")) {
        let inserted = db.query("insert into notifications (user_id, entity_type, entity_id, status, title, body, tab, " +
            "dedupe_key) values ($1::int, $2, $3::int, $4, $5, $6, $7, $8) on conflict (dedupe_key) do nothing returning id::text",
            [userId.toString(), message.entityType, message.entityId.toString(), message.status, message.title, message.body,
                message.tab, message.dedupeKey])
        if (inserted.isEmpty()) {
            return false
        }
        events.publish("notification.created", userId)
    }
    let telegramChat = telegramBotId().flatMap { _: Int64 => telegramChatOf(db, userId) }
    let phone = if (wants("sms")) { jsonText(account, "phone") } else { "" }
    let email = if (wants("sms")) { jsonText(account, "email") } else { "" }
    let messenger = wants("messengers")
    let smsWithMessenger = telegramChat.isSome() && phone != "" && getShopSettings(db).smsWithMessenger
    spawn {
        try {
            if (let Some(chatId) <- telegramChat) {
                if (messenger) {
                    TelegramApi(db).call("sendMessage", jsonOf([("chat_id", JsonInt(chatId)),
                        ("text", JsonString(telegramNoticeText(message)))]))
                }
                if (smsWithMessenger) {
                    sendNotificationSms(phone, "${message.title}. ${message.body}")
                }
            } else if (phone != "") {
                sendNotificationSms(phone, "${message.title}. ${message.body}")
            } else if (email != "") {
                sendNotificationEmail(email, message.title, message.body)
            }
        } catch (e: Exception) {
            eprintln("[Notifications] delivery failed for ${message.dedupeKey}: ${e.message}")
        }
    }
    true
}

public func buildOwnerOrderSms(orderNumber: String, at!: DateTime = DateTime.now()): String {
    let local = at.inTimeZone(TimeZone.load(businessTimeZone()))
    "в ${local.hour.toString().padStart(2, padding: "0")}:${local.minute.toString().padStart(2, padding: "0")} был сделан заказ под номером " +
        orderNumber
}

public func notifyOwnerOfOrder(db: Db, orderNumber: String, at!: DateTime = DateTime.now(),
    send!: (String, String) -> Bool = { phone: String, body: String => sendNotificationSms(phone, body) }): String {
    try {
        if (orderNumber == "") {
            return "skipped"
        }
        let phone = getShopSettings(db).ownerNotifyPhone
        if (phone == "") {
            return "skipped"
        }
        if (send(phone, buildOwnerOrderSms(orderNumber, at: at))) { "sent" } else { "not_delivered" }
    } catch (e: Exception) {
        eprintln("[Notifications] owner order sms failed (${e.message})")
        "failed"
    }
}

public func announceOrderToOwner(db: Db, orderId: Int64): Unit {
    let phone = getShopSettings(db).ownerNotifyPhone
    if (phone == "") {
        return
    }
    let body = buildOwnerOrderSms(orderId.toString())
    spawn {
        try {
            sendNotificationSms(phone, body)
            ()
        } catch (e: Exception) {
            eprintln("[Notifications] owner order sms failed (${e.message})")
        }
    }
}

public func notifyPartOrderStatus(db: Db, events: Events, orderId: Int64, status: String): Bool {
    let row = db.json("select jsonb_build_object('user', o.user_id, 'names', coalesce((select jsonb_agg(i.name order by i.id) " +
        "from part_order_items i where i.part_order_id = o.id), '[]'))::text from part_orders o where o.id = $1::int",
        [orderId.toString()])
    let found = objectAt(row)
    let userId = integer(found, "user") ?? return false
    let message = buildNotification("part_order", orderId, status, partsSubject(jsonStrings(found.get("names") ?? JsonArray()))) ??
        return false
    notifyCustomer(db, events, userId, message)
}
