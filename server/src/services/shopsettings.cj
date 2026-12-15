package carmax_server.services

import std.collection.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.integrations.*
import carmax_server.storage.*
import carmax_server.util.*

class SettingField {
    SettingField(let name: String, let column: String, let kind: String, let label!: String = "", let max!: Int64 = 0) {}
}

let SHOP_SETTING_FIELDS = [SettingField("ownerNotifyPhone", "owner_notify_phone", "phone"),
    SettingField("ownerNotifyEmail", "owner_notify_email", "email"),
    SettingField("smsWithMessenger", "sms_with_messenger", "flag"),
    SettingField("contactPartsPhone", "contact_parts_phone", "phone", label: "«Подбор запчастей»"),
    SettingField("contactAppPhone", "contact_app_phone", "phone", label: "«Помощь по приложению»"),
    SettingField("contactEmail", "contact_email", "email"),
    SettingField("workHours", "work_hours", "text", label: "Часы работы", max: 80),
    SettingField("instagramHandle", "instagram_handle", "instagram"),
    SettingField("shopAddress", "shop_address", "text", label: "Адрес", max: 160)]
const MAX_SETTINGS_EMAIL = 254
const MAX_INSTAGRAM = 30
const MIN_E164_DIGITS = 8
const MAX_E164_DIGITS = 15

public let DEFAULT_WORK_HOURS = "Пн–Пт: 9:00–18:00"
public let DEFAULT_INSTAGRAM = "lim_auto_service"
let DEFAULT_PHONES = [("parts", "Подбор запчастей", "+77013005755", "contactPartsPhone"),
    ("app", "Помощь по приложению", "+77715286005", "contactAppPhone")]

public class ShopSettings {
    public var ownerNotifyPhone = ""
    public var ownerNotifyEmail = ""
    public var smsWithMessenger = false
    public var contactPartsPhone = ""
    public var contactAppPhone = ""
    public var contactEmail = ""
    public var workHours = ""
    public var instagramHandle = ""
    public var shopAddress = ""
    public var updatedAt = ""
    public var updatedBy = ""

    public func value(name: String): String {
        match (name) {
            case "ownerNotifyPhone" => ownerNotifyPhone
            case "ownerNotifyEmail" => ownerNotifyEmail
            case "contactPartsPhone" => contactPartsPhone
            case "contactAppPhone" => contactAppPhone
            case "contactEmail" => contactEmail
            case "workHours" => workHours
            case "instagramHandle" => instagramHandle
            case "shopAddress" => shopAddress
            case _ => ""
        }
    }

    public func toJson(): JsonObject {
        let json = JsonObject()
        for (field in SHOP_SETTING_FIELDS) {
            if (field.kind == "flag") {
                json.put(field.name, JsonBool(smsWithMessenger))
            } else {
                json.put(field.name, optionalText(value(field.name)))
            }
        }
        json.put("updatedAt", optionalText(updatedAt))
        json.put("updatedBy", optionalText(updatedBy))
        json
    }
}

func optionalText(value: String): JsonValue {
    if (value == "") { JsonNull() } else { JsonString(value) }
}

func shopSettingsFrom(row: JsonObject): ShopSettings {
    let settings = ShopSettings()
    settings.ownerNotifyPhone = jsonText(row, "owner_notify_phone")
    settings.ownerNotifyEmail = jsonText(row, "owner_notify_email")
    settings.smsWithMessenger = jsonTruthy(row.get("sms_with_messenger"))
    settings.contactPartsPhone = jsonText(row, "contact_parts_phone")
    settings.contactAppPhone = jsonText(row, "contact_app_phone")
    settings.contactEmail = jsonText(row, "contact_email")
    settings.workHours = jsonText(row, "work_hours")
    settings.instagramHandle = jsonText(row, "instagram_handle")
    settings.shopAddress = jsonText(row, "shop_address")
    settings.updatedAt = jsonText(row, "updated_at")
    settings.updatedBy = jsonText(row, "updated_by")
    settings
}

public func readShopSettings(db: Db): ShopSettings {
    match (db.json("select to_jsonb(s)::text from shop_settings s where id = 1", [])) {
        case row: JsonObject => shopSettingsFrom(row)
        case _ => ShopSettings()
    }
}

public func getShopSettings(db: Db): ShopSettings {
    try {
        readShopSettings(db)
    } catch (e: Exception) {
        println("[ShopSettings] read failed, using defaults (${e.message})")
        ShopSettings()
    }
}

func isEmail(value: String): Bool {
    let at = value.lastIndexOf("@") ?? return false
    let domain = value[at + 1..]
    value.size <= MAX_SETTINGS_EMAIL && at > 0 && !value.contains(" ") && value[..at].indexOf("@").isNone() &&
        (domain.indexOf(".").map { dot: Int64 => dot > 0 && dot < domain.size - 1 } ?? false)
}

func isInstagramHandle(value: String): Bool {
    let runes = value.toRuneArray()
    runes.size >= 1 && runes.size <= MAX_INSTAGRAM &&
        (runes |> all { rune: Rune => rune.isAsciiLetter() || rune.isAsciiNumber() || rune == r'.' || rune == r'_' })
}

public func normalizeInstagramHandle(raw: String): String {
    var value = raw.trimAscii()
    for (scheme in ["https://", "http://"] where value.toAsciiLower().startsWith(scheme)) {
        value = value[scheme.size..]
    }
    for (host in ["www.instagram.com/", "instagram.com/"] where value.toAsciiLower().startsWith(host)) {
        value = value[host.size..]
    }
    for (stop in ["/", "?", "#"]) {
        if (let Some(at) <- value.indexOf(stop)) {
            value = value[..at]
        }
    }
    if (value.startsWith("@")) {
        value = value[1..]
    }
    if (isInstagramHandle(value)) { value } else { "" }
}

func parseSettingField(field: SettingField, value: JsonValue): JsonValue {
    if (field.kind == "flag") {
        return match (value) {
            case flag: JsonBool => flag
            case _ => throw workspaceError(400, "invalid_flag", "Неверное значение переключателя.")
        }
    }
    let raw = match (value) {
        case text: JsonString => text.getValue().trimAscii()
        case _: JsonNull => ""
        case other => other.toString().trimAscii()
    }
    if (raw == "") {
        return JsonNull()
    }
    match (field.kind) {
        case "phone" =>
            let e164 = normalizePhone(raw) ?? throw workspaceError(400, "invalid_phone",
                "Номер ${if (field.label == "") { "" } else { "${field.label} " }}не распознан. Укажите номер полностью, например " +
                "+7 777 123 45 67.")
            JsonString(e164)
        case "email" =>
            if (!isEmail(raw)) {
                throw workspaceError(400, "invalid_email", "E-mail не распознан. Укажите адрес вида name@example.kz.")
            }
            JsonString(raw)
        case "instagram" =>
            let handle = normalizeInstagramHandle(raw)
            if (handle == "") {
                throw workspaceError(400, "invalid_instagram", "Instagram не распознан. Укажите имя аккаунта: латиница, цифры, " +
                    "точка и подчёркивание, до 30 символов.")
            }
            JsonString(handle)
        case _ =>
            if (raw.toRuneArray().size > field.max) {
                throw workspaceError(400, "too_long", "${field.label}: не длиннее ${field.max} символов.")
            }
            JsonString(raw)
    }
}

public func parseShopSettingsPatch(body: JsonObject): JsonObject {
    let patch = JsonObject()
    for (field in SHOP_SETTING_FIELDS) {
        if (let Some(value) <- body.get(field.name)) {
            patch.put(field.name, parseSettingField(field, value))
        }
    }
    if (patch.size() == 0) {
        throw workspaceError(400, "empty_patch", "Нет изменений для сохранения.")
    }
    patch
}

public func updateShopSettings(db: Db, patch: JsonObject, actor: String): ShopSettings {
    let columns = ArrayList<String>()
    let values = ArrayList<?String>([actor])
    for (field in SHOP_SETTING_FIELDS) {
        let value = patch.get(field.name) ?? continue
        values.add(match (value) {
            case _: JsonNull => None<String>
            case flag: JsonBool => flag.getValue().toString()
            case text => jsonScalar(text)
        })
        let cast = if (field.kind == "flag") { "::boolean" } else { "" }
        columns.add("${field.column} = $${values.size}${cast}")
    }
    db.query("insert into shop_settings (id) values (1) on conflict (id) do nothing", [])
    db.query("update shop_settings set updated_by = $1, updated_at = now()${if (columns.isEmpty()) { "" } else { ", " }}" +
        "${String.join(columns.toArray(), delimiter: ", ")} where id = 1", values.toArray())
    readShopSettings(db)
}

func displayPhone(e164: String): String {
    let digits = e164.toRuneArray()
    if (e164.startsWith("+7") && digits.size == 12 && (digits[2..] |> all { rune: Rune => rune.isAsciiNumber() })) {
        "+7 ${String(digits[2..5])} ${String(digits[5..8])} ${String(digits[8..])}"
    } else {
        e164
    }
}

func isE164(value: String): Bool {
    let digits = value.toRuneArray()
    value.startsWith("+") && digits.size >= MIN_E164_DIGITS + 1 && digits.size <= MAX_E164_DIGITS + 1 && digits[1] != r'0' &&
        (digits[1..] |> all { rune: Rune => rune.isAsciiNumber() })
}

func phoneContact(id: String, label: String, e164: String): JsonObject {
    let digits = e164[1..]
    jsonOf([("id", JsonString(id)), ("label", JsonString(label)), ("display", JsonString(displayPhone(e164))),
        ("whatsapp", JsonString("https://wa.me/${digits}")), ("tel", JsonString("tel:+${digits}"))])
}

public func resolveShopContacts(settings: ShopSettings): JsonObject {
    let phones = DEFAULT_PHONES |> map { entry: (String, String, String, String) =>
        let stored = settings.value(entry[3])
        (phoneContact(entry[0], entry[1], if (isE164(stored)) { stored } else { entry[2] }) as JsonValue).getOrThrow()
    } |> collectArrayList
    let handle = if (isInstagramHandle(settings.instagramHandle)) { settings.instagramHandle } else { DEFAULT_INSTAGRAM }
    let workHours = settings.workHours.trimAscii()
    let address = settings.shopAddress.trimAscii()
    jsonOf([("phones", JsonArray(phones)),
        ("instagram", jsonOf([("handle", JsonString(handle)), ("href", JsonString("https://instagram.com/${handle}"))])),
        ("email", if (isEmail(settings.contactEmail)) { JsonString(settings.contactEmail) } else { JsonNull() }),
        ("workHours", JsonString(if (workHours != "" && workHours.toRuneArray().size <= 80) { workHours } else {
            DEFAULT_WORK_HOURS })),
        ("address", if (address != "" && address.toRuneArray().size <= 160) { JsonString(address) } else { JsonNull() })])
}

public class ShopSettingsService {
    public ShopSettingsService(let db: Db, let auth: Auth) {}

    public func register(router: Router): Unit {
        router.get("/api/admin/workspace/settings", settings)
        router.patch("/api/admin/workspace/settings", update)
        router.get("/api/shop/contacts", contacts)
    }

    func payload(): JsonObject {
        let provider = try { smsProvider() } catch (_: Exception) { "" }
        jsonOf([("settings", readShopSettings(db).toJson()), ("sms", jsonOf([("provider", JsonString(provider)),
            ("configured", JsonBool(provider != "" && provider != "console")),
            ("notifications", JsonBool(smsNotificationsSupported()))])),
            ("adminLoginPhones", JsonArray(auth.adminLoginPhones() |> map { phone: String =>
                (JsonString(maskPhone(phone)) as JsonValue).getOrThrow() } |> collectArrayList))])
    }

    func settings(request: Request): Response {
        auth.requireAdmin(request)
        ok(payload())
    }

    func update(request: Request): Response {
        let session = auth.requireAdmin(request)
        let body = request.json()
        let patch = parseShopSettingsPatch(body)
        let audited = JsonObject()
        for ((name, value) in patch.getFields()) {
            audited.put(name, match (value) {
                case text: JsonString where name.endsWith("Phone") => JsonString(maskPhone(text.getValue()))
                case text: JsonString where name.endsWith("Email") => JsonString(maskEmail(text.getValue()))
                case other => other
            })
        }
        runAudited(db, AuditedMutation(adminActor(session), "settings.update", "shop_settings", jsonText(body, "submissionKey"),
            audited)) {
            updateShopSettings(db, patch, session.user.phone ?? "")
            ("1", jsonOf([("saved", JsonBool(true))]))
        }
        ok(payload())
    }

    func contacts(_: Request): Response {
        let response = ok(jsonOf([("contacts", resolveShopContacts(getShopSettings(db)))]))
        Response(response.status, response.body,
            headers: [("Cache-Control", "public, max-age=60, s-maxage=60, stale-while-revalidate=300")])
    }
}
