package carmax_server.services

import std.collection.*
import std.convert.*
import std.env.*
import std.fs.*
import std.sync.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.integrations.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

func cartLine(name: String, price: Float64, quantity: Int64, place: String): CartItem {
    let item = CartItem()
    item.partName = name
    item.partPrice = price
    item.orderQuantity = quantity
    item.deliveryLabel = place
    item
}

@Test
class PartCartTest {
    @TestCase
    func readsQuantitiesAndListAnswers(): Unit {
        @Expect(extractQuantity("2 шт"), Some(2))
        @Expect(extractQuantity("возьму x4"), Some(4))
        @Expect(extractQuantity("две штуки"), Some(2))
        @Expect(extractQuantity("второй"), None<Int64>)
        @Expect(parseSetQuantityAnswer("4", 4), Some(4))
        @Expect(parseSetQuantityAnswer("одну", 4), Some(1))
        @Expect(parseSetQuantityAnswer("давай весь комплект", 4), Some(4))
        @Expect(parseSetQuantityAnswer("не знаю", 4), None<Int64>)
        @Expect(isCartEditIntent("убери фильтр"), true)
        @Expect(isCartEditIntent("оставьте только один"), true)
        @Expect(isCartEditIntent("только одиннадцать"), false)
        @Expect(isDoneAddingParts("это всё"), true)
        @Expect(isDoneAddingParts("ещё нужна свеча"), false)
        @Expect(readCompanionsAnswer("да, подберите"), Some("yes"))
        @Expect(readCompanionsAnswer("не нужно"), Some("no"))
        @Expect(readCompanionsAnswer("ничего больше, оформляйте"), Some("done"))
        @Expect(readKitAckAnswer("Понятно"), Some("ok"))
        @Expect(namesOneSide("правая стойка"), true)
        @Expect(namesOneSide("обе стойки"), false)
        @Expect(setSizeForRequest(Some(PartSet(2, "")), "правый наконечник", "Наконечник").isNone(), true)
        @Expect(setSizeForRequest(Some(PartSet(2, "")), "правая колодка", "Колодки").isSome(), true)
    }

    @TestCase
    func roundTripsTheHiddenTags(): Unit {
        let quantity = readSetQuantityTag("Сколько?\n${SetQuantityPending("NGK-1", 4, Some(7), "abcdef0123:2").tag()}").getOrThrow()
        @Expect(quantity.article, "NGK1")
        @Expect(quantity.count, 4)
        @Expect(quantity.queueItemId, Some(7))
        @Expect(quantity.nav, "abcdef0123:2")
        @Expect(readCompanionsTag("x\n${companionsTag(["Смазка ШРУС", "Хомуты"])}"), Some(["Смазка ШРУС", "Хомуты"]))
        let substitute = readSubstitutionTag(substitutionTag(PartSubstitute("колодки задние", "барабаны задние",
            "Сзади стоят барабаны"))).getOrThrow()
        @Expect(substitute.to, "барабаны задние")
        @Expect(sameSubstituteName(" Барабаны  задние", "барабаны задние"), true)
        @Expect(readKitAckTag("ok ${kitAckTag()}"), true)
    }

    @TestCase
    func readsTheCartBackWithTheRepairDiscount(): Unit {
        let cart = Cart(1, "open", [cartLine("Колодки тормозные", 10000.0, 1, "Склад Астана"), cartLine("Свеча", 2500.0, 4, "")],
            "", None)
        let plain = formatCartSummary(cart, 0.0)
        @Expect(plain.startsWith("1) Колодки тормозные\n   10\u{A0}000 ₸ — Астана\n\n2) Свеча × 4\n   10\u{A0}000 ₸"), true)
        @Expect(plain.endsWith("Итого: 20\u{A0}000 ₸"), true)
        let discounted = formatCartSummary(cart, 5.0)
        @Expect(discounted.contains("\u{336}"), true)
        @Expect(discounted.contains("Итого: 20\u{A0}000 ₸"), true)
        @Expect(discounted.contains("Скидка за ремонт в нашем сервисе (5%)"), true)
    }

    @TestCase
    func worksThroughAListOfPartsIntoOneCart(): Unit {
        let db = Db(getVariable("TEST_DATABASE_URL") ?? MAXIBOT_TEST_DATABASE)
        db.exec("set client_min_messages = warning; drop schema public cascade; create schema public; " +
            String.fromUtf8(File.readFrom("db/schema.sql")))
        db.exec("begin; ${String.fromUtf8(File.readFrom("db/seed.sql"))} commit;")
        let transport = { _: String, body: String, _: Array<(String, String)>, _: Duration =>
            let content = if (body.contains("\"tools\"") && !body.contains("THIS MESSAGE is about something else")) {
                "\"\", \"tool_calls\": [{\"id\": \"call_1\", \"type\": \"function\", \"function\": {\"name\": \"scrape_website\", " +
                    "\"arguments\": \"{\\\"partName1\\\": \\\"nothing\\\", \\\"vin\\\": \\\"nothing\\\"}\"}}]"
            } else {
                "\"Готово\""
            }
            WebReply(200, "{\"choices\": [{\"message\": {\"role\": \"assistant\", \"content\": ${content}}, " +
                "\"finish_reason\": \"stop\"}]}")
        }
        let target = ChatTarget("openai", "https://api.example/v1", "gpt-4.1", "sk-test")
        let jobs = ArrayList<String>()
        let maxibot = Maxibot(db, Auth(db, "", None), agent: { => ChatAgent(target, None, transport) },
            partOffers: { job: PartSearchJob =>
                jobs.add(job.partName)
                let result = OfferCheckResult()
                result.compatibility.status = "verified"
                result.original = OriginalPart(job.partName, "TOYOTA", "", "OEM${jobs.size}")
                result.offers.add(pricedOffer("${job.partName} TRW", "TRW", "T${jobs.size}", 10000))
                result.offers.add(pricedOffer("${job.partName} ATE", "ATE", "A${jobs.size}", 12000))
                result
            })
        let chat = "1000000001"
        let first = maxibot.answer(MaxibotTurn(chat, ["колодки\nмасляный фильтр"], [], userId: 1))
        @Expect(first.text.startsWith("Правильно понял, нужны детали:\n1) колодки\n2) масляный фильтр"), true)
        @Expect(first.text.endsWith(LIST_CONFIRM_QUESTION), true)
        @Expect(jobs.size, 0)
        let delivery = maxibot.answer(MaxibotTurn(chat, ["а доставка есть?"], [], userId: 1))
        @Expect(delivery.text.contains("Готово"), true)
        @Expect(delivery.text.endsWith(LIST_CONFIRM_QUESTION), true)
        let confirmed = maxibot.answer(MaxibotTurn(chat, ["да"], [], userId: 1))
        @Expect(confirmed.text.contains("ремонт будете делать у нас в сервисе?"), true)
        @Expect(jobs.size, 0)
        let pads = maxibot.answer(MaxibotTurn(chat, ["нет"], [], userId: 1))
        @Expect(jobs.size >= 1, true)
        @Expect(pads.text.startsWith("🔎 Позиция 1 из 2: колодки"), true)
        @Expect(pads.text.contains("OEM-номер: OEM1\n\n1) TRW"), true)
        @Expect(pads.text.contains("2) ATE"), true)
        let picked = maxibot.answer(MaxibotTurn(chat, ["2"], [], userId: 1))
        @Expect(picked.text.contains("✅ Добавлено в заказ: колодки ATE") || picked.text.contains("✅ Добавлено в заказ: Колодки"),
            true)
        @Expect(picked.text.contains("🔎 Позиция 2 из 2: масляный фильтр"), true)
        @Expect(jobs.size, 2)
        let done = maxibot.answer(MaxibotTurn(chat, ["1"], [], userId: 1))
        @Expect(done.text.contains("✅ Добавлено в заказ:"), true)
        @Expect(done.text.contains("🛒 В заказе: 2 поз."), true)
        @Expect(done.text.contains("Нужны ещё запчасти?"), true)
        let readBack = maxibot.answer(MaxibotTurn(chat, ["это всё"], [], userId: 1))
        @Expect(readBack.text.startsWith("🧾 Ваш заказ:\n\n1) "), true)
        @Expect(readBack.text.contains("Итого:"), true)
        @Expect(readBack.text.endsWith(CART_CONFIRM_QUESTION), true)
        @Expect(jobs.size, 2)
        let row = Int64.parse(jsonScalar(db.json("select id::text from chats where external_id = $1", [chat])))
        let cart = getCart(db, row).getOrThrow()
        @Expect(cart.itemCount, 2)
        @Expect(cart.status, "awaiting_confirmation")
        @Expect(cart.items[0].vendorPartPrice < cart.items[0].partPrice, true)
        @Expect(cart.items[0].oemNumber, "OEM1")
        @Expect(getPartQueue(db, row).isNone(), true)
        db.close()
    }

    @TestCase
    func searchesAConfirmedListUpFrontAndShowsItOneAtATime(): Unit {
        let db = Db(getVariable("TEST_DATABASE_URL") ?? MAXIBOT_TEST_DATABASE)
        db.exec("set client_min_messages = warning; drop schema public cascade; create schema public; " +
            String.fromUtf8(File.readFrom("db/schema.sql")))
        db.exec("begin; ${String.fromUtf8(File.readFrom("db/seed.sql"))} commit;")
        let transport = { _: String, _: String, _: Array<(String, String)>, _: Duration =>
            WebReply(200, "{\"choices\": [{\"message\": {\"role\": \"assistant\", \"content\": \"Готово\"}, \"finish_reason\": \"stop\"}]}")
        }
        let target = ChatTarget("openai", "https://api.example/v1", "gpt-4.1", "sk-test")
        let jobs = ArrayList<String>()
        let lock = Mutex()
        let maxibot = Maxibot(db, Auth(db, "", None), agent: { => ChatAgent(target, None, transport) },
            partOffers: { job: PartSearchJob =>
                let number = synchronized(lock) {
                    jobs.add("${job.partName}|${job.car.vin}")
                    jobs.size
                }
                let result = OfferCheckResult()
                result.compatibility.status = "verified"
                result.original = OriginalPart(job.partName, "TOYOTA", "", "OEM-${job.partName}")
                result.offers.add(pricedOffer("${job.partName} TRW", "TRW", "T${number}", 10000))
                result.offers.add(pricedOffer("${job.partName} ATE", "ATE", "A${number}", 12000))
                result
            })
        let chat = "1000000002"
        let row = Int64.parse(jsonScalar(db.json("insert into chats (source, external_id, repair_discount_status) values ('website', $1, " +
            "'declined') returning to_jsonb(id::text)::text", [chat])))
        db.query("insert into chat_messages (chat_id, text, role) values ($1::int, $2, 'assistant')",
            [row.toString(), "Готово\n${activeCarTag("WBA8E1C55JA765432")}"])
        let readBack = maxibot.answer(MaxibotTurn(chat, ["колодки\nмасляный фильтр"], [], userId: 1))
        @Expect(readBack.text.endsWith(LIST_CONFIRM_QUESTION), true)
        let first = maxibot.answer(MaxibotTurn(chat, ["да"], [], userId: 1))
        @Expect(jobs.size, 2)
        @Expect(jobs.toArray() |> all { job: String => job.endsWith("|WBA8E1C55JA765432") }, true)
        @Expect(first.text.startsWith("✅ Подобрал и проверил варианты по всем позициям (2)"), true)
        @Expect(first.text.contains("OEM-номер: OEM-колодки"), true)
        @Expect(first.offerNav.isSome(), true)
        @Expect(getPartQueue(db, row).getOrThrow().items[0].status, "searched")
        let second = maxibot.answer(MaxibotTurn(chat, ["1"], [], userId: 1))
        @Expect(jobs.size, 2)
        @Expect(second.text.contains("✅ Добавлено в заказ:"), true)
        @Expect(second.text.contains("OEM-номер: OEM-масляный фильтр"), true)
        @Expect(db.json("select to_jsonb(count(*))::text from chats where external_id like '9%'", []).asInt().getValue(), 0)
        db.close()
    }
}
