package carmax_server.parts

import std.collection.*
import std.env.*
import std.sync.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.storage.*
import carmax_server.vendors.*

const ANALOG_OEM = "58101-1GA00"
let ANALOG_CAR = CarContext("vin_decoder", "KIA", "RIO", 2015, "", [])

class BrandAnswers <: GenAI {
    let lock = Mutex()
    let queues = HashMap<String, ArrayList<(String, Bool)>>()
    let prompts = ArrayList<String>()

    func say(brand: String, article: String, grounded!: Bool = true): BrandAnswers {
        let key = brand.toAsciiUpper()
        if (!queues.contains(key)) {
            queues[key] = ArrayList<(String, Bool)>()
        }
        queues[key].add((article, grounded))
        this
    }

    public func generate(request: GenRequest): GenResponse {
        let prompt = match (request.parts[0]) {
            case Text(text) => text
            case _ => ""
        }
        synchronized(lock) {
            prompts.add(prompt)
            let start = (prompt.indexOf("найди аналоги ") ?? 0) + "найди аналоги ".size
            let end = prompt.indexOf(" по OEM") ?? start
            let brands = prompt[start..end].split(", ", removeEmpty: true)
            let articles = ArrayList<JsonValue>()
            var grounded = true
            var picked = 0
            for (brand in brands) {
                if (let Some(queue) <- queues.get(brand.toAsciiUpper())) {
                    if (!queue.isEmpty()) {
                        let (article, wasGrounded) = queue.remove(at: 0)
                        let entry = JsonObject()
                        entry.put("brand", JsonString(brand))
                        entry.put("article", JsonString(article))
                        articles.add(entry)
                        grounded = grounded && wasGrounded
                        picked++
                    }
                }
            }
            let reply = GenResponse()
            let body = JsonObject()
            body.put("articles", JsonArray(articles))
            reply.text = body.toString()
            if (picked > 0 && grounded) {
                reply.searchQueries.add("kia rio oem")
                reply.sources.add(("KIA", "https://parts.kia.com/x"))
            }
            reply
        }
    }
}

func listed(pairs: Array<(String, String)>, analog: AnalogCandidate): Bool {
    pairs |> any { p: (String, String) => p[0] == analog.brandName && p[1] == analog.partNumber }
}

func pair(brand: String, article: String): AnalogCandidate {
    AnalogCandidate(brand, article)
}

func defaultPairs(): ArrayList<AnalogCandidate> {
    ArrayList<AnalogCandidate>([pair("CTR", "CKKK-45"), pair("FEBEST", "0182-UZJ100")])
}

func catalogs(confirmed!: Array<(String, String)> = [], mismatched!: Array<(String, String)> = [],
    rosskoOnly!: Bool = false, alsoCarreta!: Bool = false): CrossCheck {
    { _: String, analogs: ArrayList<AnalogCandidate>, _: MonoTime =>
        let kept = ArrayList<AnalogCandidate>()
        let dropped = ArrayList<AnalogCandidate>()
        for (analog in analogs) {
            if (rosskoOnly || alsoCarreta || listed(confirmed, analog)) {
                let confirmedPair = analog.confirmed(if (rosskoOnly || alsoCarreta) { "rossko" } else { "carreta" })
                if (rosskoOnly) {
                    confirmedPair.confirmedBy = ArrayList<String>(["rossko"])
                }
                if (alsoCarreta) {
                    confirmedPair.confirmedBy = ArrayList<String>(["rossko", "carreta"])
                }
                kept.add(confirmedPair)
            } else {
                let absent = analog.dropped("brand_and_part_number_not_found")
                absent.crossListState = if (listed(mismatched, analog)) { "brand_mismatch" } else { "absent" }
                dropped.add(absent)
            }
        }
        CrossListResult(kept, dropped, ArrayList<String>(), HashMap<String, Array<Offer>>())
    }
}

func reverses(confirmed!: Array<(String, String)> = [], calls!: AtomicInt64 = AtomicInt64(0)): ReverseCheck {
    { _: String, analogs: ArrayList<AnalogCandidate>, _: MonoTime =>
        calls.fetchAdd(1)
        ArrayList<AnalogCandidate>(analogs |> filter { a: AnalogCandidate => listed(confirmed, a) } |>
            map { a: AnalogCandidate => a.confirmed("exist_reverse") } |> collectArray)
    }
}

func guarded(db: Db, client: BrandAnswers, crossCheck!: CrossCheck = catalogs(), reverseCheck!: ReverseCheck = reverses(),
    candidates!: ArrayList<AnalogCandidate> = defaultPairs(), guardAllBrands!: Bool = false, guardConfirmed!: Bool = false): Compatibility {
    verifyGeminiAnalogs(db, ANALOG_OEM, ANALOG_CAR, "Z94CB41AAER000000", candidates, crossCheck, reverseCheck, client: client,
        deadline: MonoTime.now() + Duration.second * 30, cache: false, guardAllBrands: guardAllBrands, guardConfirmed: guardConfirmed)
}

func tiers(compatibility: Compatibility): Array<String> {
    compatibility.kept.toArray() |> map { e: AnalogCandidate => "${e.brandName}|${e.confirmedTier ?? ""}" } |> collectArray
}

@Test
class AnalogGuardTest {
    var database = Option<Db>.None

    prop db: Db {
        get() { database.getOrThrow() }
    }

    @BeforeAll
    func prepare(): Unit {
        database = oemTestDb()
        setVariable("GEMINI_API_KEY", "test-key")
        removeVariable("ANALOG_REVERSE_CROSSLIST")
    }

    @AfterAll
    func restore(): Unit {
        removeVariable("GEMINI_API_KEY")
    }

    @TestCase
    func letsTheCatalogsDecideBeforePayingGemini(): Unit {
        let client = BrandAnswers()
        let reverseCalls = AtomicInt64(0)
        let both = guarded(db, client, crossCheck: catalogs(confirmed: [("CTR", "CKKK-45"), ("FEBEST", "0182-UZJ100")]),
            reverseCheck: reverses(calls: reverseCalls))
        @Expect(both.status, "verified")
        @Expect(tiers(both), ["CTR|carreta", "FEBEST|carreta"])
        @Expect(client.prompts.size + reverseCalls.load(), 0)
        let one = BrandAnswers().say("FEBEST", "0182-UZJ100")
        let partly = guarded(db, one, crossCheck: catalogs(confirmed: [("CTR", "CKKK-45")]))
        @Expect(one.prompts.size, 1)
        @Expect(one.prompts[0].contains("найди аналоги FEBEST по OEM номеру 58101-1GA00"), true)
        @Expect(tiers(partly), ["CTR|carreta", "FEBEST|gemini_web_grounded"])
        let fromMemory = guarded(db, BrandAnswers().say("FEBEST", "0182-UZJ100", grounded: false),
            crossCheck: catalogs(confirmed: [("CTR", "CKKK-45")]))
        @Expect(tiers(fromMemory), ["CTR|carreta"])
        @Expect(fromMemory.dropped[0].dropReason, Some("brand_and_part_number_not_found"))
        let alsoListed = BrandAnswers()
        @Expect(guarded(db, alsoListed, crossCheck: catalogs(alsoCarreta: true)).verifiedCount, 2)
        @Expect(alsoListed.prompts.size, 0)
    }

    @TestCase
    func vetoesOnlyOnARepeatedDifferentArticle(): Unit {
        let twice = BrandAnswers().say("CTR", "SOMETHING-ELSE-9").say("FEBEST", "0182-UZJ100").say("CTR", "SOMETHING-ELSE-9")
        let vetoed = guarded(db, twice)
        @Expect(tiers(vetoed), ["FEBEST|gemini_web_grounded"])
        @Expect(vetoed.dropped[0].dropReason, Some("gemini_article_differs_from_vendor"))
        @Expect(vetoed.dropped[0].geminiArticle, "SOMETHING-ELSE-9")
        let wavering = BrandAnswers().say("CTR", "SOMETHING-ELSE-9").say("CTR", "ANOTHER-THING-3")
        let kept = guarded(db, wavering, crossCheck: catalogs(rosskoOnly: true), candidates: ArrayList<AnalogCandidate>([pair("CTR", "CKKK-45")]))
        @Expect(wavering.prompts.size, 2)
        @Expect(tiers(kept), ["CTR|rossko"])
        let consistent = BrandAnswers().say("CTR", "SOMETHING-ELSE-9").say("CTR", "SOMETHING-ELSE-9")
        let rosskoVetoed = guarded(db, consistent, crossCheck: catalogs(rosskoOnly: true), candidates: ArrayList<AnalogCandidate>([pair("CTR", "CKKK-45")]))
        @Expect(rosskoVetoed.kept.size, 0)
        @Expect(rosskoVetoed.dropped[0].dropReason, Some("gemini_article_differs_from_vendor"))
        let suffix = BrandAnswers().say("BM", "FA4791").say("BM", "FA4791")
        let variant = guarded(db, suffix, crossCheck: catalogs(rosskoOnly: true), candidates: ArrayList<AnalogCandidate>([pair("BM", "FA 4791-C")]))
        @Expect(suffix.prompts.size, 1)
        @Expect(variant.guard["BM"].outcome, "agrees_variant")
        @Expect(tiers(variant), ["BM|rossko"])
        @Expect(guarded(db, BrandAnswers().say("BM", "FA4791"), candidates: ArrayList<AnalogCandidate>([pair("BM", "FA 4791-C")])).kept.size, 0)
    }

    @TestCase
    func trustsReverseLookupsAndContradictions(): Unit {
        let reverseFirst = guarded(db, BrandAnswers().say("CTR", "SOMETHING-ELSE-9").say("FEBEST", "0182-UZJ100").say("CTR", "SOMETHING-ELSE-9"),
            reverseCheck: reverses(confirmed: [("CTR", "CKKK-45")]))
        @Expect(tiers(reverseFirst).contains("CTR|exist_reverse"), true)
        @Expect(tiers(reverseFirst).contains("FEBEST|gemini_web_grounded"), true)
        setVariable("ANALOG_REVERSE_CROSSLIST", "off")
        let reverseCalls = AtomicInt64(0)
        guarded(db, BrandAnswers().say("CTR", "").say("FEBEST", ""), reverseCheck: reverses(calls: reverseCalls))
        @Expect(reverseCalls.load(), 0)
        removeVariable("ANALOG_REVERSE_CROSSLIST")
        let contradicted = BrandAnswers().say("FEBEST", "0182-UZJ100")
        let refuted = guarded(db, contradicted, crossCheck: catalogs(mismatched: [("CTR", "CKKK-45")]))
        @Expect(refuted.dropped.size, 1)
        @Expect(refuted.dropped[0].dropReason, Some("cross_list_brand_part_mismatch"))
        @Expect(contradicted.prompts.size, 1)
        let down: CrossCheck = { _: String, _: ArrayList<AnalogCandidate>, _: MonoTime => throw VendorError("carreta down", true) }
        let fallthrough = guarded(db, BrandAnswers().say("CTR", "CKKK-45").say("FEBEST", "0182-UZJ100"), crossCheck: down)
        @Expect(fallthrough.verifiedCount, 2)
        @Expect(tiers(fallthrough).toArray() |> all { t: String => t.endsWith("gemini_web_grounded") }, true)
    }

    @TestCase
    func batchesBrandsIntoFewSearches(): Unit {
        let once = BrandAnswers().say("CTR", "CKKK-45")
        guarded(db, once, candidates: ArrayList<AnalogCandidate>([pair("CTR", "CKKK-45"), pair("CTR", "CKKK-46"), pair("ctr", "CKKK-47")]))
        @Expect(once.prompts.size, 1)
        let together = BrandAnswers().say("CTR", "CKKK-45").say("FEBEST", "0182-UZJ100")
        @Expect(guarded(db, together).verifiedCount, 2)
        @Expect(together.prompts.size, 1)
        @Expect(together.prompts[0].contains("KIA RIO 2015 VIN номер: Z94CB41AAER000000 найди аналоги CTR, FEBEST по OEM номеру 58101-1GA00"), true)
        let many = ArrayList<AnalogCandidate>()
        let answers = BrandAnswers()
        for (i in 0..10) {
            many.add(pair("BRAND${i}", "P-${i}"))
            answers.say("BRAND${i}", "")
        }
        guarded(db, answers, candidates: many, guardAllBrands: true)
        @Expect(answers.prompts.size, 2)
        let capped = BrandAnswers()
        guarded(db, capped, candidates: many)
        @Expect(capped.prompts.size, 1)
        let advisory = BrandAnswers().say("CTR", "CKKK-99").say("FEBEST", "0182-UZJ100")
        let curated = guarded(db, advisory, crossCheck: catalogs(confirmed: [("CTR", "CKKK-45"), ("FEBEST", "0182-UZJ100")]),
            guardConfirmed: true, guardAllBrands: true)
        @Expect(curated.verifiedCount, 2)
        @Expect(curated.guard["FEBEST"].outcome, "confirmed_grounded")
    }

    @TestCase
    func picksOfferCandidatesRosskoFirstWithoutTheOriginal(): Unit {
        let offer = { source: String, brand: String, article: String =>
            let o = VendorOffer()
            o.source = source
            o.brand = brand
            o.article = article
            o
        }
        let (source, candidates) = selectPhase10OfferCandidates([offer("shatem", "FEBEST", "0182"), offer("rossko", "CTR", "CKKK-45"),
            offer("rossko", "KIA", "58101-1GA00"), offer("alatrade", "ctr", "ckkk 45")], ANALOG_OEM)
        @Expect(source, "all_vendors")
        @Expect(candidates.toArray() |> map { c: AnalogCandidate => c.brandName } |> collectArray, ["CTR", "FEBEST"])
        @Expect(createOriginalOnlyCompatibility(ANALOG_OEM, "").reason, "verification_unavailable")
    }

    @TestCase
    func readsPartSidesAndTypesFromRussianNames(): Unit {
        let front = PartQuery.of("стойка стабилизатора передняя левая")
        @Expect(rejectsOppositeSide(front, "Стойка стабилизатора задняя", JsonNull()), true)
        @Expect(rejectsOppositeSide(front, "Стойка стабилизатора передняя правая", JsonNull()), true)
        @Expect(rejectsOppositeSide(front, "Стойка стабилизатора", JsonNull()), false)
        let features = JsonValue.fromStr("[{\"name\": \"Ось установки\", \"value\": \"669\"}]")
        @Expect(rejectsOppositeSide(front, "Стойка стабилизатора", features), true)
        @Expect(matchesPartQuery(PartQuery.of("втулка стабилизатора"), "Втулка стабилизатора переднего", JsonNull()), true)
        @Expect(matchesPartQuery(PartQuery.of("втулка стабилизатора"), "Стойка стабилизатора", JsonNull()), false)
        @Expect(matchesPartQuery(PartQuery.of("стойка стабилизатора"), "/CL0255 Стойка стабилизатора", JsonNull()), true)
        @Expect(matchesPartQuery(PartQuery.of("сайлентблок рычага"), "Сайлентблок стабилизатора", JsonNull()), false)
        @Expect(matchesPartQuery(PartQuery.of("пыльник шруса"), "Пыльник амортизатора", JsonNull()), false)
        @Expect(normalizeSearchTerm("  Ёлка-Палка!! 12 "), "елка палка 12")
    }

    @TestCase
    func asksRosskoFirstOnlyWhenTheOriginalHasAnNsiPartId(): Unit {
        let names = { nsiPartId: String => crossListTiers(db, nsiPartId) |> map { tier: (String, CrossSearch) => tier[0] } |> collectArray }
        @Expect(names("NSIN0020218150"), ["rossko", "carreta", "exist"])
        @Expect(names(""), ["carreta", "exist"])
        @Expect(names(" - "), ["carreta", "exist"])
    }
}
