package carmax_server.services

import std.collection.*
import std.env.*
import std.fs.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.integrations.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

func pricedOffer(name: String, brand: String, article: String, price: Int64): VendorOffer {
    let stock = Stock()
    stock.partPrice = JsonInt(price)
    stock.availability = JsonInt(3)
    stock.place = "Астана"
    let offer = VendorOffer()
    offer.source = "rossko"
    offer.name = name
    offer.brand = brand
    offer.article = article
    offer.stocks.add(stock)
    offer
}

@Test
class PartSearchTest {
    @TestCase
    func forcesASearchForPartsButNotForPicksOrAdvice(): Unit {
        for (text in ["Вариант 1", "2", "второй", "номер 3", "option 2"]) {
            @Expect(isBareOrdinalReply(text), true)
            @Expect(requiresFreshCatalogLookup(text, 0), false)
        }
        @Expect(isBareOrdinalReply("2 шт"), false)
        @Expect(isBareOrdinalReply("аналог 2"), false)
        for (text in ["Есть тормозные колодки на камри?", "04465-33471", "сколько стоит фильтр", "price for alternator"]) {
            @Expect(requiresFreshCatalogLookup(text, 0), true)
        }
        for (text in ["Как поменять масляный фильтр?", "Когда менять колодки", "спасибо", ""]) {
            @Expect(requiresFreshCatalogLookup(text, 0), false)
        }
        @Expect(requiresFreshCatalogLookup("", 1), true)
    }

    @TestCase
    func searchesABareRussianPartNameWithoutTheRoutingModel(): Unit {
        @Expect(bareSearchName("Тормозные колодки."), Some("Тормозные колодки"))
        for (text in ["нужны тормозные колодки", "колодки на камри", "brake pads", "колодки 2 шт", "привет"]) {
            @Expect(bareSearchName(text), None<String>)
        }
    }

    @TestCase
    func explainsEveryConclusionInPlainWords(): Unit {
        @Expect(searchFailureText("vin_not_found", "").contains("VIN-номером"), true)
        @Expect(searchFailureText("catalog_unavailable", ""), CATALOG_UNAVAILABLE_MESSAGE)
        @Expect(searchFailureText("needs_car_details", "").contains("марку, модель"), true)
        @Expect(searchFailureText("needs_part_details", ""), "")
        @Expect(searchFailureText("no_part_found", ""), "")
        let dropped = OfferCheckResult()
        dropped.droppedForCompatibility = 2
        @Expect(renderOffers(dropped, "колодки", 0.0).contains("не подходят именно к вашей модели"), true)
        @Expect(renderOffers(OfferCheckResult(), "колодки", 0.0).contains("сейчас её нет в наличии"), true)
        let found = OfferCheckResult()
        found.offers.add(pricedOffer("Колодки тормозные передние", "TRW", "GDB3425", 12000))
        let list = renderOffers(found, "колодки", 5.0)
        @Expect(list.startsWith("1) Колодки тормозные передние\n 💰 "), true)
        @Expect(list.contains("\u{336}"), true)
        @Expect(list.endsWith("Подскажите, какой вариант подходит, и я оформлю заказ."), true)
        @Expect(list.contains("TRW"), false)
        @Expect(list.contains("GDB3425"), false)
    }

    @TestCase
    func asksTheDiscountQuestionThenSearchesTheOnlyCarOnFile(): Unit {
        let db = Db(getVariable("TEST_DATABASE_URL") ?? MAXIBOT_TEST_DATABASE)
        db.exec("set client_min_messages = warning; drop schema public cascade; create schema public; " +
            String.fromUtf8(File.readFrom("db/schema.sql")))
        db.exec("begin; ${String.fromUtf8(File.readFrom("db/seed.sql"))} commit;")
        let transport = { _: String, body: String, _: Array<(String, String)>, _: Duration =>
            let content = if (body.contains("\"tools\"")) {
                "\"\", \"tool_calls\": [{\"id\": \"call_1\", \"type\": \"function\", \"function\": {\"name\": \"scrape_website\", " +
                    "\"arguments\": \"{\\\"partName1\\\": \\\"нет\\\", \\\"vin\\\": \\\"nothing\\\"}\"}}]"
            } else {
                "\"Колодки тормозные\""
            }
            WebReply(200, "{\"choices\": [{\"message\": {\"role\": \"assistant\", \"content\": ${content}}, " +
                "\"finish_reason\": \"stop\"}]}")
        }
        let target = ChatTarget("openai", "https://api.example/v1", "gpt-4.1", "sk-test")
        let jobs = ArrayList<PartSearchJob>()
        let maxibot = Maxibot(db, Auth(db, "", None), agent: { => ChatAgent(target, None, transport) },
            partOffers: { job: PartSearchJob =>
                jobs.add(job)
                let result = OfferCheckResult()
                result.offers.add(pricedOffer("Колодки тормозные передние", "TRW", "GDB3425", 12000))
                result
            })
        let asked = maxibot.answer(MaxibotTurn("1000000001", ["тормозные колодки"], 0, userId: 1))
        @Expect(asked.text.contains("ремонт будете делать у нас в сервисе?"), true)
        @Expect(jsonText(asked.prompt ?? JsonObject(), "kind"), PROMPT_REPAIR_DISCOUNT)
        @Expect(jobs.size, 0)
        let found = maxibot.answer(MaxibotTurn("1000000001", ["нет"], 0, userId: 1))
        @Expect(jobs.size, 1)
        @Expect(jobs[0].car.vin, "JT2BF22K1W0123456")
        @Expect(jobs[0].car.kind, "owned_car")
        @Expect(jobs[0].partName != "нет", true)
        @Expect(found.text.startsWith("1) Колодки тормозные передние"), true)
        @Expect(found.text.contains("SYSTEM_META"), false)
        @Expect(jsonScalar(db.json("select to_jsonb(text)::text from chat_messages where role = 'assistant' order by id desc limit 1",
            [])).contains("search_vin=\"JT2BF22K1W0123456\""), true)
        db.close()
    }
}
