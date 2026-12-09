package carmax_server.services

import std.collection.*
import std.env.*
import std.fs.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.http.*
import carmax_server.integrations.*
import carmax_server.storage.*
import carmax_server.util.*

const MAXIBOT_TEST_DATABASE = "postgresql://carmax:carmax@localhost:5432/carmax_cj_test"

func ingress(json: String): Bool {
    validIngress(JsonValue.fromStr(json).asObject())
}

func storedMessage(role: String, text: String): JsonObject {
    jsonOf([("role", JsonString(role)), ("text", JsonString(text))])
}

@Test
class MaxibotTest {
    @TestCase
    func acceptsOnlyAWellFormedWebsiteTurn(): Unit {
        @Expect(ingress("{\"source\": \"chat\", \"chatId\": \"123456\", \"userMessages\": [\"привет\"], \"userImages\": []}"), true)
        @Expect(ingress("{\"source\": \"chat\", \"chatId\": 123456, \"userMessages\": [], \"userImages\": [\"x\"], " +
            "\"conversationChannel\": \"web\"}"), true)
        @Expect(ingress("{\"source\": \"telegram\", \"chatId\": \"123456\", \"userMessages\": [\"привет\"], \"userImages\": []}"),
            false)
        @Expect(ingress("{\"source\": \"chat\", \"chatId\": \"0123\", \"userMessages\": [\"a\"], \"userImages\": []}"), false)
        @Expect(ingress("{\"source\": \"chat\", \"chatId\": \"1\", \"userMessages\": [], \"userImages\": []}"), false)
        @Expect(ingress("{\"source\": \"chat\", \"chatId\": \"1\", \"userMessages\": [\"a\"], \"userImages\": [], \"admin\": true}"),
            false)
        @Expect(ingress("{\"source\": \"chat\", \"chatId\": \"1\", \"userMessages\": [\"a\"], \"userImages\": [], " +
            "\"conversationChannel\": \"sms\"}"), false)
        @Expect(ingress("{\"source\": \"chat\", \"chatId\": \"1\", \"userMessages\": [\"a\"], " +
            "\"userImages\": [\"1\", \"2\", \"3\", \"4\", \"5\"]}"), false)
    }

    @TestCase
    func keepsTheNewestHistoryWithinTheCharacterBudgetAndAFloor(): Unit {
        let stored = ArrayList<JsonObject>()
        for (i in 0..30) {
            stored.add(storedMessage(if (i % 2 == 0) { "user" } else { "assistant" }, "m${i}"))
        }
        let window = promptHistory(stored)
        @Expect(window.size, 24)
        @Expect(jsonText(window[23], "content"), "m29")
        @Expect(jsonText(window[0], "content"), "m6")
        let long = ArrayList<JsonObject>()
        for (i in 0..6) {
            long.add(storedMessage("user", "ж" * 5000))
        }
        @Expect(promptHistory(long).size, 4)
    }

    @TestCase
    func stripsSystemMetaTags(): Unit {
        @Expect(stripSystemMetaTags("Готово\n [SYSTEM_META: order_id=\"A1\"]\n\n\n\nЕщё"), "Готово\n\nЕщё")
    }

    @TestCase
    func describesTheShopClock(): Unit {
        let morning = describeBusinessNow(now: DateTime.of(year: 2026, month: 11, dayOfMonth: 15, hour: 5, minute: 30,
            timeZone: TimeZone.UTC))
        @Expect(morning.date, "2026-11-15")
        @Expect(morning.time, "10:30")
        @Expect(morning.offset, "UTC+05:00")
        @Expect(morning.weekday, "Sunday")
        @Expect(morning.tomorrow, "2026-11-16")
        @Expect(morning.earliestToday, Some("11:00"))
        let evening = describeBusinessNow(now: DateTime.of(year: 2026, month: 11, dayOfMonth: 15, hour: 14, minute: 30,
            timeZone: TimeZone.UTC))
        @Expect(evening.earliestToday, None<String>)
    }

    @TestCase
    func routesStatusQuestionsButNotNewOrdersOrBookings(): Unit {
        let routed = [("А мой заказ приехал уже или пока нет еще", ["part_orders"]),
            ("Где мои запчасти, они ещё в пути?", ["part_orders"]), ("Что там с моим заказом?", ["part_orders"]),
            ("Когда у меня запись в сервис?", ["reservations"]), ("Бронь на ремонт подтверждена?", ["reservations"]),
            ("Как идёт ремонт моей машины?", ["live_sessions"]), ("Что там по ремонту моей машины?", ["live_sessions"]),
            ("Как там моя машина?", ["live_sessions"]), ("Машина уже готова, когда можно забрать?", ["live_sessions"]),
            ("Show my order status and when my appointment is", ["part_orders", "reservations"])]
        for ((text, categories) in routed) {
            @Expect(detectCustomerStatusIntent(text), Some(categories))
        }
        for (text in ["Хочу заказать тормозные колодки", "Можно записаться на завтра?", "Сколько стоит ремонт двигателя?",
            "Добрый день"]) {
            @Expect(detectCustomerStatusIntent(text), None<Array<String>>)
        }
        @Expect(normalizeStatusCategories(JsonValue.fromStr("[\"part_orders\", \"nope\", \"part_orders\"]")),
            ["part_orders"])
        @Expect(normalizeStatusCategories(JsonValue.fromStr("[\"anything\"]")), CUSTOMER_STATUS_CATEGORIES)
    }

    @TestCase
    func rendersStatusPerCarWithoutTheFullVin(): Unit {
        let snapshot = JsonValue.fromStr("""
{"garage": [{"id": 1, "vin": "WBA8E1C55JA765432", "make": "BMW", "model": "320i", "year": 2018, "license_plate": "123ABC01"},
            {"id": 2, "vin": "JTDBR32E060123456", "make": "Toyota", "model": "Corolla", "year": 2006, "license_plate": "456DEF01"}],
 "orders": [{"id": 400, "purchase_date": "2026-09-01T08:00:00+00:00", "total": 25000, "vehicle_vins": ["WBA8E1C55JA765432"],
   "items": [{"name": "Тормозные колодки", "quantity": 1, "status": "shipped", "arrival_date": "2026-09-09T00:00:00+00:00", "paid": false}]}],
 "visits": [{"id": 200, "date": "2026-09-10T07:00:00+00:00", "start_time": "12:00", "end_time": "14:00", "status": "scheduled",
   "client_car_vin": "JTDBR32E060123456", "works": [{"service_type": "Замена масла", "status": "appointed", "cost": 9000,
   "cost_status": "estimated"}], "amount_paid": 0}],
 "sessions": [{"id": 600, "status": "active", "created_at": "2026-09-07T06:00:00+00:00", "updated_at": "2026-09-07T08:00:00+00:00",
   "vehicle": {"id": 1, "vin": "WBA8E1C55JA765432"}, "process": {"completed": 1, "total": 2},
   "next_step": "Завершить: Замена колодок", "activity": [{"label": "Мастер подключился к ремонту",
   "created_at": "2026-09-07T07:30:00+00:00"}], "works": [{"id": "W-1", "name": "Замена колодок", "stage": "current",
   "status": "in-progress", "cost": 12000, "cost_status": "estimated", "parts": []}], "unassigned_parts": [],
   "totals": {"total": 37000, "pending_lines": 1}}]}
""").asObject()
        let text = formatCustomerStatus(snapshot, CUSTOMER_STATUS_CATEGORIES)
        for (expected in ["Автомобиль 1: 2018 BMW 320i · 123ABC01 · VIN …5432", "Заказ №400 — в пути",
            "Тормозные колодки × 1 — в пути, дата поступления 09.09.2026, не оплачено", "Оформлен: 01.09.2026, 13:00",
            "Автомобиль 2: 2006 Toyota Corolla", "Запись №200 — запланирована", "Дата: 10.09.2026, 12:00–14:00",
            "Ремонт №600 — идёт сейчас", "Замена колодок — делают сейчас", "Следующий шаг: Завершить: Замена колодок",
            "Последние события:", "Мастер подключился к ремонту", "Итого: 37\u{A0}000 ₸ (есть суммы на уточнении)"]) {
            @Expect(text.contains(expected), true)
        }
        @Expect(text.contains("WBA8E1C55JA765432"), false)
        @Expect(text.contains("JTDBR32E060123456"), false)
        let empty = jsonOf([("garage", JsonArray()), ("orders", JsonArray()), ("visits", JsonArray()), ("sessions", JsonArray())])
        @Expect(formatCustomerStatus(empty, ["part_orders"]), "Пока не нашёл у вас заказов на запчасти.")
    }

    @TestCase
    func answersAndRemembersTheConversation(): Unit {
        let db = Db(getVariable("TEST_DATABASE_URL") ?? MAXIBOT_TEST_DATABASE)
        db.exec("set client_min_messages = warning; drop schema public cascade; create schema public; " +
            String.fromUtf8(File.readFrom("db/schema.sql")))
        let seen = ArrayList<JsonObject>()
        let transport = { _: String, body: String, _: Array<(String, String)>, _: Duration =>
            seen.add(JsonValue.fromStr(body).asObject())
            WebReply(200, "{\"choices\": [{\"message\": {\"role\": \"assistant\", \"content\": " +
                "\"Мы на ул. Петрова 23 [SYSTEM_META: x=1]\"}, \"finish_reason\": \"stop\"}]}")
        }
        let target = ChatTarget("openai", "https://api.example/v1", "gpt-4.1", "sk-test")
        let maxibot = Maxibot(db, Auth(db, "", None), agent: { => ChatAgent(target, None, transport) })
        @Expect(maxibot.answer(MaxibotTurn("424242", ["где вы находитесь?"], [])).text, "Мы на ул. Петрова 23")
        maxibot.answer(MaxibotTurn("424242", ["спасибо"], []))
        let routing = seen |> filter { body: JsonObject => body.get("tools").isSome() } |> collectArray
        @Expect(seen.size, 4)
        let second = jsonObjects(routing[1].get("messages"))
        @Expect(second.size, 4)
        @Expect(jsonText(second[1], "content"), "где вы находитесь?")
        @Expect(jsonText(second[2], "role"), "assistant")
        @Expect(jsonText(second[0], "content").contains("ул. Петрова 28"), true)
        @Expect(db.json("select count(*)::text from chat_messages", []).toString(), "4")
        db.close()
    }

    @TestCase
    func answersAStatusQuestionFromTheDatabaseWithoutTheModel(): Unit {
        let db = Db(getVariable("TEST_DATABASE_URL") ?? MAXIBOT_TEST_DATABASE)
        db.exec("set client_min_messages = warning; drop schema public cascade; create schema public; " +
            String.fromUtf8(File.readFrom("db/schema.sql")))
        db.exec("begin; ${String.fromUtf8(File.readFrom("db/seed.sql"))} commit;")
        let modelCalls = ArrayList<String>()
        let transport = { url: String, _: String, _: Array<(String, String)>, _: Duration =>
            modelCalls.add(url)
            WebReply(500, "{}")
        }
        let target = ChatTarget("openai", "https://api.example/v1", "gpt-4.1", "sk-test")
        let maxibot = Maxibot(db, Auth(db, "", None), agent: { => ChatAgent(target, None, transport) })
        let reply = maxibot.answer(MaxibotTurn("1000000001", ["Что там с моим заказом?"], [], userId: 1)).text
        @Expect(modelCalls.size, 0)
        @Expect(reply.contains("Автомобиль 1: 2019 Toyota Camry · 123ABC02 · VIN …3456"), true)
        @Expect(reply.contains("Заказ №1"), true)
        let guest = maxibot.answer(MaxibotTurn("424243", ["Как идёт ремонт моей машины?"], [])).text
        @Expect(guest, "Пока не нашёл у вас ремонтов в сервисе.")
        db.close()
    }
}
