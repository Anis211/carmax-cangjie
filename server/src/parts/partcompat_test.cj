package carmax_server.parts

import std.collection.*
import std.env.*
import std.sync.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import carmax_server.ai.*
import carmax_server.storage.*
import carmax_server.util.*
import stdx.encoding.json.*

let RIO_III = CarContext("vin_decoder", "KIA", "RIO III", 2015, "G4FC 1.6", ["Двигатель: G4FC 1.6", "КПП: AT"])
const PADS = "колодки передние"

func rosskoSays(reason: String, calls!: AtomicInt64 = AtomicInt64(0)): (?ClientCar) -> FitmentVerdict {
    { _: ?ClientCar =>
        calls.fetchAdd(1)
        FitmentVerdict(reason == "cartypes_confirmed", reason)
    }
}

func neverAsked(): (FitmentVerdict, MonoTime) -> WebFitment {
    { _: FitmentVerdict, _: MonoTime => throw AiError(0, "web must not be asked") }
}

func analogOffer(brand: String, article: String, name!: String = ""): VendorOffer {
    let offer = VendorOffer()
    offer.brand = brand
    offer.article = article
    offer.name = name
    offer
}

func brands(offers: ArrayList<VendorOffer>): Array<String> {
    offers.toArray() |> map { o: VendorOffer => o.brand } |> collectArray
}

func threeAnalogs(): Array<VendorOffer> {
    [analogOffer("CTR", "CKKK-45"), analogOffer("FEBEST", "0182-UZJ"), analogOffer("SAT", "ST-58101")]
}

@Test
class PartCompatibilityTest {
    var database = Option<Db>.None

    prop db: Db {
        get() { database.getOrThrow() }
    }

    @BeforeAll
    func prepare(): Unit {
        database = oemTestDb()
    }

    @BeforeEach
    func reset(): Unit {
        setVariable("GEMINI_API_KEY", "test-key")
        for (name in ["GEMINI_COMPAT_MODE", "GEMINI_COMPAT_MIN_PERCENT", "GEMINI_ANALOG_COMPAT_MIN_PERCENT"]) {
            removeVariable(name)
        }
    }

    @AfterAll
    func restore(): Unit {
        removeVariable("GEMINI_API_KEY")
    }

    func score(client: FakeGenAI, guid!: String = "", fitment!: (?ClientCar) -> FitmentVerdict = rosskoSays("missing_guid"),
        web!: (FitmentVerdict, MonoTime) -> WebFitment = neverAsked(), context!: CarContext = RIO_III): CompatScore {
        scorePartCompatibility(db, context, PADS, "58101-1GA00", guid, client, fitment, web, cache: false)
    }

    @TestCase
    func readsThresholdsAndBuildsPrompts(): Unit {
        @Expect(minCompatPercent(), 70)
        @Expect(minAnalogCompatPercent(), 60)
        setVariable("GEMINI_COMPAT_MIN_PERCENT", "85")
        @Expect(minCompatPercent(), 85)
        setVariable("GEMINI_COMPAT_MIN_PERCENT", "150")
        @Expect(minCompatPercent(), 70)
        let prompt = buildPartCompatibilityPrompt(RIO_III, PADS, "58101-1GA00", "")
        for (expected in ["KIA", "RIO III", "2015", "G4FC 1.6", "Двигатель: G4FC 1.6", "58101-1GA00"]) {
            @Expect(prompt.contains(expected), true)
        }
        let analogPrompt = buildAnalogCompatibilityPrompt(RIO_III, PADS, "58101-1GA00",
            [analogOffer("CTR", "CKKK-45", name: "Колодки"), analogOffer("FEBEST", "0182-UZJ")])
        @Expect(analogPrompt.contains("0) CTR | CKKK-45 | Колодки"), true)
        @Expect(analogPrompt.contains("1) FEBEST | 0182-UZJ"), true)
    }

    @TestCase
    func letsRosskoDecideBeforeTheModel(): Unit {
        let silent = FakeGenAI().answer("{\"percent\": 5}")
        let confirmed = score(silent, guid: "NSI12345", fitment: rosskoSays("cartypes_confirmed"))
        @Expect((confirmed.verdict, confirmed.percent, confirmed.source) == ("confirmed", Some(100), "rossko_cartypes"), true)
        @Expect(silent.requests.size, 0)
        let unknownWeb: (FitmentVerdict, MonoTime) -> WebFitment = { _: FitmentVerdict, _: MonoTime => WebFitment.unknown("call_failed") }
        let rejected = score(FakeGenAI(), guid: "NSI12345", fitment: rosskoSays("cartypes_model_not_found"), web: unknownWeb)
        @Expect((rejected.verdict, rejected.percent, rejected.source) == ("rejected", Some(0), "rossko_cartypes"), true)
        let couldNotCheck = FakeGenAI().answer("{\"percent\": 90}").answer("{\"percent\": 88, \"vehicleIsListed\": true}")
        let fallthrough = score(couldNotCheck, guid: "NSI12345", fitment: rosskoSays("productcard_unavailable"))
        @Expect(fallthrough.source, "gemini_agreement")
        @Expect(fallthrough.verdict, "likely_compatible")
        @Expect(couldNotCheck.requests.size, 2)
        let webSaysFits: (FitmentVerdict, MonoTime) -> WebFitment = { _: FitmentVerdict, _: MonoTime =>
            let web = WebFitment()
            web.verdict = "fits"
            web.reason = "listed for 2007-2013 Corolla"
            web
        }
        @Expect(score(FakeGenAI(), guid: "NSI1", fitment: rosskoSays("cartypes_year_out_of_range"), web: webSaysFits).source, "gemini_web_fitment")
        let webSaysNo: (FitmentVerdict, MonoTime) -> WebFitment = { _: FitmentVerdict, _: MonoTime =>
            let web = WebFitment()
            web.verdict = "not_fits"
            web
        }
        @Expect(score(FakeGenAI(), guid: "NSI1", fitment: rosskoSays("cartypes_year_out_of_range"), web: webSaysNo).source, "rossko_cartypes_and_web")
    }

    @TestCase
    func needsBothFramingsToAgree(): Unit {
        let split = score(FakeGenAI().answer("{\"percent\": 15, \"reason\": \"designed for Optima\"}")
            .answer("{\"percent\": 90, \"vehicleIsListed\": true}"))
        @Expect((split.verdict, split.source) == ("inconclusive", "gemini_disagreement"), true)
        let low = score(FakeGenAI().answer("{\"percent\": 10}").answer("{\"percent\": 25, \"vehicleIsListed\": false}"))
        @Expect((low.verdict, low.percent) == ("likely_incompatible", Some(18)), true)
        let high = score(FakeGenAI().answer("{\"percent\": 95}").answer("{\"percent\": 85, \"vehicleIsListed\": true}"))
        @Expect((high.verdict, high.percent) == ("likely_compatible", Some(90)), true)
        let single = score(FakeGenAI().answer("{\"percent\": 5}").fail())
        @Expect((single.verdict, single.source) == ("inconclusive", "gemini_single_opinion"), true)
        let clamped = FakeGenAI().answer("{\"percent\": 130.7}").answer("{\"percent\": 99}")
        @Expect(score(clamped).percent, Some(100))
        @Expect(clamped.requests[0].googleSearch, false)
        @Expect(clamped.requests[0].temperature, Some(0.0))
        for (junk in ["nope", "{\"a\": 1}"]) {
            let result = score(FakeGenAI().answer(junk).answer(junk))
            @Expect((result.applied, result.percent, result.skipped) == (false, None<Int64>, "no_usable_opinion"), true)
        }
        @Expect(score(FakeGenAI().fail().fail()).skipped, "no_usable_opinion")
    }

    @TestCase
    func staysInertWithoutACarAKeyOrWhenOff(): Unit {
        let unused = FakeGenAI().answer("{\"percent\": 90}")
        @Expect(score(unused, context: CarContext("x", "", "", None, "", [])).skipped, "no_car_context")
        @Expect(unused.requests.size, 0)
        setVariable("GEMINI_COMPAT_MODE", "off")
        @Expect(score(FakeGenAI()).skipped, "mode_off")
        removeVariable("GEMINI_COMPAT_MODE")
        removeVariable("GEMINI_API_KEY")
        @Expect(score(FakeGenAI()).skipped, "not_configured")
    }

    @TestCase
    func cachesAnAppliedVerdictPerCarAndNumber(): Unit {
        let first = FakeGenAI().answer("{\"percent\": 95}").answer("{\"percent\": 85}")
        let cachedContext = CarContext("vin_decoder", "KIA", "RIO III", 2016, "G4FC", [])
        scorePartCompatibility(db, cachedContext, PADS, "58101-1GA00", "", first, rosskoSays("missing_guid"), neverAsked())
        let second = FakeGenAI()
        let hit = scorePartCompatibility(db, cachedContext, PADS, "58101 1GA00", "", second, rosskoSays("missing_guid"), neverAsked())
        @Expect(hit.verdict, "likely_compatible")
        @Expect(second.requests.size, 0)
    }

    @TestCase
    func dropsOnlyAnalogsScoredBelowTheThreshold(): Unit {
        let client = FakeGenAI().answer("{\"results\": [{\"index\": 0, \"percent\": 95}, {\"index\": 1, \"percent\": 20}, {\"index\": 2, \"percent\": 75}]}")
        let result = scoreAnalogsCompatibility(RIO_III, PADS, "58101-1GA00", threeAnalogs(), client)
        @Expect(result.applied, true)
        @Expect(result.droppedCount, 1)
        @Expect(brands(result.offers), ["CTR", "SAT"])
        let omitted = scoreAnalogsCompatibility(RIO_III, PADS, "58101-1GA00", threeAnalogs(), FakeGenAI().answer("{\"results\": [{\"index\": 1, \"percent\": 10}]}"))
        @Expect(brands(omitted.offers), ["CTR", "SAT"])
        let once = FakeGenAI().answer("{\"results\": []}")
        scoreAnalogsCompatibility(RIO_III, PADS, "58101-1GA00", threeAnalogs(), once)
        @Expect(once.requests.size, 1)
        for (client in [FakeGenAI().fail(), FakeGenAI().answer("not json"), FakeGenAI().answer("{\"nope\": true}")]) {
            let failed = scoreAnalogsCompatibility(RIO_III, PADS, "58101-1GA00", threeAnalogs(), client)
            @Expect((failed.applied, failed.droppedCount, failed.offers.size) == (false, 0, 3), true)
        }
    }

    @TestCase
    func honoursAdvisoryModeThresholdsAndBatches(): Unit {
        setVariable("GEMINI_COMPAT_MODE", "advisory")
        let advisory = scoreAnalogsCompatibility(RIO_III, PADS, "58101-1GA00", threeAnalogs(),
            FakeGenAI().answer("{\"results\": [{\"index\": 0, \"percent\": 5}, {\"index\": 1, \"percent\": 99}]}"))
        @Expect((advisory.offers.size, advisory.applied, advisory.scoredCount) == (3, false, 2), true)
        removeVariable("GEMINI_COMPAT_MODE")
        setVariable("GEMINI_ANALOG_COMPAT_MIN_PERCENT", "90")
        let strict = scoreAnalogsCompatibility(RIO_III, PADS, "58101-1GA00", threeAnalogs(),
            FakeGenAI().answer("{\"results\": [{\"index\": 0, \"percent\": 95}, {\"index\": 1, \"percent\": 30}]}"))
        @Expect(brands(strict.offers), ["CTR", "SAT"])
        let unsure = scoreAnalogsCompatibility(RIO_III, PADS, "58101-1GA00", threeAnalogs(),
            FakeGenAI().answer("{\"results\": [{\"index\": 1, \"percent\": 55}]}"))
        @Expect(unsure.offers.size, 3)
        let listed = threeAnalogs()
        listed[1].compatibility = jsonObjectOf([("status", JsonString("verified")), ("tier", JsonString("carreta"))])
        let catalogBacked = scoreAnalogsCompatibility(RIO_III, PADS, "58101-1GA00", listed,
            FakeGenAI().answer("{\"results\": [{\"index\": 1, \"percent\": 5}]}"))
        @Expect(catalogBacked.offers.size, 3)
        removeVariable("GEMINI_ANALOG_COMPAT_MIN_PERCENT")
        let many = ArrayList<VendorOffer>()
        for (i in 0..21) {
            many.add(analogOffer("B${i}", "A${i}"))
        }
        let batched = FakeGenAI().answer("{\"results\": []}").answer("{\"results\": []}")
        let split = scoreAnalogsCompatibility(RIO_III, PADS, "58101-1GA00", many.toArray(), batched)
        @Expect(batched.requests.size, 2)
        @Expect((split.batches, split.offers.size, split.unverifiedCount) == (2, 21, 21), true)
    }

    func manyAnalogs(count: Int64): Array<VendorOffer> {
        (0..count) |> map { i: Int64 => analogOffer("B${i}", "A${i}") } |> collectArray
    }

    @TestCase
    func scoresEveryBatchAndMapsVerdictsToGlobalIndexes(): Unit {
        let client = FakeGenAI().answer("{\"results\": [{\"index\": 3, \"percent\": 10}, {\"index\": 4, \"percent\": 95}]}")
            .answer("{\"results\": [{\"index\": 2, \"percent\": 10}, {\"index\": 0, \"percent\": 90}]}")
        let result = scoreAnalogsCompatibility(RIO_III, PADS, "58101-1GA00", manyAnalogs(25), client)
        @Expect(client.requests.size, 2)
        @Expect((result.batches, result.droppedCount, result.scoredCount, result.unverifiedCount) == (2, 2, 4, 21), true)
        @Expect(brands(result.offers).contains("B3") || brands(result.offers).contains("B22"), false)
        @Expect(brands(result.offers).contains("B2") && brands(result.offers).contains("B20"), true)
        @Expect(result.scores.get(22).map { s: (Int64, String) => s[0] }, Some(10))
        @Expect(result.scores.contains(2), false)
    }

    @TestCase
    func keepsAFailedBatchAndStopsAtTheDeadline(): Unit {
        let failedFirst = FakeGenAI().fail().answer("{\"results\": [{\"index\": 0, \"percent\": 10}]}")
        let partial = scoreAnalogsCompatibility(RIO_III, PADS, "58101-1GA00", manyAnalogs(25), failedFirst)
        @Expect((partial.offers.size, partial.droppedCount, partial.applied) == (24, 1, true), true)
        @Expect(brands(partial.offers).contains("B20"), false)
        let late = FakeGenAI()
        let expired = scoreAnalogsCompatibility(RIO_III, PADS, "58101-1GA00", manyAnalogs(25), late,
            deadline: MonoTime.now() - Duration.millisecond)
        @Expect((late.requests.size, expired.offers.size, expired.skipped, expired.unverifiedCount) == (0, 25, "deadline", 25), true)
        let small = FakeGenAI().answer("{\"results\": []}")
        @Expect(scoreAnalogsCompatibility(RIO_III, PADS, "58101-1GA00", manyAnalogs(20), small).batches, 1)
        @Expect(small.requests.size, 1)
    }

    func plugs(): Array<VendorOffer> {
        [analogOffer("NGK", "LZKR6B-10E", name: "Свеча"), analogOffer("DENSO", "XU20HDR9", name: "Свеча"),
            analogOffer("BOSCH", "0242129515", name: "Свеча")]
    }

    @TestCase
    func storesScoresPerCarAndOemForTheRightOffer(): Unit {
        db.exec("truncate ai_cache")
        let cache = AnalogScoreCache(RIO_III, "18855-10061", db)
        let offers = plugs()
        cache.write([(offers[1], (45, "другой двигатель")), (offers[2], (20, "не подходит"))])
        let read = cache.read(offers)
        @Expect(read.contains(0), false)
        @Expect(read.get(1).map { s: (Int64, String) => s == (45, "другой двигатель") }, Some(true))
        @Expect(read.contains(2), false)
        @Expect(AnalogScoreCache(CarContext("vin_decoder", "KIA", "CEED", 2015, "G4FC 1.6", []), "18855-10061", db).read([offers[1]]).isEmpty(), true)
        AnalogScoreCache(CarContext("", "", "", None, "", []), "", db).write([(offers[0], (90, ""))])
        AnalogScoreCache(RIO_III, "", db).write([(offers[0], (90, ""))])
        @Expect(db.json("select count(*) from ai_cache", []).asInt().getValue(), 1)
    }

    @TestCase
    func asksOnlyAboutUnscoredOffersAndMapsRowsBack(): Unit {
        db.exec("truncate ai_cache")
        let cache = AnalogScoreCache(RIO_III, "18855-10061", db)
        let offers = plugs()
        cache.write([(offers[0], (95, ""))])
        let client = FakeGenAI().answer("{\"results\": [{\"index\": 0, \"percent\": 20, \"reason\": \"не тот двигатель\"}, {\"index\": 1, \"percent\": 90}]}")
        let result = scoreAnalogsCompatibility(RIO_III, "Свеча", "18855-10061", offers, client, scoreCache: cache)
        let prompt = match (client.requests[0].parts[0]) { case Text(text) => text; case _ => "" }
        @Expect(prompt.contains("LZKR6B-10E"), false)
        @Expect(brands(result.offers), ["NGK", "BOSCH"])
        @Expect(result.source, "gemini+cache")
        @Expect(cache.read([offers[1]]).isEmpty(), true)
    }

    @TestCase
    func answersAFullyScoredSetWithoutAModelCall(): Unit {
        db.exec("truncate ai_cache")
        let cache = AnalogScoreCache(RIO_III, "18855-10061", db)
        let offers = plugs()
        cache.write([(offers[0], (95, "")), (offers[1], (45, "")), (offers[2], (90, ""))])
        let client = FakeGenAI()
        let first = scoreAnalogsCompatibility(RIO_III, "Свеча", "18855-10061", offers, client, scoreCache: cache)
        let second = scoreAnalogsCompatibility(RIO_III, "Свеча", "18855-10061", offers, client, scoreCache: cache)
        @Expect(client.requests.size, 0)
        @Expect(brands(first.offers), brands(second.offers))
        @Expect(brands(first.offers), ["NGK", "DENSO", "BOSCH"])
        @Expect(first.source, "cache")
    }

    @TestCase
    func fallsBackToCachedScoresWhenTheModelFails(): Unit {
        db.exec("truncate ai_cache")
        let cache = AnalogScoreCache(RIO_III, "18855-10061", db)
        let offers = plugs()
        cache.write([(offers[1], (45, ""))])
        let result = scoreAnalogsCompatibility(RIO_III, "Свеча", "18855-10061", offers, FakeGenAI().fail(), scoreCache: cache)
        @Expect((result.source, result.droppedCount) == ("cache", 0), true)
        @Expect(brands(result.offers), ["NGK", "DENSO", "BOSCH"])
    }
}
