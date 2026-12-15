package carmax_server.services

import std.collection.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.util.*

func settingsError(body: String): String {
    try {
        parseShopSettingsPatch(JsonValue.fromStr(body).asObject())
        "ok"
    } catch (e: ApiError) {
        e.message
    }
}

@Test
class ShopSettingsTest {
    @TestCase
    func validatesEachField(): Unit {
        let patch = parseShopSettingsPatch(JsonValue.fromStr("{\"ownerNotifyPhone\": \"8 701 300 57 55\", " +
            "\"contactEmail\": \" shop@carmax.kz \", \"smsWithMessenger\": true, \"instagramHandle\": " +
            "\"https://www.instagram.com/lim_auto_service/?hl=ru\", \"workHours\": \"\", \"unknown\": 1}").asObject())
        @Expect(jsonText(patch, "ownerNotifyPhone"), "+77013005755")
        @Expect(jsonText(patch, "contactEmail"), "shop@carmax.kz")
        @Expect(jsonTruthy(patch.get("smsWithMessenger")), true)
        @Expect(jsonText(patch, "instagramHandle"), "lim_auto_service")
        @Expect(patch.get("workHours").map { value: JsonValue => value is JsonNull } ?? false, true)
        @Expect(patch.get("unknown").isNone(), true)
        @Expect(settingsError("{}"), "Нет изменений для сохранения.")
        @Expect(settingsError("{\"contactPartsPhone\": \"123\"}"),
            "Номер «Подбор запчастей» не распознан. Укажите номер полностью, например +7 777 123 45 67.")
        @Expect(settingsError("{\"contactEmail\": \"shop@carmax\"}"), "E-mail не распознан. Укажите адрес вида name@example.kz.")
        @Expect(settingsError("{\"smsWithMessenger\": \"yes\"}"), "Неверное значение переключателя.")
        @Expect(settingsError("{\"workHours\": \"${"x" * 81}\"}"), "Часы работы: не длиннее 80 символов.")
        @Expect(normalizeInstagramHandle("@carmax.kz"), "carmax.kz")
        @Expect(normalizeInstagramHandle("carmax kz"), "")
    }

    @TestCase
    func laysStoredContactsOverTheDefaults(): Unit {
        let defaults = resolveShopContacts(ShopSettings())
        let phones = jsonObjects(defaults.get("phones"))
        @Expect(jsonText(phones[0], "display"), "+7 701 300 5755")
        @Expect(jsonText(phones[1], "whatsapp"), "https://wa.me/77715286005")
        @Expect(jsonText(defaults, "workHours"), DEFAULT_WORK_HOURS)
        @Expect(defaults.get("email").map { value: JsonValue => value is JsonNull } ?? false, true)
        let stored = ShopSettings()
        stored.contactPartsPhone = "+77001112233"
        stored.instagramHandle = "carmax.kz"
        stored.contactEmail = "shop@carmax.kz"
        stored.ownerNotifyPhone = "+77009998877"
        let resolved = resolveShopContacts(stored)
        let first = jsonObjects(resolved.get("phones"))[0]
        @Expect("${jsonText(first, "display")}|${jsonText(first, "tel")}", "+7 700 111 2233|tel:+77001112233")
        @Expect(jsonText(objectAt(resolved.get("instagram")), "href"), "https://instagram.com/carmax.kz")
        @Expect(jsonText(resolved, "email"), "shop@carmax.kz")
        @Expect(resolved.toString().contains("77009998877"), false)
    }

    @TestCase
    func savesSettingsAndTellsTheOwnerAboutAnOrder(): Unit {
        let db = plannerDb()
        @Expect(readShopSettings(db).smsWithMessenger, false)
        let saved = updateShopSettings(db, parseShopSettingsPatch(JsonValue.fromStr("{\"ownerNotifyPhone\": \"+77013005755\", " +
            "\"smsWithMessenger\": true}").asObject()), "+77010000000")
        @Expect("${saved.ownerNotifyPhone}|${saved.smsWithMessenger}|${saved.updatedBy}", "+77013005755|true|+77010000000")
        let cleared = updateShopSettings(db, parseShopSettingsPatch(JsonValue.fromStr("{\"ownerNotifyPhone\": null}").asObject()),
            "+77010000000")
        @Expect("${cleared.ownerNotifyPhone}|${cleared.smsWithMessenger}", "|true")
        let sent = ArrayList<String>()
        let send = { phone: String, body: String =>
            sent.add("${phone}|${body}")
            true
        }
        @Expect(notifyOwnerOfOrder(db, "512", send: send), "skipped")
        updateShopSettings(db, parseShopSettingsPatch(JsonValue.fromStr("{\"ownerNotifyPhone\": \"+77013005755\"}").asObject()),
            "+77010000000")
        let noon = DateTime.of(year: 2026, month: 12, dayOfMonth: 15, hour: 7, minute: 5, second: 0, timeZone: TimeZone.UTC)
        @Expect(notifyOwnerOfOrder(db, "512", at: noon, send: send), "sent")
        @Expect(sent.toArray(), ["+77013005755|в 12:05 был сделан заказ под номером 512"])
        @Expect(notifyOwnerOfOrder(db, "513", send: { _: String, _: String => false }), "not_delivered")
        db.close()
    }
}
