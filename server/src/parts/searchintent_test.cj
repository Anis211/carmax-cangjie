package carmax_server.parts

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.util.*

func groupOf(id: String, name: String, link!: Bool = true): JsonObject {
    jsonObjectOf([("id", JsonString(id)), ("name", JsonString(name)), ("isLink", JsonBool(link))])
}

func phraseTexts(intent: SearchIntent): Array<String> {
    intent.phrases |> map { p: SearchPhrase => p.text } |> collectArray
}

func rankedNames(intent: SearchIntent, groups: Array<JsonObject>): Array<String> {
    rankGroupsByIntent(intent, groups)[0] |> map { g: JsonObject => jsonText(g, "name") } |> collectArray
}

@Test
class SearchIntentTest {
    @TestCase
    func keepsEachQualifierWithItsOwnNoun(): Unit {
        let nested = buildSearchIntent("задний сайлентблок переднего рычага")
        @Expect(phraseTexts(nested), ["передний рычаг", "рычаг", "задний сайлентблок"])
        @Expect((nested.constraints.vehicleAxle, nested.constraints.componentPosition) == ("front", "rear"), true)
        let postpositive = buildSearchIntent("рычаг передний левый")
        @Expect((postpositive.constraints.vehicleAxle, postpositive.constraints.vehicleSide) == ("front", "left"), true)
        let bothSides = buildSearchIntent("стойки амортизатора передние правая и левая")
        @Expect((bothSides.constraints.vehicleAxle, bothSides.constraints.vehicleSide) == ("front", "both"), true)
        @Expect(buildSearchIntent("опора коробки передач").constraints.vehicleAxle, "")
        @Expect(buildSearchIntent("пыльник шруса спереди").constraints.vehicleAxle, "front")
    }

    @TestCase
    func recognizesOnlyTheHeadsItKnows(): Unit {
        for (name in ["свечи зажигания", "тормозные колодки задние", "граната", "фары", "ремня грм", "гидрики"]) {
            @Expect(namesKnownPart(name), true)
        }
        for (name in ["лямбда зонд", "красная коробка", "телефон", "замена масла", "фартук", ""]) {
            @Expect(namesKnownPart(name), false)
        }
        let unknown = buildSearchIntent("зажигания лямбда зонд")
        @Expect(unknown.phrases[0].head, "лямбда")
    }

    @TestCase
    func ranksTheAssemblyTheCustomerNamed(): Unit {
        let seals = [groupOf("1", "Сальник коленвала"), groupOf("2", "Сальник привода")]
        @Expect(rankedNames(buildSearchIntent("сальник привода правый"), seals)[0], "Сальник привода")
        let mounts = [groupOf("1", "Опора шаровая"), groupOf("2", "Опоры двигателя")]
        @Expect(rankedNames(buildSearchIntent("опора двигателя правая"), mounts)[0], "Опоры двигателя")
        let bushings = [groupOf("1", "Втулки рычага"), groupOf("2", "Втулки стабилизатора")]
        @Expect(rankedNames(buildSearchIntent("втулка стабилизатора"), bushings)[0], "Втулки стабилизатора")
        @Expect(rankedNames(buildSearchIntent("сайлентблок рычага"), bushings)[0], "Втулки рычага")
    }

    @TestCase
    func ranksOnlyLinkedGroupsThatClearTheBar(): Unit {
        let groups = [groupOf("1", "Радиатор отопителя салона в сборе с трубками"), groupOf("2", "Радиатор"),
            groupOf("3", "Радиатор охлаждения", link: false), groupOf("4", "Свечи зажигания")]
        let (ranked, top) = rankGroupsByIntent(buildSearchIntent("радиатор"), groups)
        @Expect(ranked |> map { g: JsonObject => jsonText(g, "id") } |> collectArray, ["2", "1"])
        @Expect(top > 0.5, true)
        let (none, zero) = rankGroupsByIntent(buildSearchIntent("лямбда зонд"), groups)
        @Expect((none.size, zero) == (0, 0.0), true)
        @Expect(scoreGroupName(buildSearchIntent("рычаг передний"), "Рычаги передней подвески") >
            scoreGroupName(buildSearchIntent("рычаг передний"), "Рычаги задней подвески"), true)
    }

    @TestCase
    func mergesModelStagesWithoutLettingThemOverrule(): Unit {
        let prompts = ArrayList<String>()
        let stage = { prompt: String =>
            prompts.add(prompt)
            if (prompt.startsWith("Split")) {
                "```json\n{\"phrases\":[{\"text\":\"ступичный подшипник\",\"head\":\"подшипник\",\"scope\":\"component\"}," +
                    "{\"text\":\"x\",\"head\":\"x\",\"scope\":\"galaxy\"}],\"constraints\":{\"vehicleAxle\":\"rear\",\"vehicleSide\":\"sideways\"}}\n```"
            } else {
                "{\"phrases\":[{\"text\":\"Передний подшипник\",\"synonyms\":[\"подшипник ступицы\", \"ПОДШИПНИК\"]}]}"
            }
        }
        let intent = buildSearchIntent("подшипник передний", stage: stage)
        @Expect(prompts.size, 2)
        @Expect(prompts[1].contains("front") && !prompts[1].contains("rear"), true)
        @Expect(phraseTexts(intent), ["передний подшипник", "ступичный подшипник"])
        @Expect(intent.phrases[0].synonyms, ["передний подшипник", "подшипник", "подшипник ступицы"])
        @Expect((intent.constraints.vehicleAxle, intent.constraints.vehicleSide) == ("front", ""), true)
        let filled = buildSearchIntent("ступичный узел", stage: { _: String => "{\"phrases\":[],\"constraints\":{\"vehicleSide\":\"both\"}}" })
        @Expect(filled.constraints.vehicleSide, "both")
        let failing: (String) -> String = { _: String => throw Exception("down") }
        let broken = buildSearchIntent("подшипник передний", stage: failing)
        @Expect(phraseTexts(broken), ["передний подшипник"])
        @Expect(parseSplitStageOutput("not json").isNone(), true)
        @Expect(parseExpansionStageOutput("{\"phrases\":[{\"text\":\"a\"}]}").isNone(), true)
    }

    @TestCase
    func comparesRussianWordsByStem(): Unit {
        @Expect(wordsShareStem("свечи", "свеча"), true)
        @Expect(wordsShareStem("свеча", "стойка"), false)
        @Expect(wordsShareStem("ось", "осн"), false)
        @Expect(wordsShareStem("ось", "ось"), true)
        @Expect(searchTerms(buildSearchIntent("Пыльник")), ["пыльник", "защитный чехол"])
    }
}
