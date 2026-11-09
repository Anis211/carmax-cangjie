package carmax_server.parts

import std.env.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import carmax_server.ai.*
import carmax_server.storage.*

const DIFFERENCE_ANSWER = "## Отличия\n1) **CTR** CKKK-45 — усиленная конструкция [1].\n2) Febest — обычная, ресурс ниже [2, 3].\n- Все варианты подходят к Rossko."

func twoAnalogs(): Array<VendorOffer> {
    [analogOffer("CTR", "CKKK-45", name: "Колодки"), analogOffer("FEBEST", "0182-UZJ")]
}

@Test
class AnalogDifferenceTest {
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
    }

    @AfterAll
    func restore(): Unit {
        removeVariable("GEMINI_API_KEY")
    }

    @TestCase
    func buildsThePromptsAndTidiesTheAnswer(): Unit {
        let prompt = buildDifferencePrompt(twoAnalogs(), "04465-33471", "колодки", "KIA RIO")
        for (expected in ["1) бренд CTR, артикул CKKK-45 — Колодки", "2) бренд FEBEST, артикул 0182-UZJ", "OEM): 04465-33471",
            "Название детали: колодки", "Автомобиль: KIA RIO", "Ровно 2 строк,"]) {
            @Expect(prompt.contains(expected), true)
        }
        @Expect(buildRedactionPrompt("сырой текст").contains("\"\"\"\nсырой текст\n\"\"\""), true)
        @Expect(tidyExplanation(DIFFERENCE_ANSWER, 2),
            "Отличия\n1) CTR CKKK-45 — усиленная конструкция .\n2) Febest — обычная, ресурс ниже .\nВсе варианты подходят к Rossko.")
        @Expect(tidyExplanation("Разницы нет.", 2), "")
        @Expect(tidyExplanation("1. Только один вариант", 1), "1. Только один вариант")
    }

    @TestCase
    func redactsBeforeTheCustomerSeesIt(): Unit {
        let redactor = FakeGenAI().answer("1) Первый вариант усиленный (артикул SL-3640).\n2) Второй вариант обычный, у Rossko.")
        let result = explainAnalogDifferences(db, twoAnalogs(), "04465-33471", FakeGenAI().answer(DIFFERENCE_ANSWER),
            redactor: redactor, cache: false)
        @Expect((result.ok, result.reason) == (true, "ok"), true)
        @Expect(result.text, "1) Первый вариант усиленный .\n2) Второй вариант обычный, на другом складе.")
        @Expect(redactor.requests[0].temperature, Some(0.0))
        @Expect(redactor.requests[0].maxOutputTokens, Some(400))
        let unredacted = explainAnalogDifferences(db, twoAnalogs(), "04465-33471", FakeGenAI().answer(DIFFERENCE_ANSWER), cache: false)
        @Expect(unredacted.text.contains("CKKK-45") || unredacted.text.contains("Rossko"), false)
        let fallback = explainAnalogDifferences(db, twoAnalogs(), "04465-33471", FakeGenAI().answer(DIFFERENCE_ANSWER),
            redactor: FakeGenAI().fail(), cache: false)
        @Expect(fallback.ok, true)
    }

    @TestCase
    func failsWithAReason(): Unit {
        let one = explainAnalogDifferences(db, [analogOffer("CTR", "CKKK-45")], "X", FakeGenAI(), cache: false)
        @Expect(one.reason, "not_enough_candidates")
        @Expect(explainAnalogDifferences(db, twoAnalogs(), "X", FakeGenAI().fail(), cache: false).reason, "lookup_failed")
        @Expect(explainAnalogDifferences(db, twoAnalogs(), "X", FakeGenAI().answer("Разницы нет."), cache: false).reason, "empty_explanation")
        @Expect(explainAnalogDifferences(db, twoAnalogs(), "X", FakeGenAI(), deadline: MonoTime.now() - Duration.second, cache: false).reason,
            "deadline_exceeded")
        removeVariable("GEMINI_API_KEY")
        @Expect(explainAnalogDifferences(db, twoAnalogs(), "X", FakeGenAI(), cache: false).reason, "gemini_not_configured")
    }

    @TestCase
    func cachesOnlyAModelRedactedText(): Unit {
        let client = FakeGenAI().answer(DIFFERENCE_ANSWER)
        explainAnalogDifferences(db, twoAnalogs(), "CACHE-1", client)
        let again = FakeGenAI().answer(DIFFERENCE_ANSWER)
        explainAnalogDifferences(db, twoAnalogs(), "CACHE-1", again)
        @Expect(again.requests.size, 1)
        explainAnalogDifferences(db, twoAnalogs(), "CACHE-2", FakeGenAI().answer(DIFFERENCE_ANSWER),
            redactor: FakeGenAI().answer("1) Первый.\n2) Второй."))
        let hit = explainAnalogDifferences(db, twoAnalogs(), "CACHE-2", FakeGenAI())
        @Expect((hit.reason, hit.text) == ("cached", "1) Первый.\n2) Второй."), true)
    }
}
