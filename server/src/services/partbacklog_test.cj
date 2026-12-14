package carmax_server.services

import std.unittest.*
import std.unittest.testmacro.*

func backlogItem(id: Int64, query: String, status!: String = "pending", question!: String = ""): QueueItem {
    let item = QueueItem(id, id, query, status)
    item.detailQuestion = question
    item
}

func signalText(signal: ?QueueSignal): String {
    match (signal) {
        case Some(found) => "${found.kind}${found.item.map { item: QueueItem => ":${item.id}" } ?? ""}"
        case None => "none"
    }
}

@Test
class PartBacklogTest {
    @TestCase
    func readsWhatAMessageSaysAboutTheBacklog(): Unit {
        let open = PartQueue(1, [backlogItem(1, "ШРУС левый", status: "awaiting_detail"),
            backlogItem(2, "подушка нижняя передняя", status: "searched")])
        @Expect(signalText(readQueueSignal("потом подушка которая снизу спереди стоит", open)), "none")
        @Expect(signalText(readQueueSignal("ещё масляный фильтр", open)), "none")
        for (text in ["отмена", "забудь", "нет, вместо ШРУСы подушку", "начнём заново", "давайте сначала"]) {
            @Expect(signalText(readQueueSignal(text, open)), "reset")
        }
        @Expect(signalText(readQueueSignal("не надо ШРУС", open)), "drop:1")
        @Expect(signalText(readQueueSignal("уберите подушку", open)), "drop:2")
        @Expect(signalText(readQueueSignal("уберите передний суппорт", open)), "edit")
        @Expect(signalText(readQueueSignal("мне нужен только один датчик", open)), "edit")
        @Expect(stripResetSignal("нет, вместо ШРУСы подушку", PartQueue(1, [backlogItem(1, "ШРУС левый")])), "подушку")
        @Expect(stripResetSignal("забудь, нужен масляный фильтр", None), "нужен масляный фильтр")
    }

    @TestCase
    func readsOnePartNamedOnItsOwn(): Unit {
        for ((text, query) in [("левый ШРУС", "ШРУС левый"), ("у вас есть передний правый рычаг", "рычаг передний правый"),
            ("подушка нижняя передняя", "подушка нижняя передняя")]) {
            @Expect(singlePartQuery(text) ?? "", query)
        }
        for (text in ["а сколько это стоит?", "спасибо", "наружный", "CTR", "ок"]) {
            @Expect(singlePartQuery(text).isNone(), true)
        }
    }

    @TestCase
    func readsTheAnswerToAParkedQuestion(): Unit {
        for ((text, answer) in [("наружный", "наружный"), ("Внутренний.", "Внутренний"), ("2.0 бензин", "2.0 бензин"),
            ("с ABS", "с ABS")]) {
            @Expect(readDetailAnswer(text) ?? "", answer)
        }
        for (text in ["потом подушка которая снизу спереди стоит", "а доставка сколько?", "да", "нет", "отмена", "пропустить"]) {
            @Expect(readDetailAnswer(text).isNone(), true)
        }
        @Expect(partDetailTag(42), "[SYSTEM_META: part_detail=\"42\"]")
        @Expect(readPartDetailTag("Вопрос\n${partDetailTag(42)}") ?? 0, 42)
        @Expect(partDetailTag(0), "")
        @Expect(readPartDetailTag("no tag").isNone(), true)
    }

    @TestCase
    func groupsOpenPartsByWhoTheyWaitOn(): Unit {
        @Expect(formatOpenItemsLine(PartQueue(1, [backlogItem(1, "ШРУС левый", status: "awaiting_detail"),
            backlogItem(2, "опора двигателя", status: "searched"), backlogItem(3, "фильтр", status: "selected")])),
            "Жду вашего выбора: опора двигателя.\nЖду уточнения: ШРУС левый.")
        @Expect(formatOpenItemsLine(PartQueue(1, [backlogItem(1, "втулки стабилизатора"),
            backlogItem(2, "колодки передние", status: "searched"), backlogItem(3, "диски задние", status: "searched")])),
            "В работе: втулки стабилизатора.\nЖду вашего выбора: колодки передние, диски задние.")
        @Expect(formatOpenItemsLine(PartQueue(1, [backlogItem(1, "ШРУС левый", status: "awaiting_detail"),
            backlogItem(2, "фильтр", status: "selected")])), "")
        @Expect(formatOpenItemsLine(None), "")
        @Expect(formatDetailReask(backlogItem(1, "ШРУС левый", status: "awaiting_detail",
            question: "Чтобы подобрать деталь точно, нужно уточнение: наружный или внутренний?\n\nНапишите, пожалуйста, эти данные — и я продолжу поиск.")),
            "По «ШРУС левый»: наружный или внутренний?")
    }
}
