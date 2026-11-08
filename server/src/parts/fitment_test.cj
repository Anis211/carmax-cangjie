package carmax_server.parts

import std.collection.*
import std.env.*
import std.sort.*
import std.sync.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.util.*

let COROLLA = CarContext("vin_decoder", "TOYOTA", "COROLLA", 2010, "2ZR-FE", ["Дата выпуска: 04.2010"])
const COROLLA_VIN = "2T1BU4EE2AC384802"
const STABILIZER_LINK = "48820-02030"

func corollaTypes(): ArrayList<JsonObject> {
    jsonObjects(JsonValue.fromStr("[{\"name\": \"TOYOTA\", \"carModels\": [{\"name\": \"COROLLA\", \"beginDate\": \"2006-01-01T00:00:00Z\", \"endDate\": \"2013-12-01T00:00:00Z\", \"engines\": [\"1.4 D-4D\", \"1.6 1ZR-FE\", \"1.8 2ZR-FE\"]}]}]"))
}

func webSays(verdict: String, grounded!: Bool = false): WebFitment {
    let result = WebFitment()
    result.verdict = verdict
    result.grounded = grounded
    result
}

func gate(rosskoReason: String, web: WebFitment, posture!: String = "open"): FitmentGate {
    verifyOriginalPartFitment(STABILIZER_LINK, posture, { => FitmentVerdict(false, rosskoReason) }, { _: FitmentVerdict, _: MonoTime => web })
}

func onWeb(client: FakeGenAI, context!: ?CarContext = COROLLA): WebFitment {
    verifyFitmentOnWeb(STABILIZER_LINK, "стойка стабилизатора", context, COROLLA_VIN, None,
        MonoTime.now() + Duration.second * 20, client)
}

@Test
class FitmentCheckTest {
    @BeforeAll
    func prepare(): Unit {
        setVariable("GEMINI_API_KEY", "test-key")
        removeVariable("GEMINI_FITMENT_CHECK")
    }

    @AfterAll
    func restore(): Unit {
        removeVariable("GEMINI_API_KEY")
    }

    @TestCase
    func readsEngineCodesAndDisplacements(): Unit {
        @Expect(engineSignals("1.6 CVVT")[0].toArray(), ["1.6"])
        @Expect(engineSignals("1,8 L")[0].toArray(), ["1.8"])
        let codes = engineSignals("2.0 T-GDi HTRAC G4NA, G4NH 115 V6")[1].toArray()
        sort(codes)
        @Expect(codes, ["G4NA", "G4NH"])
        @Expect(engineSignals("1.8L")[1].size, 0)
        @Expect(engineSignals("бензин")[0].size + engineSignals("бензин")[1].size, 0)
        @Expect(engineStringsMatch("2ZR-FE", "2ZRFE"), true)
        @Expect(engineStringsMatch("1.8 2ZR-FE", "1.8"), true)
        @Expect(engineStringsMatch("2ZRFE", "2ZRFEBR"), true)
        @Expect(engineStringsMatch("2ZR-FE 1.8", "1.6 4ZZ-FE"), false)
        @Expect(engineStringsMatch("G4FC", "G4NA"), false)
        @Expect(engineStringsMatch("1.6", ""), false)
    }

    @TestCase
    func checksTheEngineOnlyWhenBothSidesNameOne(): Unit {
        let listed = matchCarTypesDetailed(corollaTypes(), ClientCar("TOYOTA", "COROLLA", 2010, engine: "2ZR-FE"))
        @Expect(listed.matched && listed.engineChecked && listed.engineMatched == Some(true), true)
        let wrong = matchCarTypesDetailed(corollaTypes(), ClientCar("TOYOTA", "COROLLA", 2010, engine: "1NZ-FE"))
        @Expect(wrong.reason, "engine_not_listed")
        @Expect(wrong.yearMatched, true)
        @Expect(wrong.engineListed.size, 3)
        @Expect(matchCarTypesDetailed(corollaTypes(), ClientCar("TOYOTA", "COROLLA", 2010)).engineChecked, false)
        let noEngines = jsonObjects(JsonValue.fromStr("[{\"name\": \"TOYOTA\", \"carModels\": [{\"name\": \"COROLLA\", \"beginDate\": \"2006-01-01T00:00:00Z\"}]}]"))
        @Expect(matchCarTypesDetailed(noEngines, ClientCar("TOYOTA", "COROLLA", 2010, engine: "2ZR-FE")).engineChecked, false)
        let late = matchCarTypesDetailed(corollaTypes(), ClientCar("TOYOTA", "COROLLA", 2020, engine: "2ZR-FE"))
        @Expect(late.reason, "year_out_of_range")
        @Expect(late.yearMatched || late.engineChecked, false)
    }

    @TestCase
    func asksTheSpecifiedQuestionAndFramesRosskoAsIncomplete(): Unit {
        @Expect(buildFitmentQuery(STABILIZER_LINK, COROLLA.descriptor, COROLLA_VIN),
            "48820-02030 проверь подходить ли эта оригинальная деталь на TOYOTA COROLLA 2010 2ZR-FE (Дата выпуска: 04.2010) VIN номер 2T1BU4EE2AC384802")
        let prompt = buildFitmentPrompt(STABILIZER_LINK, "стойка стабилизатора", COROLLA, COROLLA_VIN,
            FitmentVerdict(false, "cartypes_year_out_of_range"))
        for (expected in ["cartypes_year_out_of_range", "заведомо неполная", "НЕ доказывает", "Проверь это самостоятельно."]) {
            @Expect(prompt.contains(expected), true)
        }
    }

    @TestCase
    func readsOnlyARealBooleanAsAVerdict(): Unit {
        let client = FakeGenAI().answer("{\"fits\": true}")
        @Expect(onWeb(client).verdict, "fits")
        @Expect(client.requests[0].googleSearch, true)
        @Expect(onWeb(FakeGenAI().answer("{\"fits\": false}")).verdict, "not_fits")
        for (payload in ["{\"fits\": \"unknown\"}", "{\"fits\": null}", "{\"confidence\": \"high\"}"]) {
            let result = onWeb(FakeGenAI().answer(payload))
            @Expect(result.verdict, "unknown")
            @Expect(result.applied, false)
        }
        @Expect(onWeb(FakeGenAI().fail()).verdict, "unknown")
        @Expect(onWeb(FakeGenAI().answer("not json")).verdict, "unknown")
        let silent = FakeGenAI().answer("{\"fits\": true}")
        setVariable("GEMINI_FITMENT_CHECK", "off")
        @Expect(onWeb(silent).skipped, "disabled")
        removeVariable("GEMINI_FITMENT_CHECK")
        removeVariable("GEMINI_API_KEY")
        @Expect(onWeb(silent).skipped, "not_configured")
        setVariable("GEMINI_API_KEY", "test-key")
        @Expect(onWeb(silent, context: CarContext("x", "", "", None, "", [])).skipped, "no_car_context")
        @Expect(silent.requests.size, 0)
    }

    @TestCase
    func decidesLikeCarMaxsMatrix(): Unit {
        let webCalls = AtomicInt64(0)
        let confirmed = verifyOriginalPartFitment(STABILIZER_LINK, "open", { => FitmentVerdict(true, "cartypes_confirmed") },
            { _: FitmentVerdict, _: MonoTime =>
                webCalls.fetchAdd(1)
                webSays("not_fits")
            })
        @Expect(confirmed.decision, "rossko_confirmed")
        @Expect(webCalls.load(), 0)
        @Expect(gate("cartypes_year_out_of_range", webSays("fits")).decision, "web_override_rossko")
        @Expect(gate("productcard_unavailable", webSays("fits"), posture: "closed").decision, "web_fits_ungrounded")
        @Expect(gate("productcard_unavailable", webSays("fits", grounded: true), posture: "closed").applicable, true)
        @Expect(gate("cartypes_year_out_of_range", webSays("not_fits")).decision, "both_reject")
        @Expect(gate("client_car_unavailable", webSays("not_fits")).decision, "web_only_reject_kept_open")
        @Expect(gate("client_car_unavailable", webSays("not_fits"), posture: "closed").decision, "web_only_reject")
        for (abstention in ["missing_guid", "productcard_unavailable", "productcard_malformed", "cartypes_invalid_client_car",
            "cartypes_abbreviated_evidence", "cartypes_malformed_date"]) {
            @Expect(gate(abstention, webSays("not_fits")).applicable, true)
        }
        for (rejection in ["cartypes_make_not_found", "cartypes_model_not_found", "cartypes_year_out_of_range", "cartypes_engine_not_listed"]) {
            @Expect(gate(rejection, webSays("not_fits")).decision, "both_reject")
        }
        @Expect(gate("productcard_unavailable", webSays("unknown")).decision, "unresolved_kept_open")
        @Expect(gate("productcard_unavailable", webSays("unknown"), posture: "closed").decision, "unresolved_failed_closed")
        let vinListed = verifyOriginalPartFitment(STABILIZER_LINK, "closed", { => throw AiError(0, "must not run") },
            { _: FitmentVerdict, _: MonoTime => throw AiError(0, "must not run") }, vinCatalogConfirmed: true)
        @Expect(vinListed.decision, "vin_catalog_confirmed")
        let skipped = verifyOriginalPartFitment(STABILIZER_LINK, "open", { => FitmentVerdict(false, "productcard_malformed") },
            { _: FitmentVerdict, _: MonoTime => webSays("fits") }, shouldAskWeb: { _: FitmentVerdict => false })
        @Expect(skipped.decision, "web_not_asked")
    }

    @TestCase
    func boundsTheWebCallAndHandsItTheRosskoEvidence(): Unit {
        let ceiling = MonoTime.now() + Duration.second
        let seen = ArrayList<MonoTime>()
        let evidence = ArrayList<String>()
        verifyOriginalPartFitment(STABILIZER_LINK, "open", { => FitmentVerdict(false, "cartypes_engine_not_listed") },
            { rossko: FitmentVerdict, deadline: MonoTime =>
                seen.add(deadline)
                evidence.add(rossko.reason)
                webSays("unknown")
            }, webDeadline: ceiling)
        @Expect(seen[0] <= ceiling, true)
        @Expect(evidence[0], "cartypes_engine_not_listed")
        verifyOriginalPartFitment(STABILIZER_LINK, "open", { => FitmentVerdict(false, "productcard_unavailable") },
            { _: FitmentVerdict, deadline: MonoTime =>
                seen.add(deadline)
                webSays("fits")
            })
        @Expect(seen[1] > MonoTime.now() + Duration.second, true)
        let derived = clientCarFromContext(COROLLA).getOrThrow()
        @Expect(derived.engine, "2ZR-FE")
    }
}
