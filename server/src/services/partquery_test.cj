package carmax_server.services

import std.collection.*
import std.env.*
import std.fs.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.http.*
import carmax_server.integrations.*
import carmax_server.storage.*
import carmax_server.util.*

func taskWith(db: Db, replies: Array<String>, calls: ArrayList<String>): TaskModel {
    let transport = { _: String, body: String, _: Array<(String, String)>, _: Duration =>
        calls.add(body)
        let content = replies[min(calls.size - 1, replies.size - 1)]
        WebReply(200, jsonOf([("choices", JsonArray([jsonOf([("message", jsonOf([("role", JsonString("assistant")),
            ("content", JsonString(content))])), ("finish_reason", JsonString("stop"))])]))]).toString())
    }
    TaskModel(db, ChatAgent(ChatTarget("openai", "https://api.example/v1", "gpt-4.1", "sk-test"), None, transport),
        model: "gpt-4.1")
}

func queryOf(model: String, image: String, supplied: String, raw: String, text: String): String {
    let (partName, source) = resolvePartQuery(model, image, supplied, raw, text)
    "${partName}|${source}"
}

func listOf(text: String): String {
    let (parts, reason) = parsePartList(text)
    "${String.join(parts, delimiter: "|")}#${reason}"
}

func pairOf(result: (String, Bool)): String {
    "${result[0]}|${result[1]}"
}

func freshDb(): Db {
    let db = Db(getVariable("TEST_DATABASE_URL") ?? MAXIBOT_TEST_DATABASE)
    db.exec("set client_min_messages = warning; drop schema public cascade; create schema public; " +
        String.fromUtf8(File.readFrom("db/schema.sql")))
    db
}

@Test
class PartQueryTest {
    @TestCase
    func rejectsWhatIsNeverAPart(): Unit {
        @Expect(checkPartNameShape("Укажите исходное название детали."), "instruction_text")
        for (text in ["Укажите название детали", "Пожалуйста, уточните какая деталь нужна", "Напишите артикул",
            "Пришлите фото детали", "Опишите деталь подробнее", "Please provide the part name", "Specify the part",
            "Tell me which part you need"]) {
            @Expect(checkPartNameShape(text), "instruction_text")
        }
        for (text in ["/start", "/help", "/start@carmax_bot", "/RESET"]) {
            @Expect(checkPartNameShape(text), "bot_command")
        }
        for (text in ["Не удалось определить деталь", "Не могу распознать", "Невозможно определить по фото",
            "Unable to identify the part", "I cannot determine the part", "unclear"]) {
            @Expect(checkPartNameShape(text), "model_refusal")
        }
        for (text in ["Салам", "привет", "Здравствуйте!", "спасибо", "hello", "да", "нет"]) {
            @Expect(checkPartNameShape(text), "greeting")
        }
        @Expect(checkPartNameShape("мне нужна деталь для моей машины которую я купил в прошлом году в Астане"), "too_long")
        @Expect(checkPartNameShape("   "), "empty")
        @Expect(checkPartNameShape("???"), "no_letters")
    }

    @TestCase
    func passesWhatACustomerActuallyAsksFor(): Unit {
        for (text in ["кислородный датчик", "Кислородный датчик", "передний правый рычаг", "тормозные колодки",
            "масляный фильтр", "генератор", "амортизатор передний левый", "ШРУС наружный", "граната", "телевизор",
            "сайлентблок", "brake pads", "oil filter", "сүзгі", "4882002030", "MR-968574", "указатель поворота",
            "датчик выбора передач", "рычаг передней подвески правый нижний"]) {
            @Expect(checkPartNameShape(text), "")
        }
    }

    @TestCase
    func resolvesThePartQueryLadder(): Unit {
        @Expect(queryOf("nothing", "", "", "", "Добрый день"), "|")
        @Expect(queryOf("«ничего»", "фильтр салона", "", "", ""), "фильтр салона|image")
        @Expect(queryOf("", "", "", "", "  колодки   передние "), "колодки передние|user_text")
        @Expect(queryOf("", "", "привет спасибо", "", "масляный фильтр"), "масляный фильтр|user_text")
        @Expect(isConversationalFiller("Здравствуйте, мой VIN"), true)
        @Expect(isConversationalFiller("vin 12"), false)
    }

    @TestCase
    func comparesPartNamesBySharedWordsAndPosition(): Unit {
        @Expect(namesSamePart("передний правый рычаг", "рычаг передний правый"), true)
        @Expect(namesSamePart("передний рычаг", "задний рычаг"), false)
        @Expect(namesSamePart("масляный фильтр", "воздушный фильтр салона"), false)
        @Expect(namesSamePart("", "что угодно"), true)
    }

    @TestCase
    func parsesPartLists(): Unit {
        @Expect(listOf("Мне нужны:\n1. Масляный фильтр\n2. Свечи зажигания"), "Масляный фильтр|Свечи зажигания#newline_list")
        @Expect(listOf("нужны 1. фильтр масляный 2. колодки передние"), "фильтр масляный|колодки передние#numbered_list")
        @Expect(listOf("фильтр салона; щётки стеклоочистителя"), "фильтр салона|щётки стеклоочистителя#semicolon_list")
        @Expect(listOf("Нужны колодки, диски и датчик износа"), "колодки|диски|датчик износа#inline_separator")
        @Expect(parsePartList("стойка стабилизатора передняя, правая")[1], "qualified_single_part")
        @Expect(parsePartList("тормозные колодки")[1], "single_part")
        @Expect(parsePartList("оформляем")[1], "control_phrase")
        @Expect(parsePartList("да")[1], "control_phrase")
        @Expect(stripRequestPrefix("Здравствуйте! Мне нужна помпа"), "помпа")
    }

    @TestCase
    func spotsNoisyNamesAndNormalizesExtraction(): Unit {
        @Expect(looksNoisy("колодки"), false)
        @Expect(looksNoisy("нужна сама стойка стабилизатора"), true)
        @Expect(looksNoisy("фильтр масляный на тойоту камри"), true)
        let parsed = JsonValue.fromStr("""
{"items": [{"partName": "«втулка» стабилизатора", "confidence": "low", "question": "Передняя или задняя?",
  "options": ["передняя втулка стабилизатора", "задняя втулка стабилизатора"]},
 {"partName": "втулка стабилизатора", "confidence": "high"}, {"partName": "ок"},
 {"partName": "стойка", "confidence": "low", "question": ""}], "carMentions": ["Camry 2019"]}
""").asObject()
        let (items, mentions) = normalizeExtractionResult(parsed).getOrThrow()
        @Expect(items.size, 2)
        @Expect(items[0].partName, "втулка стабилизатора")
        @Expect(items[0].confidence, "low")
        @Expect(items[0].options.size, 2)
        @Expect(items[1].confidence, "high")
        @Expect(mentions, ["Camry 2019"])
        @Expect(stripVinTokens("нужен рычаг\nJT2BF22K1W0123456"), "нужен рычаг")
    }

    @TestCase
    func refinesAndProfessionalizesThroughTheTaskModel(): Unit {
        let db = freshDb()
        let calls = ArrayList<String>()
        let task = taskWith(db, ["{\"items\": [{\"partName\": \"передняя стойка стабилизатора\", \"confidence\": \"high\"}]}",
            "Стойка стабилизатора передняя"], calls)
        @Expect(pairOf(refinePartName("нужна сама передняя стойка стабилизатора", task)), "передняя стойка стабилизатора|true")
        @Expect(pairOf(professionalizePartName("передняя стойка стабилизатора", task)), "Стойка стабилизатора передняя|true")
        @Expect(calls.size, 2)
        @Expect(refinePartName("нужна сама передняя стойка стабилизатора", task)[0], "передняя стойка стабилизатора")
        @Expect(calls.size, 2)
        let truck = taskWith(db, ["Тормозная камера грузового тягача"], ArrayList<String>())
        @Expect(pairOf(professionalizePartName("тормозная камера", truck)), "тормозная камера|false")
        let vague = taskWith(db, ["Фильтр масляный или воздушный"], ArrayList<String>())
        @Expect(pairOf(professionalizePartName("фильтр", vague)), "фильтр|false")
        let packaging = taskWith(db, ["Комплект задних фрикционных тормозных накладок"], ArrayList<String>())
        @Expect(pairOf(professionalizePartName("колодки задние", packaging)), "колодки задние|false")
        db.close()
    }

    @TestCase
    func runsTheNameGatesInCarMaxsOrder(): Unit {
        let db = freshDb()
        let calls = ArrayList<String>()
        let task = taskWith(db, ["Тормозные колодки передние"], calls)
        let found = resolveSearchPartName(db, "колодки передние JT2BF22K1W0123456", "", "", "", "", "nothing", task, None,
            pickName: { _: Array<String> => None })
        @Expect(found.partName, "Тормозные колодки передние")
        @Expect(found.vin, "JT2BF22K1W0123456")
        let refused = resolveSearchPartName(db, "Укажите название детали", "", "", "", "", "nothing", task, None)
        @Expect(refused.rejected, true)
        @Expect(refused.partName, "")
        let vinOnly = resolveSearchPartName(db, "nothing", "", "", "", "мой вин JT2BF22K1W0123456", "nothing", task, None)
        @Expect(vinOnly.partName, "")
        @Expect(vinOnly.vin, "JT2BF22K1W0123456")
        let kept = resolveSearchPartName(db, "колодки", "", "", "", "", "nothing", task, None,
            pickName: { names: Array<String> => names[0] })
        @Expect(kept.partName, "колодки")
        db.close()
    }
}
