package carmax_server.parts

import std.collection.*
import std.env.*
import std.fs.*
import std.sync.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.storage.*
import carmax_server.util.*

class FakeGenAI <: GenAI {
    let lock = Mutex()
    let replies = ArrayList<?GenResponse>()
    let requests = ArrayList<GenRequest>()

    public func generate(request: GenRequest): GenResponse {
        let next = synchronized(lock) {
            requests.add(request)
            if (MonoTime.now() >= request.deadline) {
                throw AiError(0, "deadline_exceeded")
            }
            if (replies.isEmpty()) { None<GenResponse> } else { replies.remove(at: 0) }
        }
        match (next) {
            case Some(reply) => reply
            case None => throw AiError(503, "503 unavailable")
        }
    }

    func answer(payload: String, grounded!: Bool = true): FakeGenAI {
        let reply = GenResponse()
        reply.text = payload
        if (grounded) {
            reply.searchQueries.add("kia rio oem")
            reply.sources.add(("KIA", "https://parts.kia.com/x"))
            reply.sources.add(("Exist", "https://www.exist.ru/y"))
        }
        replies.add(reply)
        this
    }

    func fail(): FakeGenAI {
        replies.add(None)
        this
    }
}

let KIA_RIO_CONTEXT = CarContext("vin_decoder", "KIA", "RIO", 2015, "", [])
const KIA_VIN = "Z94CB41AAER000000"
const BRAKE_PADS = "колодки передние"

func oemTestDb(): Db {
    let db = Db(getVariable("TEST_DATABASE_URL") ?? "postgresql://carmax:carmax@localhost:5432/carmax_cj_test")
    db.exec("set client_min_messages = warning; create schema if not exists oem_test; set search_path to oem_test; ${String.fromUtf8(File.readFrom("db/schema.sql"))}")
    db.exec("truncate ai_cache")
    db
}

func recovered(db: Db, client: FakeGenAI, deadline!: MonoTime = MonoTime.now() + Duration.second * 20): (?OemResult, JsonObject) {
    recoverOemViaGemini(db, KIA_RIO_CONTEXT, KIA_VIN, BRAKE_PADS, client, deadline: deadline, cache: false)
}

func rejected(diagnostics: JsonObject): String {
    match (diagnostics.get("rejected")) {
        case Some(text: JsonString) => text.getValue()
        case _ => "null"
    }
}

@Test
class OemFallbackTest {
    var database = Option<Db>.None

    prop db: Db {
        get() { database.getOrThrow() }
    }

    @BeforeAll
    func prepare(): Unit {
        database = oemTestDb()
        setVariable("GEMINI_API_KEY", "test-key")
        removeVariable("GENAI_PROVIDER")
    }

    @AfterAll
    func restore(): Unit {
        removeVariable("GEMINI_API_KEY")
    }

    @TestCase
    func readsJsonAndGroundingLikeCarMax(): Unit {
        @Expect(jsonText(extractJson("{\"oem\":\"A1\"}"), "oem"), "A1")
        @Expect(jsonText(extractJson("```json\n{\"oem\":\"A2\"}\n```"), "oem"), "A2")
        @Expect(jsonText(extractJson("Here you go: {\"oem\":\"A3\"} -- hope that helps"), "oem"), "A3")
        @Expect(try { extractJson("no json here").toString() } catch (e: AiError) { e.message }, "Gemini did not return valid JSON.")
        let client = FakeGenAI().answer("{}")
        let response = client.generate(GenRequest("x"))
        @Expect(groundingDomains(response).toArray(), ["parts.kia.com", "exist.ru"])
        @Expect(buildCarDescriptor("KIA", "RIO III", 2015, "G4FC", ["Двигатель: G4FC 1.6"]), "KIA RIO III 2015 G4FC (Двигатель: G4FC 1.6)")
        @Expect(buildCarDescriptor("KIA", "RIO", None, "", []), "KIA RIO")
    }

    @TestCase
    func resolvesTheCarFromTheVinThenTheSavedCar(): Unit {
        let vinCar = JsonValue.fromStr("{\"brand\": \"KIA\", \"name\": \"RIO III\", \"attributes\": [{\"key\": \"model_year\", \"value\": \"2015\"}, {\"key\": \"engine\", \"value\": \"G4FC 1.6\", \"name\": \"Двигатель\"}, {\"key\": \"transmission\", \"value\": \"AT\", \"name\": \"КПП\"}]}").asObject()
        let fromVin = resolveCarContext(vinCar, [], KIA_VIN)
        @Expect(fromVin.source, "vin_decoder")
        @Expect(fromVin.year, Some(2015))
        @Expect(fromVin.engine, "G4FC 1.6")
        @Expect(fromVin.descriptor.contains("KIA RIO III 2015"), true)
        let noYear = resolveCarContext(JsonValue.fromStr("{\"brand\": \"KIA\", \"name\": \"RIO\", \"attributes\": []}").asObject(), [], "")
        @Expect(noYear.year, None<Int64>)
        @Expect(noYear.descriptor, "KIA RIO")
        let saved = [JsonValue.fromStr("{\"vin\": \"OTHERVIN000000000\", \"make\": \"BMW\", \"model\": \"X5\"}").asObject(),
            JsonValue.fromStr("{\"vin\": \"z94cb41aaer000000\", \"make\": \"KIA\", \"model\": \"RIO\", \"year\": 2016, \"engine\": \"G4FA\"}").asObject()]
        let fromProfile = resolveCarContext(None, saved, KIA_VIN)
        @Expect(fromProfile.source, "profile")
        @Expect(fromProfile.year, Some(2016))
        @Expect(try { resolveCarContext(None, [], "").source } catch (_: CarDetailsNeeded) { "needs_car_details" }, "needs_car_details")
        @Expect(clientCarFromContext(KIA_RIO_CONTEXT)?.year, Some(2015))
        @Expect(clientCarFromContext(CarContext("x", "KIA", "RIO", None, "", [])).isNone(), true)
    }

    @TestCase
    func recoversAGroundedArticleShapedNumber(): Unit {
        let client = FakeGenAI().answer("{\"oem\": \"58101-1GA00\", \"confidence\": \"high\", \"part\": \"brake pads\"}")
        let (result, diagnostics) = recovered(db, client)
        @Expect(result?.oem, Some("58101-1GA00"))
        @Expect(result?.normalizedOem, Some("581011GA00"))
        @Expect(result?.confidence, Some("high"))
        @Expect(result?.grounded, Some(true))
        @Expect(rejected(diagnostics), "null")
        let request = client.requests[0]
        @Expect(request.googleSearch, true)
        @Expect(request.temperature, Some(0.1))
        @Expect(match (request.parts[0]) { case Text(prompt) => prompt.contains("Найди мне OEM номер колодки передние на машину KIA RIO 2015 VIN номер Z94CB41AAER000000"); case _ => false }, true)
        let (ungrounded, _) = recovered(db, FakeGenAI().answer("{\"oem\": \"58101-1GA00\", \"confidence\": \"high\"}", grounded: false))
        @Expect(ungrounded?.grounded, Some(false))
    }

    @TestCase
    func explainsEveryWayItCanComeBackEmpty(): Unit {
        @Expect(rejected(recovered(db, FakeGenAI().answer("{\"oem\": \"front brake pads\"}"))[1]), "syntax")
        let declined = recovered(db, FakeGenAI().answer("{\"oem\": \"\", \"neededInfo\": \"engine code\"}"))[1]
        @Expect(rejected(declined), "no_oem_returned")
        @Expect(jsonText(declined, "neededInfo"), "engine code")
        @Expect(declined.containsKey("notApplicableReason"), false)
        let absent = recovered(db, FakeGenAI().answer("{\"oem\": \"\", \"partNotApplicable\": true, \"notApplicableReason\": \"На этой машине стойки стабилизатора есть только спереди.\"}"))[1]
        @Expect(rejected(absent), "part_not_applicable")
        @Expect(jsonText(absent, "notApplicableReason"), "На этой машине стойки стабилизатора есть только спереди.")
        @Expect(rejected(recovered(db, FakeGenAI().fail())[1]), "call_failed")
        @Expect(rejected(recovered(db, FakeGenAI().answer("I could not find it, sorry."))[1]), "unparseable")
        @Expect(rejected(recovered(db, FakeGenAI().answer("{}"), deadline: MonoTime.now())[1]), "deadline_exceeded")
        removeVariable("GEMINI_API_KEY")
        let unconfigured = FakeGenAI().answer("{\"oem\": \"58101-1GA00\"}")
        @Expect(rejected(recovered(db, unconfigured)[1]), "not_configured")
        @Expect(unconfigured.requests.size, 0)
        setVariable("GEMINI_API_KEY", "test-key")
    }

    @TestCase
    func cachesAnAnswerPerCarAndPart(): Unit {
        let first = FakeGenAI().answer("{\"oem\": \"58101-1GA00\"}")
        recoverOemViaGemini(db, KIA_RIO_CONTEXT, KIA_VIN, BRAKE_PADS, first)
        let second = FakeGenAI()
        let (cached, diagnostics) = recoverOemViaGemini(db, KIA_RIO_CONTEXT, KIA_VIN, "  Колодки   ПЕРЕДНИЕ ", second)
        @Expect(cached?.oem, Some("58101-1GA00"))
        @Expect(cached?.cached, Some(true))
        @Expect(jsonTruthy(diagnostics.get("cached")), true)
        @Expect(second.requests.size, 0)
    }

    @TestCase
    func searchesCandidatesWithThePrimaryNumberFirst(): Unit {
        let client = FakeGenAI().answer("{\"oem\": \"58101-1GA00\"}")
            .answer("{\"candidates\": [{\"oem\": \"581011GA00\"}, {\"oem\": \"58101-1RA00\", \"superseded\": true}, {\"oem\": \"pads\"}], \"neededInfo\": \"\"}")
        let (candidates, diagnostics) = searchOemCandidates(db, CarContext("vin_decoder", "KIA", "RIO", 2014, "", []), KIA_VIN, BRAKE_PADS, client)
        @Expect(candidates.toArray() |> map { c: OemCandidate => c.oem } |> collectArray, ["58101-1GA00", "58101-1RA00"])
        @Expect(candidates[0].source, "gemini_primary")
        @Expect(candidates[1].superseded, true)
        @Expect(jsonTruthy(diagnostics.get("grounded")), true)
        let sweepDown = FakeGenAI().answer("{\"oem\": \"58101-1GA00\"}").fail()
        let (onlyPrimary, failed) = searchOemCandidates(db, CarContext("vin_decoder", "KIA", "RIO", 2013, "", []), KIA_VIN, BRAKE_PADS, sweepDown)
        @Expect(onlyPrimary.size, 1)
        @Expect(rejected(failed), "call_failed")
    }

    @TestCase
    func writesTheCustomerMessagesInRussian(): Unit {
        let message = buildPartNotOnVehicleMessage("Задних стоек стабилизатора на этой машине нет — сзади стабилизатор крепится напрямую.")
        @Expect(message.contains("Задних стоек стабилизатора на этой машине нет"), true)
        @Expect(message.contains("Напишите, пожалуйста"), true)
        @Expect(buildPartNotOnVehicleMessage("Такой детали\n  здесь нет.").contains("Такой детали здесь нет."), true)
        for (unusable in ["", "   ", "This car has no rear stabilizer links.", "Нет. ${"очень " * 120}"]) {
            @Expect(buildPartNotOnVehicleMessage(unusable).contains("конструкцией не предусмотрена"), true)
        }
        @Expect(buildNeedsPartDetailsMessage("нужен код двигателя").contains("продолжу поиск"), true)
        @Expect(buildNeedsPartDetailsMessage("engine code"), "")
        @Expect(buildOemUnverifiedMessage().contains("Предлагать их не буду."), true)
    }

    @TestCase
    func checksTheOemAgainstRosskosApplicabilityTable(): Unit {
        let car = ClientCar("KIA", "RIO", 2015)
        let table = { models: String => JsonValue.fromStr("{\"card\": {}, \"carTypes\": ${models}}").asObject() }
        let fits = table("[{\"name\": \"KIA\", \"carModels\": [{\"name\": \"RIO\", \"beginDate\": \"2011-01-01T00:00:00\", \"endDate\": \"2017-12-31T00:00:00\"}]}]")
        let older = table("[{\"name\": \"KIA\", \"carModels\": [{\"name\": \"RIO\", \"beginDate\": \"2000-01-01T00:00:00\", \"endDate\": \"2005-12-31T00:00:00\"}]}]")
        let soon = MonoTime.now() + Duration.second * 5
        @Expect(verifyOemFitment("58101-1GA00", car, "abc123", soon, { _: String, _: MonoTime => fits }).matched, true)
        @Expect(verifyOemFitment("58101-1GA00", car, "abc123", soon, { _: String, _: MonoTime => older }).reason.startsWith("cartypes_"), true)
        @Expect(verifyOemFitment("X-1", car, "", soon, { _: String, _: MonoTime => fits }).reason, "missing_guid")
        @Expect(verifyOemFitment("X-1", None, "abc123", soon, { _: String, _: MonoTime => fits }).reason, "client_car_unavailable")
        @Expect(verifyOemFitment("X-1", car, "abc123", soon, { _: String, _: MonoTime => throw AiError(0, "spawn failed") }).reason, "productcard_unavailable")
        @Expect(verifyOemFitment("X-1", car, "abc123", soon, { _: String, _: MonoTime => JsonValue.fromStr("{\"card\": {}}").asObject() }).reason, "productcard_malformed")
    }
}
