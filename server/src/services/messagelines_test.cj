package carmax_server.services

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*

let CORPUS_M2 = "Ssang yong kyron\n2013\n2.3 бензин\nКоробка механика\nVin:KPTS0A16SDP000023\nВыжимной подшипник есть?"
let CORPUS_M3 = "Здравствуйте. Есть ли у вас в продаже топливный фильтр на Тойоту Хайлюкс Пикап,\n2012 г.в., вин-код AHTFZ29G300000075 ?"
let CORPUS_M4 = "Есть такие дворники на авто в наличии?"
let CORPUS_M5 = "Здравствуйте!\nПишу из приложения 2ГИС.\nУ вас есть реле аварейки на мазду 6\n2003года\nJMZGG14F500000031\nВинкод авто"
let CORPUS_M6 = "Лямбда зонт\nВерхний\nKMHLN41GBNU000042\nЕлантра 2023 2л"
let CORPUS_M7 = "JTHBF30G600000053\nЛевая граната\nПотом подушка которая снизу спереди стоит"
let CORPUS_M8 = "Здравствуйте! Пишу из приложения 2ГИС.\nи цену пожалуйста\nвоздушный фильтр"
let CORPUS_M9 = "Броне провод на мерс202 94г дорест ест?"
let TRANSCRIPT_C =
    "давай ка побери мне стойки стабилизатора, втулки стабилизатора, колодки, и амортизаторы все переднее на elantra 2018 2.0"

func lineKinds(text: String): Array<String> {
    text.split("\n") |> map { line: String => classifyLine(line) } |> collectArray
}

func gateParts(text: String): Array<VehiclePart> {
    parsePartRequests(prepareRequestText(text).text, vehicleSpan: parseVehicleMention(text)?.span ?? "")
}

func gateNames(text: String): Array<String> {
    gateParts(text) |> map { part: VehiclePart => part.name } |> collectArray
}

func scopeOf(text: String): String {
    match (readListScope(text)) {
        case Some(scope) => "${scope.position}|${scope.side}"
        case None => "none"
    }
}

@Test
class MessageLinesTest {
    @TestCase
    func classifiesEachLineBeforeAnythingSplits(): Unit {
        @Expect(lineKinds(CORPUS_M2), ["vehicle", "vehicle", "vehicle", "vehicle", "vin", "part"])
        @Expect(lineKinds(CORPUS_M5), ["boilerplate", "boilerplate", "part", "vehicle", "vin", "vin"])
        @Expect(lineKinds(CORPUS_M6), ["part", "modifier", "vin", "vehicle"])
        @Expect(lineKinds(CORPUS_M8), ["boilerplate", "price_request", "part"])
        @Expect(prepareRequestText(CORPUS_M8).priceRequested, true)
        @Expect(prepareRequestText(CORPUS_M3).text.contains("2012"), false)
        @Expect(ruLower(prepareRequestText(CORPUS_M3).text).contains("вин"), false)
        for ((line, kind) in [("колодки передние", "part"), ("подушка двигателя", "part"), ("масло 5w30 4 литра", "part"),
            ("2 шт", "modifier"), ("левый и правый", "modifier"), ("цена?", "price_request"), ("Добрый день!", "boilerplate")]) {
            @Expect(classifyLine(line), kind)
        }
    }

    @TestCase
    func keepsTheCarAndTheChatterOutOfTheParts(): Unit {
        @Expect(parsePartList(prepareRequestText(CORPUS_M2).text)[0].size, 0)
        @Expect(gateNames(CORPUS_M2), ["выжимной подшипник сцепления"])
        @Expect(prepareRequestText(CORPUS_M5).text.split("\n").size, 1)
        @Expect(prepareRequestText(CORPUS_M6).text, "Лямбда зонт верхний")
        @Expect(parsePartList(prepareRequestText(CORPUS_M7).text)[0], ["Левая граната", "подушка которая снизу спереди стоит"])
        let m7 = gateParts(CORPUS_M7)
        @Expect(m7 |> map { part: VehiclePart => part.name } |> collectArray, ["шрус", "подушка нижняя"])
        @Expect("${m7[0].side}|${m7[0].position}", "left|")
        @Expect("${m7[1].side}|${m7[1].position}", "|front")
        @Expect(gateNames(CORPUS_M8), ["воздушный фильтр"])
        @Expect(gateNames(CORPUS_M3), ["топливный фильтр"])
        @Expect(gateNames(CORPUS_M4), ["щетки стеклоочистителя"])
        @Expect(gateNames(CORPUS_M9), ["высоковольтные провода"])
    }

    @TestCase
    func leavesOneLineMessagesAndRealListsAlone(): Unit {
        for (text in ["передние", "1", "Здравствуйте!", "колодки и диски спереди"]) {
            @Expect(prepareRequestText(text).text, text)
        }
        @Expect(parsePartList(prepareRequestText("колодки\nдиски\nфильтр масляный").text)[0].size, 3)
        @Expect(scopeOf("колодки\nдиски\nвсё переднее"), "front|")
        @Expect(scopeOf("колодки\nдиски спереди"), "none")
    }

    @TestCase
    func readsCarNamesFromRealMessages(): Unit {
        let m9 = parseVehicleMention(CORPUS_M9).getOrThrow()
        @Expect("${m9.make}|${m9.model}|${m9.chassis}|${m9.year ?? 0}|${m9.generation}",
            "Mercedes-Benz|C-Class|W202|1994|дорестайлинг")
        let m5 = parseVehicleMention(CORPUS_M5).getOrThrow()
        @Expect("${m5.make}|${m5.model}|${m5.year ?? 0}", "Mazda|Mazda6|2003")
        let m6 = parseVehicleMention(CORPUS_M6).getOrThrow()
        @Expect("${m6.make}|${m6.model}|${m6.year ?? 0}|${m6.engine}", "Hyundai|Elantra|2023|2.0")
        let m2 = parseVehicleMention(CORPUS_M2).getOrThrow()
        @Expect("${m2.make}|${m2.model}|${m2.year ?? 0}|${m2.engine}", "SsangYong|Kyron|2013|2.3")
        let m3 = parseVehicleMention(CORPUS_M3).getOrThrow()
        @Expect("${m3.make}|${m3.model}|${m3.year ?? 0}", "Toyota|Hilux|2012")
        for ((text, make, model) in [("на мазду 6", "Mazda", "Mazda6"), ("для елантры", "Hyundai", "Elantra"),
            ("на хайлюкс", "Toyota", "Hilux")]) {
            let mention = parseVehicleMention(text).getOrThrow()
            @Expect("${mention.make}|${mention.model}", "${make}|${model}")
        }
        for ((text, make, model, chassis) in [("w210", "Mercedes-Benz", "E-Class", "W210"),
            ("мерс 124", "Mercedes-Benz", "E-Class", "W124"), ("бмв е39", "BMW", "5 Series", "E39"),
            ("e46", "BMW", "3 Series", "E46"), ("honda cl9", "Honda", "Accord", "CL9")]) {
            let mention = parseVehicleMention(text).getOrThrow()
            @Expect("${mention.make}|${mention.model}|${mention.chassis}", "${make}|${model}|${chassis}")
        }
        @Expect(parseVehicleMention("202 рубля").isNone(), true)
        @Expect(parseVehicleMention("колодки 210").isNone(), true)
        let plain = parseVehicleMention("ford focus 2005").getOrThrow()
        @Expect("${plain.chassis}|${plain.generation}|${plain.year ?? 0}", "||2005")
        @Expect(readYear("94г") ?? 0, 1994)
        @Expect(readYear("08 года") ?? 0, 2008)
        @Expect(readYear("2 шт").isNone(), true)
        @Expect(readYear("94").isNone(), true)
    }

    @TestCase
    func readsAScopeSaidOnceForTheWholeList(): Unit {
        for ((text, scope) in [("…и амортизаторы все переднее", "front|"), ("колодки и диски, всё переднее", "front|"),
            ("колодки и диски все передние", "front|"), ("колодки и диски передние все", "front|"),
            ("колодки и диски спереди", "front|"), ("колодки и диски на перед", "front|"),
            ("колодки и барабаны, всё заднее", "rear|"), ("колодки и барабаны сзади", "rear|"),
            ("стойка и рычаг, оба левые", "|left"), ("стойка и рычаг справа", "|right"),
            ("передние колодки и задние диски", "none"), ("колодки и диски", "none"),
            ("все передние колодки и все задние диски", "none")]) {
            @Expect(scopeOf(text), scope)
        }
        let items = applyListScope(TRANSCRIPT_C, [ExtractedPart("стойки стабилизатора", "", "high", "", []),
            ExtractedPart("втулки стабилизатора", "", "high", "", []),
            ExtractedPart("тормозные колодки", "", "low", "Уточните, пожалуйста: нужны передние или задние тормозные колодки?",
                ["передние тормозные колодки", "задние тормозные колодки"]),
            ExtractedPart("передние амортизаторы", "", "high", "", [])])
        @Expect(items |> map { item: ExtractedPart => item.partName } |> collectArray, ["передние стойки стабилизатора",
            "передние втулки стабилизатора", "передние тормозные колодки", "передние амортизаторы"])
        @Expect(items |> all { item: ExtractedPart => item.confidence == "high" && item.question == "" }, true)
        let front = ListScope("front", "")
        @Expect(applyScopeToName("задние колодки", front), "задние колодки")
        @Expect(applyScopeToName("стойка стабилизатора", front), "передняя стойка стабилизатора")
        @Expect(applyScopeToName("рычаг", front), "передний рычаг")
        @Expect(applyScopeToName("крыло", front), "переднее крыло")
        @Expect(applyScopeToName("амортизаторы все", front), "передние амортизаторы")
        let other = applyListScope("рычаг и втулка, всё переднее", [ExtractedPart("рычаг", "", "high", "", []),
            ExtractedPart("втулка", "", "low", "Втулка стабилизатора или втулка рычага?", [])])
        @Expect("${other[1].partName}|${other[1].confidence}", "передняя втулка|low")
        let parts = parsePartRequests(TRANSCRIPT_C, vehicleSpan: parseVehicleMention(TRANSCRIPT_C)?.span ?? "")
        @Expect(parts |> map { part: VehiclePart => partQueryText(part) } |> collectArray, ["стойки стабилизатора передние",
            "втулки стабилизатора передние", "колодки передние", "амортизаторы передние"])
        let perItem = parsePartRequests("передние стойки стабилизатора и задние колодки")
        @Expect(perItem |> map { part: VehiclePart => "${part.name}|${part.position}" } |> collectArray,
            ["стойки стабилизатора|front", "колодки|rear"])
    }
}
