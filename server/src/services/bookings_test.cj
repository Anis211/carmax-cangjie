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

func clockAt(date: String, time: String, minutes: Int64, earliest: ?String): BusinessClock {
    BusinessClock("Asia/Almaty", "UTC+05:00", date, time, minutes, "Wednesday", "2026-11-18", "2026-11-20", earliest)
}

@Test
class BookingsTest {
    @TestCase
    func readsSpokenTimesPlatesAndDates(): Unit {
        @Expect(resolveSpokenTime("давайте в 2"), Some("14:00"))
        @Expect(resolveSpokenTime("в 10 утра"), Some("10:00"))
        @Expect(resolveSpokenTime("в 9 вечера"), Some("21:00"))
        @Expect(resolveSpokenTime("можно 14:30?"), Some("14:30"))
        @Expect(resolveSpokenTime("в 2 раза дешевле"), Some("14:00"))
        @Expect(resolveSpokenTime("спасибо"), None<String>)
        @Expect(normalizeLicencePlate("123 АВС 01")[0], "123ABC01")
        @Expect(normalizeLicencePlate("123 АВС 01")[1], true)
        @Expect(normalizeLicencePlate("АВС")[1], false)
        @Expect(extractPlateToken("203APF01, сегодня в 2"), "203APF01")
        @Expect(extractPlateToken("номер 123 ABC 01"), "123ABC01")
        @Expect(isAwaitingReservationSlot("Во сколько вам удобно приехать?"), true)
        @Expect(isAwaitingReservationSlot("Напишите, пожалуйста, гос. номер автомобиля"), true)
        @Expect(isAwaitingReservationSlot("Подскажите, какой вариант подходит"), false)
        @Expect(looksLikeDateReply("давайте завтра"), true)
        @Expect(looksLikeDateReply("20.11"), true)
        @Expect(looksLikeDateReply("колодки"), false)
        @Expect(readReservationStage("x ${reservationStageTag("vehicle")}"), "vehicle")
        @Expect(requiresFreshCatalogLookup("203APF01", 0, lastAssistant: "Напишите гос. номер автомобиля"), false)
        @Expect(requiresFreshCatalogLookup("203APF01", 0), true)
        @Expect(requiresFreshCatalogLookup("ещё нужны колодки", 0, lastAssistant: "Во сколько вам удобно?"), true)
    }

    @TestCase
    func checksSlotsAgainstTheShopClock(): Unit {
        let morning = clockAt("2026-11-19", "10:30", 630, Some("11:00"))
        @Expect(checkBookingSlot("2026-11-18", "12:00", morning).code, "past_date")
        @Expect(checkBookingSlot("2026-11-19", "10:00", morning).code, "past_time")
        @Expect(checkBookingSlot("2026-11-19", "nothing", morning).code, "needs_time")
        @Expect(checkBookingSlot("2026-02-30", "10:00", morning).code, "invalid_date")
        @Expect(checkBookingSlot("2026-11-20", "10:00", morning).ok, true)
        let late = clockAt("2026-11-19", "19:30", 1170, None)
        let over = checkBookingSlot("2026-11-19", "nothing", late)
        @Expect(over.code, "day_over")
        @Expect(over.suggestedDate, "2026-11-20")
        @Expect(validateBookingWindow("08:00", "09:00").isSome(), true)
        @Expect(validateBookingWindow("19:30", addHoursToTime("19:30", 1.0)).isSome(), true)
        @Expect(validateBookingWindow("10:00", "11:30"), None<String>)
        @Expect(addHoursToTime("10:15", 1.5), "11:45")
        @Expect(resolveBookingHours(None), 1.0)
        @Expect(resolveBookingHours(Some(JsonInt(20))), 8.0)
    }

    @TestCase
    func derivesTheWorkFromThePartNames(): Unit {
        let (works, speciality) = derivePerPartWorks(["Колодки тормозные передние", "Колодки тормозные задние", "Загадочная деталь"])
        @Expect(works.size, 3)
        @Expect(works[0].serviceType, "Замена тормозных колодок — Колодки тормозные передние")
        @Expect(works[2].serviceType, "Установка: Загадочная деталь")
        @Expect(speciality, Some("Brake Systems"))
        let (types, _) = deriveServiceTypes(["масляный фильтр", "Фильтр масляный", "свечи зажигания"])
        @Expect(types, ["Замена масла и масляного фильтра", "Замена свечей зажигания"])
        let stored = ArrayList<JsonObject>([jsonOf([("role", JsonString("assistant")), ("text", JsonString(
            "Готово [SYSTEM_META: order_id=\"12\"] и [SYSTEM_META: order_id=\"15\"]"))])])
        @Expect(extractOrderIdsFromHistory(stored), ["12", "15"])
        let plan = parseServicePlan("```json\n{\"services\": [{\"serviceType\": \"A\", \"description\": \"B\"}]}\n```").getOrThrow()
        @Expect(plan[0][0], "A")
        @Expect(plan[0][1], "B")
        @Expect(parseServicePlan("{\"services\": [{\"description\": \"B\"}]}").isNone(), true)
    }

    @TestCase
    func booksAVisitForTheOrderedParts(): Unit {
        let db = freshOrderDb()
        let transport = { _: String, _: String, _: Array<(String, String)>, _: Duration =>
            WebReply(200, "{\"choices\": [{\"message\": {\"role\": \"assistant\", \"content\": \"{\\\"services\\\": [{\\\"serviceType\\\": " +
                "\\\"Замена тормозных колодок\\\", \\\"description\\\": \\\"Замена передних колодок.\\\"}]}\"}, \"finish_reason\": \"stop\"}]}")
        }
        let client = ChatAgent(ChatTarget("openai", "https://api.example/v1", "gpt-4.1", "sk-test"), None, transport)
        let maxibot = Maxibot(db, Auth(db, "", None), agent: { => client })
        let turn = MaxibotTurn("1000000001", ["завтра в 10"], [], userId: 1)
        let chat = maxibot.chatRowFor(turn.chatId)
        let line = requestedLine("Колодки тормозные передние", "GDB3425", 13500.0)
        line.brand = "TRW"
        line.vendorPartPrice = 10000.0
        let placed = placePartOrder(db, 1, chat, [line], "JT2BF22K1W0123456")
        let day = DateTime.now().addDays(3).inTimeZone(TimeZone.load("Asia/Almaty"))
        let date = "${day.year}-${twoDigits(Int64(day.month.toInteger()))}-${twoDigits(Int64(day.dayOfMonth))}"
        db.query("insert into calendar (date) values ($1::date) on conflict do nothing", [date])
        let clock = describeBusinessNow()
        let args = jsonOf([("date", JsonString(date)), ("time", JsonString("10:00")), ("vin", JsonString("nothing")),
            ("licensePlate", JsonString(""))])
        let booked = maxibot.reserve(turn, args, ArrayList<JsonObject>(), None, clock, 0.0, client)
        @Expect(jsonText(booked.result.getOrThrow(), "status"), "success")
        @Expect(booked.footer.contains("ул. Петрова 28"), true)
        let reservation = Int64.parse(jsonScalar(db.json("select reservation_id::text from part_orders where id = $1::int",
            [placed.orderId.toString()])))
        let work = db.json("select row_to_json(w)::text from reservation_repair_works w where w.reservation_id = $1::int",
            [reservation.toString()]).asObject()
        @Expect(jsonText(work, "service_type"), "Замена тормозных колодок")
        @Expect(jsonText(work, "description"), "Замена передних колодок.")
        @Expect(jsonScalar(db.json("select count(*)::text from reservation_repair_items i join reservation_repair_works w on " +
            "w.id = i.reservation_repair_work_id where w.reservation_id = $1::int and i.part_order_item_id is not null",
            [reservation.toString()])), "1")
        @Expect(jsonText(db.json("select row_to_json(r)::text from reservations r where id = $1::int", [reservation.toString()])
            .asObject(), "client_car_license_plate"), "123ABC02")
        for (_ in 0..3) {
            db.query("insert into reservations (reservation_id, date, start_time, end_time, client_id, client_phone, client_name, " +
                "client_car_vin) values (md5(random()::text), ($1::date)::timestamp at time zone 'Asia/Almaty', '10:00', '11:00', 1, " +
                "'', 'x', 'JT2BF22K1W0123456')", [date])
        }
        let full = maxibot.reserve(turn, args, ArrayList<JsonObject>(), None, clock, 0.0, client)
        @Expect(jsonText(full.result.getOrThrow(), "status"), "fail")
        let free = maxibot.reserve(turn, jsonOf([("date", JsonString(date)), ("time", JsonString("nothing"))]),
            ArrayList<JsonObject>(), None, clock, 0.0, client)
        @Expect(jsonText(free.result.getOrThrow(), "status"), "success")
        @Expect(free.result.getOrThrow().get("freeSlots").getOrThrow().toString().contains("10:00"), false)
        @Expect(free.instruction.startsWith("INSTRUCTION: Summarize availability"), true)
        let guest = maxibot.reserve(MaxibotTurn("424270", ["завтра"], []), args, ArrayList<JsonObject>(), None, clock, 0.0, client)
        @Expect(jsonText(guest.result.getOrThrow(), "status"), "fail")
        db.close()
    }
}
