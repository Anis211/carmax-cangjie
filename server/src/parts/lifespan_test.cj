package carmax_server.parts

import std.env.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.storage.*

const FRONT_PADS = "Колодки тормозные передние"
const LIFESPAN_GROUNDED = "1) РЕСУРС: 30000-60000 км, 24-60 месяцев.\n2) КЛАСС БРЕНДА: premium.\n4) ЗВУКИ: высокий писк при торможении [1].\n5) ПОВЕДЕНИЕ: увеличенный тормозной путь."
let SOLARIS = CarContext("saved_car", "Hyundai", "Solaris", 2017, "1.6", [])

func extracted(kmMin!: Int64 = 30000, kmMax!: Int64 = 60000, monthsMin!: Int64 = 24, monthsMax!: Int64 = 60,
    tier!: String = "premium", confidence!: String = "medium"): String {
    "{\"kmMin\": ${kmMin}, \"kmMax\": ${kmMax}, \"monthsMin\": ${monthsMin}, \"monthsMax\": ${monthsMax}, " +
        "\"tier\": \"${tier}\", \"confidence\": \"${confidence}\", " +
        "\"overview\": \"Передние колодки обычно ходят от 30 до 60 тысяч километров.\", " +
        "\"sounds\": [{\"text\": \"Высокий писк при торможении\", \"severity\": \"soon\"}], " +
        "\"symptoms\": [{\"text\": \"Увеличенный тормозной путь\", \"severity\": \"stop\"}]}"
}

func promptOf(request: GenRequest): String {
    match (request.parts[0]) {
        case Text(prompt) => prompt
        case _ => ""
    }
}

func knownEstimate(axis!: String = "distance"): Lifespan {
    let estimate = Lifespan()
    estimate.monthsMin = 24
    estimate.monthsMax = 60
    estimate.kmMin = 30000
    estimate.kmMax = 60000
    estimate.axis = axis
    estimate
}

@Test
class LifespanTest {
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
        removeVariable("PART_LIFESPAN_CACHE_TTL_SECONDS")
    }

    @AfterAll
    func restore(): Unit {
        removeVariable("GEMINI_API_KEY")
    }

    func estimate(partName: String, extraction: String, brand!: String = "", client!: FakeGenAI = FakeGenAI().answer(LIFESPAN_GROUNDED)): Lifespan {
        estimatePartLifespan(partName, client, FakeGenAI().answer(extraction, grounded: false), brand: brand)
    }

    @TestCase
    func promptCarriesThePartTheBrandAndTheCar(): Unit {
        let prompt = buildLifespanPrompt(FRONT_PADS, "Brembo", "Hyundai Solaris 2017", 84000, "Передняя тормозная колодка")
        for (expected in ["ДЕТАЛЬ: ${FRONT_PADS}", "БРЕНД: Brembo", "АВТОМОБИЛЬ: Hyundai Solaris 2017", "ПРОБЕГ АВТОМОБИЛЯ: 84000 км",
            "ТИП ДЕТАЛИ: Передняя тормозная колодка", "километрах", "месяцах", "ЗВУКИ", "ПОВЕДЕНИЕ", "Не выдумывай цифры"]) {
            @Expect(prompt.contains(expected), true)
        }
        let bare = buildLifespanPrompt("Колодки", "", "", None, "")
        @Expect(bare.contains("БРЕНД: неизвестен"), true)
        @Expect(bare.contains("АВТОМОБИЛЬ") || bare.contains("ПРОБЕГ") || bare.contains("ТИП ДЕТАЛИ"), false)
        @Expect(buildExtractionPrompt("текст").contains("Используй ТОЛЬКО то, что есть в тексте"), true)
    }

    @TestCase
    func readsTheExtractionInAnyWrapping(): Unit {
        @Expect(parseLifespanJson("{\"monthsMin\": 1}").isSome(), true)
        @Expect(parseLifespanJson("```json\n{\"monthsMin\": 1}\n```").isSome(), true)
        @Expect(parseLifespanJson("Вот ответ: {\"monthsMin\": 1}").isSome(), true)
        @Expect(parseLifespanJson("{\"overview\": \"ходят долго [1, 2]\"}").flatMap { o: JsonObject => o.get("overview") }.map { v: JsonValue => v.asString().getValue() }, Some("ходят долго "))
        for (rubbish in ["", "не json", "{сломано}", "[1]", "}{"]) {
            @Expect(parseLifespanJson(rubbish).isNone(), true)
        }
    }

    @TestCase
    func normalizesOnlyAPlaceableResult(): Unit {
        let parse = { text: String => normalizeLifespanResult(parseLifespanJson(text).getOrThrow(), FRONT_PADS, "Brembo") }
        let good = parse(extracted()).getOrThrow()
        @Expect((good.source, good.monthsMin, good.monthsMax, good.kmMax, good.tier) == ("ai", 24, 60, Some(60000), "premium"), true)
        @Expect(parse(extracted(monthsMin: 60, monthsMax: 24)).isNone(), true)
        @Expect(parse(extracted(monthsMax: 400)).isNone(), true)
        @Expect(parse("{\"kmMin\": 30000, \"kmMax\": 60000, \"overview\": \"x\"}").isNone(), true)
        @Expect(parse("{\"monthsMin\": 24, \"monthsMax\": 60}").isNone(), true)
        let calendarOnly = parse("{\"monthsMin\": 24, \"monthsMax\": 60, \"overview\": \"Меняют раз в 2-5 лет.\"}").getOrThrow()
        @Expect(calendarOnly.kmMin.isNone(), true)
        let odd = parse(extracted(tier: "luxury", confidence: "certain")).getOrThrow()
        @Expect((odd.tier, odd.confidence) == ("unknown", "low"), true)
    }

    @TestCase
    func takesTheWearAxisFromTheFamilyFirst(): Unit {
        let withAxis = parseLifespanJson("{\"monthsMin\": 24, \"monthsMax\": 60, \"overview\": \"x\", \"axis\": \"time\"}").getOrThrow()
        @Expect(normalizeLifespanResult(withAxis, "x", "")?.axis, Some("time"))
        @Expect(normalizeLifespanResult(withAxis, "x", "")?.ageBound, Some(true))
        @Expect(normalizeLifespanResult(withAxis, "x", "", familyAxis: "distance")?.axis, Some("distance"))
    }

    @TestCase
    func onlyADangerousFamilyMaySayStopDriving(): Unit {
        @Expect(cappedSeverity("stop", "front_brake_pads"), "stop")
        @Expect(cappedSeverity("stop", "cabin_filter"), "soon")
        @Expect(cappedSeverity("stop", ""), "soon")
        @Expect(cappedSeverity("watch", "cabin_filter"), "watch")
        @Expect(cappedSeverity("soon", "front_brake_pads"), "soon")
        @Expect(cappedSeverity("urgent", "front_brake_pads"), "watch")
        @Expect(cappedSeverity("", "front_brake_pads"), "watch")
    }

    @TestCase
    func runsTheGroundedPassThenTheExtractionPass(): Unit {
        let client = FakeGenAI().answer(LIFESPAN_GROUNDED)
        let extractor = FakeGenAI().answer(extracted(), grounded: false)
        let result = estimatePartLifespan(FRONT_PADS, client, extractor, brand: "Brembo")
        @Expect((result.ok, result.source) == (true, "ai"), true)
        @Expect((client.requests.size, extractor.requests.size) == (1, 1), true)
        let grounded = client.requests[0]
        @Expect((grounded.googleSearch, grounded.temperature, grounded.responseSchema.isNone(), grounded.responseMimeType) == (true, Some(0.1), true, ""), true)
        @Expect(promptOf(grounded).contains("ТИП ДЕТАЛИ: Передняя тормозная колодка"), true)
        @Expect(extractor.requests[0].temperature.isNone(), true)
        @Expect(extractor.requests[0].maxOutputTokens, Some(700))
        @Expect(result.symptoms[0].severity, "stop")
    }

    @TestCase
    func fallsBackToTheBaselineWheneverTheAnswerCannotBeUsed(): Unit {
        @Expect(estimate("Амортизатор передний", extracted(), client: FakeGenAI().fail()).source, "baseline")
        @Expect(estimate("Ремень ГРМ", "модель ответила прозой").source, "baseline")
        @Expect(estimate(FRONT_PADS, extracted(monthsMin: 300, monthsMax: 340)).source, "baseline")
        @Expect(estimate(FRONT_PADS, extracted(kmMin: 380000, kmMax: 460000)).source, "baseline")
        @Expect(estimate(FRONT_PADS, extracted(monthsMin: 60, monthsMax: 90)).source, "ai")
        let late = FakeGenAI().answer(LIFESPAN_GROUNDED)
        let expired = estimatePartLifespan(FRONT_PADS, late, FakeGenAI().answer(extracted()), deadline: MonoTime.now() - Duration.millisecond)
        @Expect((expired.source, late.requests.size) == ("baseline", 0), true)
        removeVariable("GEMINI_API_KEY")
        let offline = FakeGenAI().answer(LIFESPAN_GROUNDED)
        @Expect(estimatePartLifespan(FRONT_PADS, offline, FakeGenAI().answer(extracted()), brand: "Brembo").source, "baseline")
        @Expect(offline.requests.size, 0)
        let unknown = estimatePartLifespan("Загадочная железка", offline, FakeGenAI().answer(extracted()))
        @Expect((unknown.ok, unknown.reason) == (false, "unknown_part"), true)
        @Expect(estimatePartLifespan(FRONT_PADS, offline, None).source, "baseline")
        let empty = estimatePartLifespan("  ", offline, None)
        @Expect((empty.ok, empty.reason) == (false, "no_part_name"), true)
    }

    @TestCase
    func neverTrustsTheModelOverWhatIsKnown(): Unit {
        let unclassified = estimate("Загадочная железка", extracted(confidence: "high"))
        @Expect((unclassified.source, unclassified.confidence) == ("ai", "low"), true)
        @Expect(estimate("Колодки", extracted(tier: "budget"), brand: "Brembo").tier, "premium")
    }

    @TestCase
    func classifiesTheWaysCustomersNameParts(): Unit {
        for ((name, family) in [(FRONT_PADS, "front_brake_pads"), ("задние колодки", "rear_brake_pads"),
            ("амортизатор передний правый", "shock_absorbers"), ("Ремень ГРМ", "timing_belt"), ("воздушный фильтр", "air_filter"),
            ("свечи зажигания", "spark_plugs"), ("тормозной диск", "brake_discs"), ("Rear brake pads", "rear_brake_pads")]) {
            @Expect(classifyPartFamily(name)?.slug, Some(family))
        }
        @Expect(classifyPartFamily("предохранитель").isNone(), true)
        @Expect(classifyPartFamily("").isNone(), true)
    }

    @TestCase
    func baselineIsACategoryFigureScaledByBrandTier(): Unit {
        let premium = baselinePartLifespan(FRONT_PADS, brandTier: "premium").getOrThrow()
        let budget = baselinePartLifespan(FRONT_PADS, brandTier: "budget").getOrThrow()
        @Expect((premium.kmMax ?? 0) > (budget.kmMax ?? 0), true)
        let plain = baselinePartLifespan(FRONT_PADS).getOrThrow()
        @Expect((plain.source, plain.confidence, plain.kmMin, plain.kmMax, plain.monthsMin, plain.monthsMax) == ("baseline", "low", Some(30000), Some(60000), 24, 60), true)
        @Expect(plain.overview.contains("не оценка для конкретного бренда"), true)
        @Expect(plain.overview.contains("30\u{A0}000-60\u{A0}000 км"), true)
        @Expect(plain.sounds.isEmpty() && plain.symptoms.isEmpty(), true)
        @Expect(baselinePartLifespan("масляный фильтр")?.axis, Some("time"))
        @Expect((resolveBrandTier("Некий Бренд"), resolveBrandTier(""), resolveBrandTier("Brembo"), resolveBrandTier("LEMFÖRDER"), resolveBrandTier("Toyota  Genuine")) ==
            ("unknown", "unknown", "premium", "premium", "oe"), true)
    }

    @TestCase
    func placesAPartOnItsReplacementTrack(): Unit {
        let known = knownEstimate()
        let young = lifespanProgress(known, 3.0).getOrThrow()
        @Expect((young.state, young.tone, young.label) == ("fresh", "neutral", "По сроку замена не требуется"), true)
        let due = lifespanProgress(known, 32.0).getOrThrow()
        @Expect((due.state, due.tone, due.label) == ("due", "warning", "Пора показать мастеру"), true)
        let overdue = lifespanProgress(known, 140.0).getOrThrow()
        @Expect((overdue.state, overdue.tone, overdue.position, overdue.overrunMonths) == ("overdue", "danger", 1.0, Some(80.0)), true)
        @Expect(lifespanProgress(known, 20.0)?.state, Some("approaching"))
        @Expect(lifespanProgress(known, 10.0)?.state, Some("steady"))
        let window = lifespanProgress(known, 8.0).getOrThrow()
        @Expect((window.windowStart, window.remainingMonths) == (0.4, Some(16.0)), true)
        @Expect(lifespanProgress(known, None).isNone(), true)
        @Expect(lifespanProgress(Lifespan.failed("unknown_part"), 12.0).isNone(), true)
        @Expect(lifespanProgress(known, 32.0)?.assumesMileage, Some(true))
        @Expect(lifespanProgress(knownEstimate(axis: "time"), 32.0)?.assumesMileage, Some(false))
        @Expect(lifespanLabel("mystery"), "Оценка недоступна")
    }

    @TestCase
    func saysHowLongAPartHasBeenInTheCar(): Unit {
        for ((months, text) in [(0.0, "меньше месяца"), (1.0, "1 месяц"), (3.0, "3 месяца"), (11.0, "11 месяцев"), (12.0, "1 год"),
            (26.0, "2 года 2 месяца"), (60.0, "5 лет")]) {
            @Expect(formatMonthsRu(months), text)
        }
    }

    @TestCase
    func cachesOnlyGroundedAnswersPerCarBrandAndPart(): Unit {
        db.exec("truncate ai_cache")
        @Expect(readLifespanCache(db, SOLARIS, FRONT_PADS, "Brembo").isNone(), true)
        writeLifespanCache(db, SOLARIS, FRONT_PADS, "Brembo", baselinePartLifespan(FRONT_PADS).getOrThrow())
        writeLifespanCache(db, SOLARIS, FRONT_PADS, "Brembo", Lifespan.failed("rate_limited"))
        @Expect(readLifespanCache(db, SOLARIS, FRONT_PADS, "Brembo").isNone(), true)
        let grounded = estimate(FRONT_PADS, extracted(), brand: "Brembo")
        writeLifespanCache(db, SOLARIS, FRONT_PADS, "Brembo", grounded)
        let hit = readLifespanCache(db, SOLARIS, "  колодки   ТОРМОЗНЫЕ передние ", "brembo").getOrThrow()
        @Expect((hit.cached, hit.source, hit.monthsMax, hit.kmMin, hit.symptoms[0].severity) == (true, "ai", 60, Some(30000), "stop"), true)
        @Expect(readLifespanCache(db, SOLARIS, FRONT_PADS, "").isNone(), true)
        @Expect(readLifespanCache(db, CarContext("saved_car", "Kia", "Rio", 2017, "1.6", []), FRONT_PADS, "Brembo").isNone(), true)
        writeLifespanCache(db, SOLARIS, " ", "", grounded)
        @Expect(readLifespanCache(db, SOLARIS, " ", "").isNone(), true)
        @Expect(db.json("select count(*) from ai_cache where expires_at > now() + interval '7 days'", []).asInt().getValue(), 1)
        setVariable("PART_LIFESPAN_CACHE_TTL_SECONDS", "60")
        writeLifespanCache(db, SOLARIS, "Ремень ГРМ", "", grounded)
        @Expect(db.json("select count(*) from ai_cache where expires_at < now() + interval '2 minutes'", []).asInt().getValue(), 1)
        setVariable("PART_LIFESPAN_CACHE_TTL_SECONDS", "rubbish")
        writeLifespanCache(db, SOLARIS, "Ремень ГРМ", "", grounded)
        @Expect(db.json("select count(*) from ai_cache where expires_at > now() + interval '7 days'", []).asInt().getValue(), 2)
    }
}
