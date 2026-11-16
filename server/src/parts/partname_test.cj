package carmax_server.parts

import std.env.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import carmax_server.ai.*
import carmax_server.storage.*

let RIO_2019 = CarContext("vin_decoder", "KIA", "RIO", 2019, "G4FG 1.6", [])
const DISC_PADS = "Колодки тормозные дисковые задние"
const DRUM_PADS = "Колодки тормозные барабанные задние"
const DRUM_NOTE = "На вашем автомобиле сзади барабанные тормоза — нужны барабанные колодки."

func drums(installed!: String = "false", substitute!: String = DRUM_PADS, note!: String = DRUM_NOTE,
    confidence!: String = "high"): String {
    "{\"installed\": ${installed}, \"substitute\": \"${substitute}\", \"note\": \"${note}\", \"confidence\": \"${confidence}\"}"
}

@Test
class PartNameTest {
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
        removeVariable("GEMINI_PART_NAME_CHECK")
        removeVariable("GEMINI_PART_SUBSTITUTE")
    }

    @AfterAll
    func restore(): Unit {
        removeVariable("GEMINI_API_KEY")
    }

    func substitute(answer: String, grounded!: Bool = false): ?PartSubstitute {
        resolvePartSubstitute(db, DISC_PADS, RIO_2019, FakeGenAI().answer(answer, grounded: grounded), cache: false)
    }

    func check(partName: String, client: FakeGenAI, deadline!: MonoTime = MonoTime.now() + Duration.second * 10): PartNameVerdict {
        verifyPartNameOnWeb(db, partName, client, deadline: deadline, cache: false)
    }

    @TestCase
    func reAimsAPartTheCarIsNotBuiltWith(): Unit {
        let found = substitute(drums()).getOrThrow()
        @Expect((found.from, found.to, found.note) == (DISC_PADS, DRUM_PADS, DRUM_NOTE), true)
        for (answer in [drums(installed: "true"), drums(installed: "null"), drums(substitute: "колодки тормозные ДИСКОВЫЕ задние"),
            drums(note: ""), drums(substitute: "Rear drum shoes")]) {
            @Expect(substitute(answer).isNone(), true)
        }
    }

    @TestCase
    func takesAnUngroundedSubstituteOnlyWhenTheModelIsSure(): Unit {
        @Expect(substitute(drums(confidence: "medium")).isNone(), true)
        @Expect(substitute(drums(confidence: "medium"), grounded: true).isSome(), true)
        @Expect(substitute(drums(confidence: "low"), grounded: true).isNone(), true)
    }

    @TestCase
    func substituteStaysQuietWithoutACarOrAKeyAndNeverThrows(): Unit {
        let unused = FakeGenAI().answer(drums())
        @Expect(resolvePartSubstitute(db, "x", None, unused, cache: false).isNone(), true)
        @Expect(unused.requests.size, 0)
        @Expect(substitute("not json").isNone(), true)
        @Expect(resolvePartSubstitute(db, DISC_PADS, RIO_2019, FakeGenAI().fail(), cache: false).isNone(), true)
        let late = FakeGenAI().answer(drums())
        @Expect(resolvePartSubstitute(db, DISC_PADS, RIO_2019, late, deadline: MonoTime.now() + Duration.millisecond * 500, cache: false).isNone(), true)
        @Expect(late.requests.size, 0)
        removeVariable("GEMINI_API_KEY")
        @Expect(substitute(drums()).isNone(), true)
    }

    @TestCase
    func cachesAnAcceptedSubstitutePerCar(): Unit {
        let first = FakeGenAI().answer(drums())
        resolvePartSubstitute(db, DISC_PADS, RIO_2019, first, vin: "Z94C241BBKR112247")
        let second = FakeGenAI()
        let hit = resolvePartSubstitute(db, "колодки  тормозные дисковые задние", RIO_2019, second, vin: "Z94C241BBKR112247")
        @Expect(hit.map { s: PartSubstitute => s.to }, Some(DRUM_PADS))
        @Expect(second.requests.size, 0)
    }

    @TestCase
    func tellsAPartFromSomethingElse(): Unit {
        let part = check("лямбда зонд", FakeGenAI().answer("{\"isPart\": true, \"confidence\": \"HIGH\", \"reason\": \"датчик кислорода\"}"))
        @Expect((part.verdict, part.applied, part.confidence) == ("part", true, "high"), true)
        let notPart = check("Укажите исходное название детали.", FakeGenAI().answer("{\"isPart\": false, \"confidence\": \"high\"}"))
        @Expect((notPart.verdict, notPart.applied) == ("not_part", true), true)
        let colloquial = check("телевизор", FakeGenAI().answer("{\"isPart\": true, \"canonicalName\": \"Панель передка\"}"))
        @Expect(colloquial.canonicalName, "Панель передка")
        @Expect(check("кошка", FakeGenAI().answer("{\"isPart\": false, \"canonicalName\": \"ШРУС\"}")).canonicalName, "")
        let unasked = FakeGenAI().answer("{\"isPart\": false}")
        let known = check("тормозные колодки задние", unasked)
        @Expect((known.verdict, known.source, unasked.requests.size) == ("part", "lexicon", 0), true)
    }

    @TestCase
    func failsOpenAsUnknown(): Unit {
        let unused = FakeGenAI().answer("{\"isPart\": false}")
        @Expect(check("   ", unused).skipped, "no_part_name")
        setVariable("GEMINI_PART_NAME_CHECK", "off")
        @Expect(check("помпа", unused).skipped, "disabled")
        removeVariable("GEMINI_PART_NAME_CHECK")
        removeVariable("GEMINI_API_KEY")
        @Expect(check("помпа", unused).skipped, "not_configured")
        @Expect(unused.requests.size, 0)
        setVariable("GEMINI_API_KEY", "test-key")
        @Expect(check("помпа", FakeGenAI().fail()).skipped, "call_failed")
        @Expect(check("помпа", FakeGenAI().answer("{\"isPart\": false}"), deadline: MonoTime.now() - Duration.millisecond).skipped, "call_failed")
        @Expect(check("помпа", FakeGenAI().answer("I think that is a part, yes.")).skipped, "unparseable")
        for (body in ["{}", "{\"isPart\": \"true\"}", "{\"isPart\": null}", "{\"isPart\": 1}"]) {
            let result = check("помпа", FakeGenAI().answer(body))
            @Expect((result.verdict, result.applied) == ("unknown", false), true)
        }
    }

    @TestCase
    func asksWithSearchAndCachesOnlyRealVerdicts(): Unit {
        let client = FakeGenAI().answer("{\"isPart\": true}")
        verifyPartNameOnWeb(db, "лямбда зонд", client, carDescriptor: "Toyota Corolla 2010")
        @Expect(client.requests[0].googleSearch, true)
        let prompt = match (client.requests[0].parts[0]) {
            case Text(text) => text
            case _ => ""
        }
        @Expect(prompt.contains("лямбда зонд") && prompt.contains("Toyota Corolla 2010"), true)
        let cached = verifyPartNameOnWeb(db, "Лямбда  зонд", FakeGenAI())
        @Expect((cached.verdict, cached.cached) == ("part", true), true)
        verifyPartNameOnWeb(db, "непонятно", FakeGenAI().answer("{\"isPart\": null}"))
        let asked = FakeGenAI().answer("{\"isPart\": false}")
        @Expect(verifyPartNameOnWeb(db, "непонятно", asked).verdict, "not_part")
        @Expect(asked.requests.size, 1)
    }
}
