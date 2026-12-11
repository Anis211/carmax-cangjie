package carmax_server.services

import std.collection.*
import std.convert.*
import std.env.*
import std.fs.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.http.*
import carmax_server.integrations.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

const TEST_TELEGRAM_USER = 777000111
const TEST_BOT_TOKEN = "123456:abcdefghijklmnopqrstuvwxyz"
const TEST_WEBHOOK_SECRET = "secret-secret-secret"

class TelegramCalls {
    let sent = ArrayList<(String, JsonObject)>()
    var nextMessageId = 500

    func send(url: String, body: String): WebReply {
        let method = url[url.lastIndexOf("/").getOrThrow() + 1..]
        let payload = JsonValue.fromStr(body).asObject()
        sent.add((method, payload))
        nextMessageId++
        let result = if (method == "sendMessage" || method == "editMessageText") {
            "{\"message_id\": ${nextMessageId}, \"date\": 1, \"chat\": {\"id\": ${jsonScalar(payload.get("chat_id"))}, " +
                "\"type\": \"private\"}, \"text\": \"ok\"}"
        } else {
            "true"
        }
        WebReply(200, "{\"ok\": true, \"result\": ${result}}")
    }

    func of(method: String): Array<JsonObject> {
        sent.toArray() |> filter { call: (String, JsonObject) => call[0] == method } |> map { call: (String, JsonObject) =>
            call[1] } |> collectArray
    }
}

func telegramUpdate(updateId: Int64, fields: String): JsonObject {
    JsonValue.fromStr("{\"update_id\": ${updateId}, ${fields}}").asObject()
}

func privateMessage(text: String): String {
    "\"message\": {\"message_id\": 10, \"date\": 1, \"from\": {\"id\": ${TEST_TELEGRAM_USER}, \"is_bot\": false, " +
        "\"first_name\": \"Ерлан\"}, \"chat\": {\"id\": ${TEST_TELEGRAM_USER}, \"type\": \"private\"}, ${text}}"
}

func telegramBotFor(db: Db, calls: TelegramCalls, reply!: String = "Готово"): TelegramBot {
    setVariable("TELEGRAM_BOT_TOKEN", TEST_BOT_TOKEN)
    setVariable("TELEGRAM_WEBHOOK_SECRET", TEST_WEBHOOK_SECRET)
    let transport = { _: String, _: String, _: Array<(String, String)>, _: Duration =>
        WebReply(200, "{\"choices\": [{\"message\": {\"role\": \"assistant\", \"content\": \"${reply}\"}, " +
            "\"finish_reason\": \"stop\"}]}")
    }
    let target = ChatTarget("openai", "https://api.example/v1", "gpt-4.1", "sk-test")
    let maxibot = Maxibot(db, Auth(db, "", None), agent: { => ChatAgent(target, None, transport) })
    TelegramBot(db, Events(), maxibot, TelegramApi(db, send: { url: String, body: String => calls.send(url, body) }))
}

func forgetTelegramSettings(): Unit {
    removeVariable("TELEGRAM_BOT_TOKEN")
    removeVariable("TELEGRAM_WEBHOOK_SECRET")
}

func webhookRequest(update: JsonObject, secret: String): Request {
    Request("POST", TELEGRAM_WEBHOOK_PATH, update.toString(), HashMap<String, String>(), "", "", "127.0.0.1",
        headers: HashMap<String, String>([(TELEGRAM_SECRET_HEADER, secret)]))
}

@Test
class TelegramBotTest {
    @TestCase
    func decodesOfferButtonsAndBuildsBothMessageStyles(): Unit {
        @Expect(decodeOfferCallback("oc1:v:3").map { tap: OfferTap => tap.reply }, Some("Вариант 3"))
        @Expect(decodeOfferCallback("oc1:q:4").map { tap: OfferTap => tap.reply }, Some("4 шт"))
        @Expect(decodeOfferCallback("oc1:y").map { tap: OfferTap => tap.kind }, Some("confirm"))
        @Expect(decodeOfferCallback("oc1:c:2:Япония").map { tap: OfferTap => tap.reply }, Some("Япония"))
        @Expect(decodeOfferCallback("nv:0123456789:p0:2").map { tap: OfferTap => tap.navArgs().toString() },
            Some("{\"id\":\"0123456789\",\"level\":\"p0\",\"n\":2}"))
        @Expect(decodeOfferCallback("oc1:v:0").isNone(), true)
        @Expect(decodeOfferCallback("v2:c:1:x").isNone(), true)
        let offers = "Нашёл варианты:\n\n1) Колодки TRW — оригинал\n💰 12 000 ₸\n📍 Астана — сегодня\n\n" +
            "2) Колодки ATE\n💰 9 500 ₸\n📍 Алматы — завтра\n\nКакой вариант берёте?"
        let (buttonText, rows) = buttonOfferMessage(offers, None)
        @Expect(rows.size, 2)
        @Expect(rows[0][0][1], "oc1:v:1")
        @Expect(rows[0][0][0], "1) 12 000 ₸ · оригинал · Астана, сегодня")
        @Expect(buttonText.contains("💰"), false)
        @Expect(resolveOfferTap(offers, "oc1:p:2").map { tap: OfferTap => tap.label }, Some("2) Колодки ATE"))
        let plain = plainOfferMessage(offers, None)
        @Expect(plain.contains("1) Колодки TRW (оригинал) — 12 000 ₸, есть в Астане, можно забрать сегодня"), true)
        @Expect(plain.contains("2) Колодки ATE — 9 500 ₸, в Алматы, будет у нас завтра"), true)
        @Expect(strikeToHtml("a<b 1\u{336}2\u{336} 3"), "a&lt;b <s>12</s> 3")
        @Expect(collapseRepeatedSentences("Проверяю наличие у поставщиков. Проверяю наличие у поставщиков. Готово."),
            "Проверяю наличие у поставщиков. Готово.")
    }

    @TestCase
    func readsTypedCarChoices(): Unit {
        let cars = [JsonValue.fromStr("{\"id\": 5, \"make\": \"Toyota\", \"model\": \"Camry\", \"year\": 2015, " +
            "\"license_plate\": \"123ABC02\", \"vin\": \"JTNBF3EK403012345\"}").asObject(),
            JsonValue.fromStr("{\"id\": 9, \"make\": \"Kia\", \"model\": \"Rio\", \"year\": 2019, \"license_plate\": null, " +
            "\"vin\": \"Z94CB41AAGR323456\"}").asObject()]
        @Expect(matchTypedCarChoice("2", cars), Some("9"))
        @Expect(matchTypedCarChoice("первая", cars), Some("5"))
        @Expect(matchTypedCarChoice("на камри", cars), Some("5"))
        @Expect(matchTypedCarChoice("123 abc 02", cars), Some("5"))
        @Expect(matchTypedCarChoice("другая машина", cars), Some(CAR_OPTION_OTHER))
        @Expect(matchTypedCarChoice("нужны колодки на переднюю ось", cars), None<String>)
    }

    @TestCase
    func routesUpdatesIntoTheCustomersLiveSession(): Unit {
        let db = freshOrderDb()
        let calls = TelegramCalls()
        let bot = telegramBotFor(db, calls)
        let sessionId = Int64.parse(db.query("select id::text from live_sessions where status = 'active' order by id limit 1",
            [])[0].getOrThrow())
        let userId = db.query("select user_id::text from live_sessions where id = $1::int", [sessionId.toString()])[0]
        db.query("insert into telegram_account_links (user_id, bot_id, telegram_user_id, telegram_chat_id) values ($1::int, " +
            "123456, $2::bigint, $2::bigint)", [userId, TEST_TELEGRAM_USER.toString()])
        let router = Router()
        bot.register(router)
        let photo = telegramUpdate(41, privateMessage("\"photo\": [{\"file_id\": \"small\", \"file_unique_id\": \"s\", " +
            "\"width\": 90, \"height\": 90}, {\"file_id\": \"big\", \"file_unique_id\": \"b\", \"width\": 800, \"height\": 600}]"))
        @Expect(router.handle("POST", TELEGRAM_WEBHOOK_PATH, photo.toString(), headers: HashMap<String, String>(
            [(TELEGRAM_SECRET_HEADER, "wrong-secret-value")])).status, 401)
        let sticker = telegramUpdate(42, privateMessage("\"sticker\": {\"file_id\": \"x\"}"))
        let stored = bot.webhook(webhookRequest(sticker, TEST_WEBHOOK_SECRET))
        @Expect(stored.status, 200)
        @Expect(stored.body.contains("\"stored\""), true)
        @Expect(bot.dispatch(sticker), "duplicate")
        let event = objectAt(Some(db.json("select jsonb_build_object('type', type, 'payload', payload, 'direction', direction)" +
            "::text from session_events where external_event_id = 'tg:42'", [])))
        @Expect(jsonText(event, "type"), "unsupported")
        @Expect(jsonText(objectAt(event.get("payload")), "kind"), "sticker")
        @Expect(jsonText(event, "direction"), "client")
        let tap = telegramUpdate(43, "\"callback_query\": {\"id\": \"cb1\", \"data\": \"v1:approve:7\", \"from\": {\"id\": " +
            "${TEST_TELEGRAM_USER}, \"is_bot\": false}, \"message\": {\"message_id\": 3, \"date\": 1, \"chat\": {\"id\": " +
            "${TEST_TELEGRAM_USER}, \"type\": \"private\"}, \"text\": \"Подтвердите\"}}")
        @Expect(bot.dispatch(tap), "stored")
        @Expect(calls.of("answerCallbackQuery").size, 1)
        @Expect(db.query("select type from session_events where external_event_id = 'tg:43'", [])[0], Some("client_action"))
        setVariable("TELEGRAM_TEST_USER_ALLOWLIST", "1")
        @Expect(bot.webhook(webhookRequest(telegramUpdate(44, privateMessage("\"text\": \"привет\"")), TEST_WEBHOOK_SECRET))
            .body.contains("ignored"), true)
        setVariable("TELEGRAM_TEST_USER_ALLOWLIST", "")
        db.query("update live_sessions set status = 'ended', ended_at = now() - interval '4 hours' where user_id = $1::int",
            [userId])
        @Expect(bot.dispatch(telegramUpdate(45, "\"callback_query\": {\"id\": \"cb2\", \"data\": \"zzz\", \"from\": {\"id\": " +
            "${TEST_TELEGRAM_USER}, \"is_bot\": false}, \"message\": {\"message_id\": 4, \"date\": 1, \"chat\": {\"id\": " +
            "${TEST_TELEGRAM_USER}, \"type\": \"private\"}, \"text\": \"x\"}}")), "no_active_session")
        forgetTelegramSettings()
        db.close()
    }

    @TestCase
    func answersAConversationTurnAndRequestsTheContactForAnOrder(): Unit {
        let db = freshOrderDb()
        let calls = TelegramCalls()
        let bot = telegramBotFor(db, calls, reply: "Мы на ул. Петрова 23")
        bot.conversationTurn(TEST_TELEGRAM_USER, TEST_TELEGRAM_USER, [BatchEntry("где вы находитесь?", "", "", 0, MonoTime.now())])
        let replies = calls.of("sendMessage") |> filter { payload: JsonObject => jsonText(payload, "parse_mode") == "HTML" } |>
            collectArray
        @Expect(replies.size, 1)
        @Expect(jsonText(replies[0], "text"), "Мы на ул. Петрова 23")
        @Expect(db.query("select count(*)::text from chats where external_id = $1", ["tg${TEST_TELEGRAM_USER}"])[0], Some("1"))
        bot.contactOrder(TEST_TELEGRAM_USER, TEST_TELEGRAM_USER, JsonValue.fromStr("{\"from\": {\"id\": ${TEST_TELEGRAM_USER}, " +
            "\"first_name\": \"Ерлан\"}, \"contact\": {\"phone_number\": \"77019998877\", \"first_name\": \"Ерлан\", \"user_id\": " +
            "${TEST_TELEGRAM_USER}}}").asObject())
        @Expect(calls.of("editMessageText") |> any { payload: JsonObject => jsonText(payload, "text") == NO_PENDING_ORDER_REPLY },
            true)
        bot.contactOrder(TEST_TELEGRAM_USER, TEST_TELEGRAM_USER, JsonValue.fromStr("{\"from\": {\"id\": 1}, \"contact\": " +
            "{\"phone_number\": \"77019998877\", \"first_name\": \"Чужой\", \"user_id\": 99}}").asObject())
        @Expect(calls.of("sendMessage") |> any { payload: JsonObject => jsonText(payload, "text") == CONTACT_REQUEST_TEXT }, true)
        forgetTelegramSettings()
        db.close()
    }

    @TestCase
    func placesThePendingOrderFromASharedContact(): Unit {
        let db = freshOrderDb()
        let calls = TelegramCalls()
        let bot = telegramBotFor(db, calls)
        let maxibot = Maxibot(db, Auth(db, "", None))
        let key = "tg${TEST_TELEGRAM_USER}"
        let row = Int64.parse(db.query("insert into chats (source, external_id) values ('website', $1) returning id::text",
            [key])[0].getOrThrow())
        saveSearchResult(db, row, OriginalPart("Колодки", "TOYOTA", "", "0446533471"),
            [pricedOffer("Колодки тормозные TRW", "TRW", "GDB3425", 10000)], 1, 0)
        savePendingOrder(db, row, [requestedLine("Колодки тормозные TRW", "GDB3425", 0.0)])
        let (confirmation, followUps) = maxibot.placeContactOrder(key, "+77019998877", "Ерлан", TEST_TELEGRAM_USER)
        @Expect(confirmation.startsWith("✅ Ваш заказ оформлен. Номер заказа: "), true)
        @Expect(followUps.size, 2)
        @Expect(followUps[0], ORDER_ACCOUNT_LINK_TEXT)
        let owner = telegramCustomer(db, TEST_TELEGRAM_USER).getOrThrow()
        @Expect(orderCount(db, owner), 1)
        @Expect(db.query("select phone from users where id = $1::int", [owner.toString()])[0], Some("+77019998877"))
        @Expect(maxibot.placeContactOrder(key, "+77019998877", "Ерлан", TEST_TELEGRAM_USER)[0], NO_PENDING_ORDER_REPLY)
        @Expect(calls.sent.size, 0)
        forgetTelegramSettings()
        db.close()
    }

    @TestCase
    func respectsTheCustomersNotificationChannels(): Unit {
        let db = freshOrderDb()
        let userId = Int64.parse(db.query("select id::text from users order by id limit 1", [])[0].getOrThrow())
        let notice = CustomerNotification("repair_work", 77, "logged", "Обновление по ремонту", "Работа: Замена масла",
            "sessions")
        @Expect(telegramNoticeText(notice).startsWith("Обновление по ремонту"), true)
        @Expect(telegramNoticeText(notice).endsWith("Работа: Замена масла"), true)
        db.query("update users set notify_website = false where id = $1::int", [userId.toString()])
        @Expect(notifyCustomer(db, Events(), userId, notice), true)
        @Expect(db.query("select count(*)::text from notifications where dedupe_key = 'repair_work:77:logged'", [])[0],
            Some("0"))
        db.close()
    }

    @TestCase
    func carriesPromisedShopPartsIntoTheNextVisit(): Unit {
        let db = freshOrderDb()
        @Expect(searchSubjectLine("Колодки", "Toyota Camry", false), "🔍 «Колодки»\nToyota Camry")
        @Expect(searchSubjectLine("0446533471", "", true), "🔍 Деталь по артикулу «0446533471»")
        let sessionId = Int64.parse(db.query("select id::text from live_sessions where status = 'active' order by id limit 1",
            [])[0].getOrThrow())
        let userId = db.query("select user_id::text from live_sessions where id = $1::int", [sessionId.toString()])[0]
        db.query("insert into telegram_account_links (user_id, bot_id, telegram_user_id, telegram_chat_id) values ($1::int, " +
            "123456, $2::bigint, $2::bigint)", [userId, TEST_TELEGRAM_USER.toString()])
        let row = db.query("insert into chats (source, external_id) values ('website', $1) returning id::text",
            ["tg${TEST_TELEGRAM_USER}"])[0]
        db.query("insert into chat_messages (chat_id, text, role) values ($1::int, $2, 'assistant')", [row,
            "Поставим в сервисе.\n${shopPartsTag("Колодки", ["Датчик износа"], "")}"])
        @Expect(carryPromisedShopParts(db, sessionId), 1)
        @Expect(db.query("select payload->>'partName' from session_events where session_id = $1::int and type = " +
            "'shop_parts_needed'", [sessionId.toString()])[0], Some("Колодки"))
        db.close()
    }
}
