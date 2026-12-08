package carmax_server.services

import std.collection.*
import std.env.*
import std.unittest.*
import std.unittest.testmacro.*
import carmax_server.ai.*

class FakeReader <: GenAI {
    let requests = ArrayList<GenRequest>()

    FakeReader(let reply: String, let fails!: Bool = false) {}

    public func generate(request: GenRequest): GenResponse {
        requests.add(request)
        if (fails) {
            throw AiError(503, "unavailable")
        }
        let response = GenResponse()
        response.text = reply
        response.searchQueries.add("q")
        response
    }
}

func readerItem(name: String, raw: String): ExtractedPart {
    ExtractedPart(name, raw, "high", "", [])
}

func partNames(items: Array<ExtractedPart>): Array<String> {
    items |> map { item: ExtractedPart => item.partName } |> collectArray
}

@Test
class PartListReaderTest {
    @TestCase
    func statesTheRules(): Unit {
        let prompt = buildPartListReaderPrompt("Задний правый сальник коренной сальник", carDescriptor: "Toyota Camry 2012")
        @Expect(prompt.contains("даже если клиент не поставил ни запятой"), true)
        @Expect(prompt.contains("НИЧЕГО НЕ ТЕРЯЙ"), true)
        @Expect(prompt.contains("НИКОГДА не объединяй"), true)
        @Expect(prompt.contains("ОБЯЗАТЕЛЬНО найди его через Google"), true)
        @Expect(prompt.contains("АВТОМОБИЛЬ КЛИЕНТА: Toyota Camry 2012"), true)
        @Expect(prompt.contains("Задний правый сальник коренной сальник"), true)
        @Expect(buildPartListReaderPrompt("x").contains("АВТОМОБИЛЬ КЛИЕНТА"), false)
    }

    @TestCase
    func readsCatalogNamesWithGoogleSearch(): Unit {
        let fake = FakeReader("{\"items\":[{\"raw\":\"Передний правый сальник\",\"partName\":\"Сальник привода правый\"," +
            "\"confidence\":\"high\"},{\"raw\":\"задние колодки\",\"partName\":\"Колодки тормозные задние\",\"confidence\":\"high\"}," +
            "{\"raw\":\"граната\",\"partName\":\"ШРУС наружный\",\"colloquial\":true,\"confidence\":\"high\"}],\"carMentions\":[]}")
        let result = readPartListWithSearch("Передний правый сальник и задние колодки и граната", client: fake).getOrThrow()
        let request = fake.requests[0]
        @Expect(request.googleSearch, true)
        @Expect(request.temperature, Some(0.0))
        @Expect(result.source, "gemini_search")
        @Expect(partNames(result.items), ["Сальник привода правый", "Колодки тормозные задние", "ШРУС наружный"])
        @Expect(result.items[2].colloquial, true)
        let name = "Втулка переднего стабилизатора поперечной устойчивости правая"
        let long = readPartListWithSearch("втулка стабилизатора", client: FakeReader("{\"items\":[{\"raw\":\"втулка " +
            "стабилизатора\",\"partName\":\"${name}\",\"confidence\":\"high\"}]}")).getOrThrow()
        @Expect(long.items[0].partName, name)
    }

    @TestCase
    func keepsDoubtsAndFailsToNothing(): Unit {
        let doubtful = readPartListWithSearch("сальник", client: FakeReader("{\"items\":[{\"raw\":\"сальник\",\"partName\":" +
            "\"Сальник привода\",\"confidence\":\"low\",\"question\":\"Какой сальник нужен?\",\"options\":[\"Сальник привода " +
            "правый\",\"Сальник коленвала задний\"]}]}")).getOrThrow().items[0]
        @Expect("${doubtful.confidence}|${doubtful.question}|${doubtful.options}",
            "low|Какой сальник нужен?|[Сальник привода правый, Сальник коленвала задний]")
        let none = readPartListWithSearch("привет, где вы находитесь?", client: FakeReader("{\"items\":[],\"carMentions\":[]}"))
            .getOrThrow()
        @Expect("${none.items.size}|${none.reason}", "0|no_parts")
        @Expect(readPartListWithSearch("колодки", client: FakeReader("это не JSON")).isNone(), true)
        @Expect(readPartListWithSearch("колодки", client: FakeReader("{\"parts\":[\"колодки\"]}")).isNone(), true)
        @Expect(readPartListWithSearch("колодки", client: FakeReader("", fails: true)).isNone(), true)
        let off = FakeReader("{\"items\":[]}")
        setVariable("GEMINI_PART_LIST_READER", "off")
        let disabled = readPartListWithSearch("колодки", client: off)
        removeVariable("GEMINI_PART_LIST_READER")
        @Expect(disabled.isNone(), true)
        @Expect(off.requests.isEmpty(), true)
    }

    @TestCase
    func putsBackAPartTheModelLeftOut(): Unit {
        @Expect(uncoveredFragments("Задний правый сальник и коренной сальник на камри", [readerItem("", "Задний правый сальник")]),
            ["коренной сальник камри"])
        let restored = restoreDroppedParts("Передний правый сальник, задние колодки",
            [readerItem("Сальник привода правый", "Передний правый сальник")])
        @Expect(restored.size, 2)
        @Expect("${restored[1].partName}|${restored[1].confidence}|${restored[1].restored}", "задние колодки|low|true")
        @Expect(restored[1].question.contains("тоже нужно подобрать"), true)
        @Expect(restoreDroppedParts("колодки на камри пожалуйста срочно", [readerItem("Колодки тормозные", "колодки")]).size, 1)
        @Expect(restoreDroppedParts("коренной сальник", [readerItem("Сальник коленвала", "сальник коленвала")]).size, 1)
    }

    @TestCase
    func keepsTheCustomersWordsWhenTheCatalogHeadIsLost(): Unit {
        let slang = ExtractedPart("ШРУС наружный", "граната", "high", "", [])
        slang.colloquial = true
        let items = keepCatalogHeads([readerItem("Комплект задних фрикционных тормозных накладок", "колодки задние"), slang])
        @Expect("${items[0].partName}|${items[0].raw}", "колодки задние|колодки задние")
        @Expect("${items[1].partName}|${items[1].colloquial}", "ШРУС наружный|true")
    }
}
