package carmax_server.services

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*

func names(items: ?Array<ProposalItem>): Array<String> {
    (items ?? []) |> map { item: ProposalItem => item.name } |> collectArray
}

let DOUBTFUL_ITEMS = [ProposalItem("Сальник коленвала", "", "коренной сальник"),
    ProposalItem("Сальник привода правый", "Сальник нужен на привод или на полуось?", ""),
    ProposalItem("Колодки тормозные задние", "", "")]

@Test
class ListProposalTest {
    @TestCase
    func readsTheListBackAndAsksTheFixedQuestion(): Unit {
        let text = buildListProposalMessage(proposalNames(["ШРУС наружный", "Колодки тормозные передние"]))
        @Expect(text.contains("1) ШРУС наружный"), true)
        @Expect(text.contains("2) Колодки тормозные передние"), true)
        @Expect(text.endsWith(LIST_CONFIRM_QUESTION), true)
        @Expect(buildListProposalMessage(proposalNames(["Фильтр масляный"])).startsWith("Правильно понял, нужна деталь:"), true)
        @Expect(buildListProposalMessage([]), "")
        @Expect(buildListProposalTag(proposalNames([" ", ""])), "")
        @Expect(names(cleanProposalItems(proposalNames(["«Свеча зажигания»", "свеча  зажигания", "Фильтр"]))),
            ["Свеча зажигания", "Фильтр"])
        @Expect(buildListProposalMessage(proposalNames(["Фильтр масляный"]), adding: true)
            .startsWith("Правильно понял, добавить к текущему списку:"), true)
    }

    @TestCase
    func carriesTheListInAnInvisibleTag(): Unit {
        let list = proposalNames(["Втулка \"стабилизатора\" [передняя]", "Опора двигателя правая"])
        let message = "${buildListProposalMessage(list)}\n${buildListProposalTag(list)}"
        @Expect(names(readListProposalItems(message)), ["Втулка стабилизатора [передняя]", "Опора двигателя правая"])
        @Expect(readListProposalItems("Привет").isNone(), true)
        @Expect(readListProposalItems("[SYSTEM_META: list_proposal=\"zz\"]").isNone(), true)
        let doubtful = "${buildListProposalMessage(DOUBTFUL_ITEMS)}\n${buildListProposalTag(DOUBTFUL_ITEMS)}"
        let read = readListProposalItems(doubtful).getOrThrow()
        @Expect(names(read), ["Сальник коленвала", "Сальник привода правый", "Колодки тормозные задние"])
        @Expect(read[1].question, "Сальник нужен на привод или на полуось?")
        @Expect(buildListEditPrompt(read, "на полуось")
            .contains("2) Сальник привода правый  [ты спросил: Сальник нужен на привод или на полуось?]"), true)
    }

    @TestCase
    func classifiesPlainAnswersWithoutAModel(): Unit {
        for (reply in ["да", "Да!", "верно", "всё верно", "ок", LIST_CONFIRM_REPLY]) {
            @Expect(classifyListReply(reply), "confirm")
        }
        for (reply in ["нет", LIST_FIX_REPLY]) {
            @Expect(classifyListReply(reply), "fix")
        }
        for (reply in ["да, только задние", "убери второе", "а сколько стоит доставка?"]) {
            @Expect(classifyListReply(reply), "")
        }
    }

    @TestCase
    func readsTheEditContract(): Unit {
        @Expect(buildListEditPrompt(proposalNames(["Фильтр масляный", "Свеча зажигания"]), "убери свечи").contains("убери свечи"), true)
        let update = parseListEditResponse("```json\n{\"action\":\"update\",\"items\":[\"Фильтр масляный\",\"Фильтр масляный\"]}\n```")
            .getOrThrow()
        @Expect("${update.action}|${update.items}", "update|[Фильтр масляный]")
        @Expect(parseListEditResponse("{\"action\":\"confirm\",\"items\":[\"x\"]}").getOrThrow().items.size, 0)
        @Expect(parseListEditResponse("{\"action\":\"cancel\"}").getOrThrow().action, "cancel")
        @Expect(parseListEditResponse("{\"action\":\"maybe\"}").isNone(), true)
        @Expect(parseListEditResponse("{\"action\":\"update\",\"items\":[]}").isNone(), true)
        @Expect(parseListEditResponse("не знаю").isNone(), true)
        @Expect(editProposedList(proposalNames(["Фильтр"]), "убери", None).isNone(), true)
    }

    @TestCase
    func showsDoubtsAndSlangOnTheReadBack(): Unit {
        let text = buildListProposalMessage(DOUBTFUL_ITEMS)
        @Expect(text.contains("1) Сальник коленвала (вы написали: «коренной сальник»)"), true)
        @Expect(text.contains("2) Сальник привода правый ❓"), true)
        @Expect(text.contains("Не уверен:\n❓ 2) Сальник нужен на привод или на полуось?"), true)
        @Expect(readBackNames(text), Some(["Сальник коленвала", "Сальник привода правый", "Колодки тормозные задние"]))
        let reminder = buildListProposalReminder(DOUBTFUL_ITEMS)
        @Expect(reminder.contains("(3 поз.)"), true)
        @Expect(reminder.endsWith(LIST_CONFIRM_QUESTION), true)
        @Expect(fixedReplyChoices(reminder).map { c: (String, String) => c[1] }, [LIST_CONFIRM_REPLY, LIST_FIX_REPLY])
        @Expect(sameReadBack(["Фильтр", "Свеча"], ["фильтр", "свеча"]), true)
        @Expect(sameReadBack(["Фильтр"], ["Фильтр", "Свеча"]), false)
    }

    @TestCase
    func decidesWhatToDoWithAnUnavailablePart(): Unit {
        @Expect(fixedReplyChoices("Нашёл… Но подходящих предложений сейчас нет.\n\n${PART_UNAVAILABLE_QUESTION}").map {
            c: (String, String) => c[1] }, [PART_SKIP_REPLY, PART_ORIGINAL_REPLY])
        @Expect(fixedReplyChoices(buildPartUnavailableReminder("Опора пружины")).isEmpty(), false)
        let tag = buildPartUnavailableTag(UnavailablePart("Опора пружины подвески", "48157-30060", 42))
        let read = readPartUnavailableTag("Текст\n${tag}").getOrThrow()
        @Expect("${read.name}|${read.oem}|${read.queueItemId}", "Опора пружины подвески|48157-30060|Some(42)")
        @Expect(readPartUnavailableTag("Привет").isNone(), true)
        for (text in [PART_SKIP_REPLY, "не надо", "Не нужна", "нет", "пропусти", "дальше", "давай дальше", "не надо заказывать"]) {
            @Expect(classifyPartUnavailableReply(text), "skip")
        }
        for (text in [PART_ORIGINAL_REPLY, "закажите оригинал", "давайте под заказ", "оригинал"]) {
            @Expect(classifyPartUnavailableReply(text), "original")
        }
        for (text in ["сколько ждать доставку?", "а оригинал сколько стоит?", "не надо заказывать?", "да"]) {
            @Expect(classifyPartUnavailableReply(text), "")
        }
        let regular = CartItem()
        regular.partName = "Сальник коленвала"
        regular.partPrice = 6400.0
        regular.deliveryLabel = "Астана"
        let special = specialOrderCartItem("Опора пружины подвески", "48157-30060", None)
        let summary = formatCartSummary(Cart(1, "open", [regular, special], "", None), 0.0)
        @Expect(summary.contains("Опора пружины подвески (оригинал, под заказ)\n   цену и срок поставки подтвердит менеджер"), true)
        @Expect(summary.contains("Итого: 6"), true)
        @Expect(summary.contains("+ под заказ: 1 поз."), true)
        let line = findEnrichedParts([orderLineOf(special)], [], 0.0)[0]
        @Expect("${line.matched}|${line.article}|${line.partPrice}|${line.source}", "true|48157-30060|0.000000|special_order")
    }

    @TestCase
    func knowsWhenTheCustomerWantsTheListToMoveOn(): Unit {
        for (text in ["", "дальше", "Далее!", "ну что там?", "что там с колодками", "покажи что нашёл", "какие есть варианты?",
            "нашли?", "продолжай", "следующую позицию"]) {
            @Expect(isQueueNudge(text), true)
        }
        for (text in ["а доставка есть?", "спасибо", "сколько стоит доставка в Караганду?"]) {
            @Expect(isQueueNudge(text), false)
        }
    }
}
