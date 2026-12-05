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
    }

    func lastAssistantRow(db: Db): String {
        jsonScalar(db.json("select to_jsonb(text)::text from chat_messages where role = 'assistant' order by id desc limit 1", []))
    }

    @TestCase
    func searchesThenWalksAndWidensTheOfferList(): Unit {
        let db = Db(getVariable("TEST_DATABASE_URL") ?? MAXIBOT_TEST_DATABASE)
        db.exec("set client_min_messages = warning; drop schema public cascade; create schema public; " +
            String.fromUtf8(File.readFrom("db/schema.sql")))
        db.exec("begin; ${String.fromUtf8(File.readFrom("db/seed.sql"))} commit;")
        let transport = { _: String, body: String, _: Array<(String, String)>, _: Duration =>
            let content = if (body.contains("\"tools\"")) {
                "\"\", \"tool_calls\": [{\"id\": \"call_1\", \"type\": \"function\", \"function\": {\"name\": \"scrape_website\", " +
                    "\"arguments\": \"{\\\"partName1\\\": \\\"nothing\\\", \\\"vin\\\": \\\"nothing\\\"}\"}}]"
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
                result.original = OriginalPart("Колодки тормозные", "TOYOTA", "", "0446533471")
                if (job.expansion.isSome()) {
                    result.offers.add(pricedOffer("Колодки тормозные MASUMA", "MASUMA", "MS2425", 8000))
                } else {
                    for ((brand, article) in [("TRW", "GDB3425"), ("CTR", "GK0301"), ("DENSO", "DB2210")]) {
                        result.offers.add(pricedOffer("Колодки тормозные ${brand}", brand, article, 12000))
                    }
                }
                result
            })
        let asked = maxibot.answer(MaxibotTurn("1000000001", ["передние тормозные колодки"], [], userId: 1))
        @Expect(asked.text.contains("ремонт будете делать у нас в сервисе?"), true)
        @Expect(jsonText(asked.prompt ?? JsonObject(), "kind"), PROMPT_REPAIR_DISCOUNT)
        @Expect(jobs.size, 0)
        let found = maxibot.answer(MaxibotTurn("1000000001", ["нет"], [], userId: 1))
        @Expect(jobs.size, 1)
        @Expect(jobs[0].car.vin, "JT2BF22K1W0123456")
        @Expect(jobs[0].car.kind, "owned_car")
        for (expected in ["1) Корейские — 1 вариант", "2) Немецкие — 1 вариант", "3) Японские — 1 вариант", "📍 Наличие: Астана",
            "Подскажите, какой вариант подходит", "Это все доступные варианты."]) {
            @Expect(found.text.contains(expected), true)
        }
        @Expect(found.text.contains("SYSTEM_META"), false)
        @Expect(jsonText(found.offerNav ?? JsonObject(), "kind"), "groups")
        @Expect(lastAssistantRow(db).contains("search_vin=\"JT2BF22K1W0123456\""), true)
        @Expect(lastAssistantRow(db).contains("offer_nav="), true)
        @Expect(lastAssistantRow(db).contains("vendor_tier_all=\"0446533471\""), true)
        let opened = maxibot.answer(MaxibotTurn("1000000001", ["2"], [], userId: 1))
        @Expect(jobs.size, 1)
        @Expect(opened.text.startsWith("Немецкие — 1 вариант\n\n1) Колодки тормозные TRW"), true)
        @Expect(lastAssistantRow(db).contains("search_vin=\"JT2BF22K1W0123456\""), true)
        let swept = maxibot.answer(MaxibotTurn("1000000001", ["покажи ещё"], [], userId: 1))
        @Expect(jobs.size, 1)
        @Expect(swept.noMoreOffers, true)
        @Expect(swept.text.contains("Проверил другие склады — новых аналогов для этой детали там нет."), true)
        db.exec("update chat_messages set text = replace(text, '[SYSTEM_META: vendor_tier_all=\"0446533471\"]', '')")
        let widened = maxibot.answer(MaxibotTurn("1000000001", ["покажи ещё"], [], userId: 1))
        @Expect(jobs.size, 2)
        @Expect(jobs[1].expansion.map { e: ExpansionTarget => e.original.article }, Some("0446533471"))
        @Expect(widened.text.startsWith("Показывали ранее\n\n1) Колодки тормозные TRW"), true)
        @Expect(widened.text.contains("Новые варианты с других складов\n\n4) Колодки тормозные MASUMA"), true)
        @Expect(lastAssistantRow(db).contains("vendor_tier_all=\"0446533471\""), true)
        db.close()
    }
}
