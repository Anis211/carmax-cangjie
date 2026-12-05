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
import carmax_server.integrations.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

func sidePair(value: ?(String, String)): ?String {
    value.map { pair: (String, String) => "${pair[0]}|${pair[1]}" }
}

func uncertainPart(name: String, question: String, options: Array<String>): ExtractedPart {
    ExtractedPart(name, name, "low", question, options)
}

@Test
class ClarifyTest {
    @TestCase
    func asksWhichSideAndReadsTheAnswer(): Unit {
        @Expect(sidePair(detectAmbiguousPart("нужна фара")), Some("фара|lr"))
        @Expect(detectAmbiguousPart("левая фара").isNone(), true)
        @Expect(sidePair(detectAmbiguousPart("тормозные колодки")), Some("тормозные колодки|fb"))
        @Expect(detectAmbiguousPart("передние тормозные колодки").isNone(), true)
        @Expect(sidePair(detectAmbiguousPart("рычаг")), Some("рычаг|both"))
        @Expect(detectAmbiguousPart("рычаг переключения передач").isNone(), true)
        @Expect(detectAmbiguousPart("масляный фильтр").isNone(), true)
        @Expect(resolveSideAnswer("фара", "lr", "левая"), Some(["фара лев"]))
        @Expect(resolveSideAnswer("фара", "lr", "обе"), Some(["фара лев", "фара прав"]))
        @Expect(resolveSideAnswer("рычаг", "both", "передний левый"), Some(["рычаг перед лев"]))
        @Expect(resolveSideAnswer("рычаг", "both", "обе"), Some(["рычаг перед лев", "рычаг перед прав", "рычаг зад лев",
            "рычаг зад прав"]))
        @Expect(resolveSideAnswer("рычаг", "both", "передний").isNone(), true)
        @Expect(resolveSideAnswer("фара", "lr", "не знаю").isNone(), true)
        @Expect(sidePair(readSideClarifyState("Уточните?\n${sideClarifyTag("фара", "lr")}")), Some("фара|lr"))
    }

    @TestCase
    func foldsTheAnswerIntoTheUncertainName(): Unit {
        let items = [ExtractedPart("масляный фильтр", "", "high", "", []),
            uncertainPart("втулка стабилизатора", "Нужна втулка стойки стабилизатора или втулка стабилизатора?",
                ["втулка стойки стабилизатора", "втулка стабилизатора"])]
        @Expect(firstUncertainIndex(items), 1)
        let state = readPartClarifyState("q\n${partClarifyTag(items, 1)}").getOrThrow()
        @Expect(state.items, ["масляный фильтр", "втулка стабилизатора"])
        @Expect(state.index, 1)
        @Expect(resolveClarifyAnswer(state.items[1], "первое", state.options), Some("втулка стойки стабилизатора"))
        @Expect(resolveClarifyAnswer(state.items[1], "передняя", state.options), Some("перед втулка стабилизатора"))
        @Expect(resolveClarifyAnswer("стойка стабилизатора перед", "передняя правая", []), Some("прав стойка стабилизатора перед"))
        @Expect(resolveClarifyAnswer(state.items[1], "не знаю", state.options).isNone(), true)
        @Expect(resolveClarifyAnswer(state.items[1], "первое", []).isNone(), true)
    }

    @TestCase
    func carriesTheBrandChoiceAndCountryGroups(): Unit {
        let trwA = pricedOffer("Колодки", "TRW", "GDB-1", 10000)
        let trwB = pricedOffer("Колодки", "TRW", "GDB-2", 11000)
        let aisin = pricedOffer("Колодки", "AISIN", "A-1", 9000)
        let offers = [trwA, aisin, trwB]
        let picked = matchOfferSelection("возьму TRW", offers, offers.size)
        @Expect(picked.ambiguous, true)
        @Expect(picked.candidates.size, 2)
        let choice = readBrandChoiceState("q\n${brandChoiceTag(picked.candidates)}").getOrThrow()
        let candidates = matchBrandChoiceCandidates(choice, offers).getOrThrow()
        @Expect(candidates[1].article, "GDB-2")
        @Expect(matchBrandChoiceCandidates(choice, [trwA, aisin]).isNone(), true)
        @Expect(brandChoiceTag([trwA]), "")
        let groups = [CountryGroup("de", "Немецкие", ArrayList<VendorOffer>([trwA, trwB])),
            CountryGroup("jp", "Японские", ArrayList<VendorOffer>([aisin]))]
        let state = readCountryGroupState("list\n${countryGroupTag(groups, None)}").getOrThrow()
        @Expect(state.expanded.isNone(), true)
        @Expect(matchCountryGroupPick(state, "японских", true).map { g: TaggedCountryGroup => g.key }, Some("jp"))
        @Expect(matchCountryGroupPick(state, "второй", true).map { g: TaggedCountryGroup => g.key }, Some("jp"))
        @Expect(matchCountryGroupPick(state, "второй", false).isNone(), true)
        @Expect(resolveCountryGroupOffers(state.groups[0], offers).getOrThrow().size, 2)
        @Expect(resolveCountryGroupOffers(state.groups[0], [trwA, aisin]).isNone(), true)
        let expanded = readCountryGroupState(countryGroupTag(groups, Some("jp"))).getOrThrow()
        @Expect(expanded.expanded.map { g: TaggedCountryGroup => g.key }, Some("jp"))
        @Expect(countryGroupTag([groups[0]], None), "")
        @Expect(isBrandRevealIntent("А какой фирмы?"), true)
        @Expect(isBrandRevealIntent("какой срок доставки"), false)
        @Expect(formatBrandReveal([trwA, aisin]), "1) TRW\n2) AISIN")
    }

    @TestCase
    func walksAnExpiredListByCountry(): Unit {
        let db = Db(getVariable("TEST_DATABASE_URL") ?? MAXIBOT_TEST_DATABASE)
        db.exec("set client_min_messages = warning; drop schema public cascade; create schema public; " +
            String.fromUtf8(File.readFrom("db/schema.sql")))
        db.exec("begin; ${String.fromUtf8(File.readFrom("db/seed.sql"))} commit;")
        let transport = { _: String, body: String, _: Array<(String, String)>, _: Duration =>
            let content = if (body.contains("\"tools\"")) {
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
                result.offers.add(pricedOffer("Фара TRW", "TRW", "T1", 10000))
                result.offers.add(pricedOffer("Фара ATE", "ATE", "E1", 12000))
                result.offers.add(pricedOffer("Фара AISIN", "AISIN", "A1", 9000))
                result.offers.add(pricedOffer("Фара DENSO", "DENSO", "D1", 9500))
                result
            })
        let chat = "1000000001"
        let asked = maxibot.answer(MaxibotTurn(chat, ["нужна фара"], [], userId: 1))
        @Expect(asked.text, "Уточните, пожалуйста: «фара» нужна слева, справа, или с обеих сторон?")
        @Expect(jobs.size, 0)
        let answered = maxibot.answer(MaxibotTurn(chat, ["левая"], [], userId: 1))
        let searched = if (jobs.isEmpty()) { maxibot.answer(MaxibotTurn(chat, ["нет"], [], userId: 1)) } else { answered }
        @Expect(jobs.size, 1)
        @Expect(jobs[0].contains("лев"), true)
        @Expect(searched.text.contains("Японские — 2 варианта"), true)
        db.query("delete from ai_cache", [])
        let japanese = maxibot.answer(MaxibotTurn(chat, ["японские"], [], userId: 1))
        @Expect(japanese.text.contains("Немецкие"), false)
        @Expect(jobs.size, 1)
        let reveal = maxibot.answer(MaxibotTurn(chat, ["а какой фирмы?"], [], userId: 1))
        @Expect(reveal.text.contains("AISIN") && reveal.text.contains("DENSO") && !reveal.text.contains("TRW"), true)
        let picked = maxibot.answer(MaxibotTurn(chat, ["второй"], [], userId: 1))
        @Expect(picked.text.contains("✅ Добавлено в заказ"), true)
        let row = Int64.parse(jsonScalar(db.json("select id::text from chats where external_id = $1", [chat])))
        let cart = getCart(db, row).getOrThrow()
        @Expect(cart.items[0].brand, "DENSO")
        @Expect(jobs.size, 1)
        db.close()
    }
}
