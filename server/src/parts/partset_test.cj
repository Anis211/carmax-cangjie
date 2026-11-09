package carmax_server.parts

import std.collection.*
import std.env.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import carmax_server.ai.*
import carmax_server.storage.*

const PLUGS = "Свеча зажигания"
const PLUGS_NOTE = "На вашем двигателе 4 свечи, их меняют комплектом."
const SHRUS_NUT = "Гайка ступицы передней (гайка приводного вала)"
const SHRUS_RING = "Стопорное кольцо переднего приводного вала"

class SlowGenAI <: GenAI {
    SlowGenAI(let inner: FakeGenAI, let delay: Duration) {}

    public func generate(request: GenRequest): GenResponse {
        sleep(delay)
        inner.generate(request)
    }
}

func setOf(count: Int64, asSet!: String = "true", confidence!: String = "high", note!: String = PLUGS_NOTE): String {
    "{\"replacedAsSet\": ${asSet}, \"count\": ${count}, \"note\": \"${note}\", \"confidence\": \"${confidence}\"}"
}

func companionsAnswer(items: Array<(String, String)>, confidence!: String = "high"): String {
    let listed = items |> map { item: (String, String) => "{\"name\": \"${item[0]}\", \"reason\": \"${item[1]}\"}" } |> collectArray
    "{\"companions\": [${String.join(listed, delimiter: ", ")}], \"confidence\": \"${confidence}\"}"
}

@Test
class PartSetTest {
    var database = Option<Db>.None

    prop db: Db {
        get() { database.getOrThrow() }
    }

    @BeforeAll
    func prepare(): Unit {
        database = oemTestDb()
        setVariable("PER_CAR_LOOKUP_RETRY_MS", "0")
    }

    @BeforeEach
    func reset(): Unit {
        setVariable("GEMINI_API_KEY", "test-key")
        removeVariable("GEMINI_PART_SET")
        removeVariable("GEMINI_PART_COMPANIONS")
    }

    @AfterAll
    func restore(): Unit {
        removeVariable("GEMINI_API_KEY")
        removeVariable("PER_CAR_LOOKUP_RETRY_MS")
    }

    @TestCase
    func knowsAxlePairsAndSinglePurchasesWithoutAsking(): Unit {
        for (name in ["Амортизатор передний правый", "пружина подвески задняя", "Тормозной диск передний", "диски тормозные"]) {
            @Expect(fixedPartSet(name).map { set: PartSet => set.count }, Some(2))
        }
        for (name in ["Амортизатор капота", "амортизаторы багажника", "пружина клапана", "Свеча зажигания"]) {
            @Expect(fixedPartSet(name).isNone(), true)
        }
        @Expect(singlePurchaseHead("тормозные колодки передние"), true)
        @Expect(singlePurchaseHead("Датчик ABS передний"), true)
        @Expect(singlePurchaseHead("датчик давления в шинах"), false)
        @Expect(isSinglePurchasePart("Фильтр масляный"), true)
        @Expect(isSinglePurchasePart("Свеча зажигания"), false)
        let unused = FakeGenAI()
        @Expect(lookupPartSet("Амортизатор задний", RIO_III, unused).map { set: PartSet => set.note }, Some(AXLE_PAIR_NOTE))
        @Expect(lookupPartSet("колодки тормозные передние", RIO_III, unused).isNone(), true)
        @Expect(unused.requests.size, 0)
    }

    @TestCase
    func acceptsOnlyARealSureSet(): Unit {
        let found = lookupPartSet(PLUGS, RIO_III, FakeGenAI().answer(setOf(4), grounded: false)).getOrThrow()
        @Expect((found.count, found.note) == (4, PLUGS_NOTE), true)
        @Expect(lookupPartSet(PLUGS, RIO_III, FakeGenAI().answer(setOf(4, confidence: "medium"), grounded: true)).isSome(), true)
        for (answer in [setOf(4, asSet: "false"), setOf(1), setOf(17), setOf(4, confidence: "medium"), setOf(4, note: "four plugs"), "nope"]) {
            @Expect(lookupPartSet(PLUGS, RIO_III, FakeGenAI().answer(answer, grounded: false)).isNone(), true)
        }
        @Expect(lookupPartSet(PLUGS, None, FakeGenAI()).isNone(), true)
    }

    @TestCase
    func aFailedLookupThrowsSoTheCacheCanRetry(): Unit {
        @Expect(throwsOnLookup { => lookupPartSet(PLUGS, RIO_III, FakeGenAI().fail()) }, true)
        @Expect(throwsOnLookup { => lookupPartSet(PLUGS, RIO_III, FakeGenAI().answer(setOf(4)), deadline: MonoTime.now()) }, true)
        @Expect(throwsOnLookup { => lookupPartCompanions("ШРУС наружный", RIO_III, FakeGenAI().fail()) }, true)
    }

    func throwsOnLookup(call: () -> Any): Bool {
        try {
            call()
            false
        } catch (_: AiError) {
            true
        }
    }

    @TestCase
    func aPickWaitsForTheLookupInFlightAndLaterPicksReadTheCache(): Unit {
        let inner = FakeGenAI().answer(setOf(4))
        let slow = SlowGenAI(inner, Duration.millisecond * 300)
        prefetchPartSet(db, "TESTVIN0000000001", "18855-10060", PLUGS, RIO_III, slow)
        let picked = readPartSet(db, "TESTVIN0000000001", "18855 10060", wait: Duration.second * 5)
        @Expect(picked.map { set: PartSet => set.count }, Some(4))
        @Expect(readPartSet(db, "testvin0000000001", "1885510060").map { set: PartSet => set.note }, Some(PLUGS_NOTE))
        prefetchPartSet(db, "TESTVIN0000000001", "18855-10060", PLUGS, RIO_III, slow)?.get()
        @Expect(inner.requests.size, 1)
        let sameCar = FakeGenAI()
        let shared = prefetchPartSet(db, "TESTVIN0000000009", "18855-10060", PLUGS, RIO_III, sameCar).getOrThrow().get()
        @Expect(PartSet.fromJson(shared).map { set: PartSet => set.count }, Some(4))
        @Expect(sameCar.requests.size, 0)
    }

    @TestCase
    func retriesAFailedLookupOnceAndSkipsSinglePurchases(): Unit {
        let flaky = FakeGenAI().fail().answer(setOf(6))
        prefetchPartSet(db, "TESTVIN0000000002", "OEM-RETRY", "Катушка зажигания", RIO_III, flaky)?.get()
        @Expect(flaky.requests.size, 2)
        @Expect(readPartSet(db, "TESTVIN0000000002", "OEM-RETRY").map { set: PartSet => set.count }, Some(6))
        let down = FakeGenAI().fail().fail()
        prefetchPartSet(db, "TESTVIN0000000003", "OEM-DOWN", "Катушка зажигания", RIO_III, down)?.get()
        @Expect(readPartSet(db, "TESTVIN0000000003", "OEM-DOWN").isNone(), true)
        @Expect(prefetchPartSet(db, "TESTVIN0000000003", "OEM-FILTER", "Фильтр масляный", RIO_III, FakeGenAI()).isNone(), true)
        @Expect(prefetchPartSet(db, "", "OEM", PLUGS, RIO_III, FakeGenAI()).isNone(), true)
    }

    @TestCase
    func listsOnlyTrustedSeparateCompanions(): Unit {
        let answer = companionsAnswer([(SHRUS_NUT, "одноразовая (если нет в комплекте)"), (SHRUS_RING, "одноразовое"),
            ("ШРУС наружный", "сама деталь"), ("Hub nut", "english"), ("Смазка для ШРУС", "нужна"), ("Хомуты пыльника ШРУС (2 шт.)", "одноразовые")])
        let found = lookupPartCompanions("ШРУС  наружный", RIO_III, FakeGenAI().answer(answer, grounded: false))
        @Expect(found |> map { item: Companion => item.name } |> collectArray,
            [SHRUS_NUT, SHRUS_RING, "Смазка для ШРУС", "Хомуты пыльника ШРУС (2 шт.)"])
        @Expect(lookupPartCompanions("ШРУС наружный", RIO_III, FakeGenAI().answer(companionsAnswer([(SHRUS_NUT, "x")], confidence: "medium"), grounded: false)).size, 0)
        @Expect(lookupPartCompanions("ШРУС наружный", RIO_III, FakeGenAI().answer(companionsAnswer([(SHRUS_NUT, "x")], confidence: "medium"))).size, 1)
        let unused = FakeGenAI()
        for (simple in ["Колодки тормозные передние", "Свеча зажигания", "Лампа H7", "Фильтр масляный", "воздушный фильтр"]) {
            @Expect(partNeedsNoCompanions(simple), true)
            @Expect(lookupPartCompanions(simple, RIO_III, unused).size, 0)
        }
        @Expect(unused.requests.size, 0)
        @Expect(partNeedsNoCompanions("Амортизатор передний"), false)
    }

    @TestCase
    func cachesCompanionsPerCarAndPart(): Unit {
        let client = FakeGenAI().answer(companionsAnswer([(SHRUS_NUT, "одноразовая")]))
        prefetchPartCompanions(db, "TESTVIN0000000004", "49507-1R000", "ШРУС наружный", RIO_III, client)?.get()
        let read = readPartCompanions(db, "TESTVIN0000000004", "495071R000")
        @Expect(read |> map { item: Companion => item.name } |> collectArray, [SHRUS_NUT])
        @Expect(readPartCompanions(db, "TESTVIN0000000004", "OTHER").size, 0)
        setVariable("GEMINI_PART_COMPANIONS", "off")
        @Expect(readPartCompanions(db, "TESTVIN0000000004", "495071R000").size, 0)
    }
}
