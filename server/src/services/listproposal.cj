package carmax_server.services

import std.collection.*
import std.regex.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.util.*

public let LIST_CONFIRM_QUESTION = "Всё верно? Если да — начну поиск. Если нет — напишите, что исправить."
public let LIST_CONFIRM_REPLY = "Да, всё верно"
public let LIST_FIX_REPLY = "Исправить список"
public let LIST_CHANGED_NOTE = "Этот список уже изменился — подтвердите, пожалуйста, актуальный вариант."
public let LIST_FIX_PROMPT = "Напишите, что исправить: какую позицию убрать, добавить или уточнить."
public let LIST_CANCELLED_NOTE = "Хорошо, список отменил. Если понадобятся запчасти — просто напишите."
const MAX_PROPOSAL_NAME = 120
const MAX_PROPOSAL_QUESTION = 200
const MAX_PROPOSAL_HEARD = 60
const MAX_PROPOSAL_ITEMS = 12
const MAX_EDIT_REPLY = 1000
const LIST_EDIT_TOKENS = 300
let LIST_PROPOSAL_TAG = Regex("\\[SYSTEM_META:\\s*list_proposal=\"[0-9a-f]*\"\\]")
let LIST_CONFIRM_WORDS = Regex("^(?:ок|окей|(?:ок|оk)\\.?|да[,\\s]+(?:всё|все)?\\s*верно|да[,\\s]+так|(?:всё|все)\\s+так|так|" +
    "подходит|ищи(?:те)?|давай(?:те)?\\s+ищи(?:те)?|начинай(?:те)?|да[,\\s]+ищи(?:те)?)$")
let LIST_EDIT_ACTIONS = ["confirm", "update", "cancel", "other"]

public class ProposalItem {
    ProposalItem(public let name: String, public let question: String, public let heard: String) {}
}

func cleanProposalText(value: String, limit: Int64): String {
    let runes = collapseSpaces(value.replace("«", "").replace("»", "").replace("\"", "").replace("`", "")
        .replace("\n", " ").replace("\t", " ")).toRuneArray()
    String(runes[..min(runes.size, limit)]).trimAscii()
}

public func cleanProposalItems(entries: Array<ProposalItem>): Array<ProposalItem> {
    let seen = HashSet<String>()
    let out = ArrayList<ProposalItem>()
    for (entry in entries) {
        let name = cleanProposalText(entry.name, MAX_PROPOSAL_NAME)
        let key = lower(name)
        if (name == "" || seen.contains(key)) {
            continue
        }
        seen.add(key)
        let question = cleanProposalText(entry.question, MAX_PROPOSAL_NAME)
        let questionRunes = question.toRuneArray()
        let heard = cleanProposalText(entry.heard, MAX_PROPOSAL_HEARD)
        out.add(ProposalItem(name, String(questionRunes[..min(questionRunes.size, MAX_PROPOSAL_QUESTION)]),
            if (lower(heard) == key) { "" } else { heard }))
        if (out.size >= MAX_PROPOSAL_ITEMS) {
            break
        }
    }
    out.toArray()
}

public func proposalFromExtraction(items: Array<ExtractedPart>, colloquial!: (ExtractedPart) -> Bool = { _: ExtractedPart => false }):
    Array<ProposalItem> {
    items |> map { item: ExtractedPart =>
        ProposalItem(item.partName, if (item.confidence == "low") { item.question } else { "" },
            if (colloquial(item)) { item.raw } else { "" })
    } |> collectArray
}

public func proposalNames(names: Array<String>): Array<ProposalItem> {
    names |> map { name: String => ProposalItem(name, "", "") } |> collectArray
}

public func buildListProposalMessage(entries: Array<ProposalItem>, adding!: Bool = false): String {
    let list = cleanProposalItems(entries)
    if (list.isEmpty()) {
        return ""
    }
    let head = if (adding) {
        "Правильно понял, добавить к текущему списку:"
    } else if (list.size == 1) {
        "Правильно понял, нужна деталь:"
    } else {
        "Правильно понял, нужны детали:"
    }
    let lines = ArrayList<String>()
    let doubts = ArrayList<String>()
    for (i in 0..list.size) {
        let item = list[i]
        let heard = if (item.heard != "") { " (вы написали: «${item.heard}»)" } else { "" }
        lines.add("${i + 1}) ${item.name}${heard}${if (item.question != "") { " ❓" } else { "" }}")
        if (item.question != "") {
            doubts.add("❓ ${i + 1}) ${item.question}")
        }
    }
    let doubtBlock = if (doubts.isEmpty()) { "" } else { "\n\nНе уверен:\n${String.join(doubts.toArray(), delimiter: "\n")}" }
    "${head}\n${String.join(lines.toArray(), delimiter: "\n")}${doubtBlock}\n\n${LIST_CONFIRM_QUESTION}"
}

public func buildListProposalReminder(entries: Array<ProposalItem>): String {
    let list = cleanProposalItems(entries)
    if (list.isEmpty()) {
        return ""
    }
    let names = (0..list.size) |> map { i: Int64 => "${i + 1}) ${list[i].name}" } |> collectArray
    "📋 Список ждёт подтверждения (${list.size} поз.): ${String.join(names, delimiter: "; ")}\n${LIST_CONFIRM_QUESTION}"
}

public func buildListProposalTag(entries: Array<ProposalItem>): String {
    let list = cleanProposalItems(entries)
    if (list.isEmpty()) {
        return ""
    }
    let payload = list |> map { item: ProposalItem =>
        if (item.question == "" && item.heard == "") {
            (JsonString(item.name) as JsonValue).getOrThrow()
        } else {
            let entry = jsonObjectOf([("n", JsonString(item.name))])
            if (item.question != "") {
                entry.put("q", JsonString(item.question))
            }
            if (item.heard != "") {
                entry.put("h", JsonString(item.heard))
            }
            (entry as JsonValue).getOrThrow()
        }
    } |> collectArrayList
    metaTag("list_proposal", JsonArray(payload))
}

public func readListProposalItems(message: String): ?Array<ProposalItem> {
    let list = tagJson(message, LIST_PROPOSAL_TAG).flatMap { value: JsonValue => value as JsonArray } ?? return None
    let items = cleanProposalItems(list.getItems() |> map { entry: JsonValue =>
        match (entry) {
            case object: JsonObject => ProposalItem(jsonText(object, "n"), jsonText(object, "q"), jsonText(object, "h"))
            case text: JsonString => ProposalItem(text.getValue(), "", "")
            case _ => ProposalItem("", "", "")
        }
    } |> collectArray)
    if (items.isEmpty()) { None } else { items }
}

public func readBackNames(text: String): ?Array<String> {
    let names = ArrayList<String>()
    for (raw in text.split("\n")) {
        let line = raw.trimAscii()
        if (line.startsWith("Не уверен") || line.startsWith("❓")) {
            break
        }
        let close = line.indexOf(")") ?? continue
        let digits = line[..close]
        if (digits == "" || !(digits.toRuneArray() |> all { r: Rune => r.isAsciiNumber() })) {
            continue
        }
        var name = line[close + 1..].trimAscii()
        if (name.endsWith("❓")) {
            name = name[..name.size - "❓".size].trimAscii()
        }
        if (let Some(heard) <- name.indexOf(" (вы написали: «")) {
            if (name.endsWith("»)")) {
                name = name[..heard].trimAscii()
            }
        }
        let cleaned = cleanProposalText(name, MAX_PROPOSAL_NAME)
        if (cleaned != "") {
            names.add(cleaned)
        }
    }
    if (names.isEmpty()) { None } else { names.toArray() }
}

public func sameReadBack(left: Array<String>, right: Array<String>): Bool {
    let key = { names: Array<String> =>
        String.join(cleanProposalItems(proposalNames(names)) |> map { item: ProposalItem => lower(item.name) } |> collectArray,
            delimiter: "|")
    }
    key(left) == key(right)
}

public func classifyListReply(text: String): String {
    let value = text.trimAscii()
    if (value == "") {
        return ""
    }
    let bare = trimChars(lower(value), "", "!., ")
    if (value == LIST_CONFIRM_REPLY || isAffirmative(value) || LIST_CONFIRM_WORDS.find(bare).isSome()) {
        "confirm"
    } else if (value == LIST_FIX_REPLY || isNegative(value)) {
        "fix"
    } else {
        ""
    }
}

public func buildListEditPrompt(items: Array<ProposalItem>, reply: String): String {
    let list = cleanProposalItems(items)
    let lines = (0..list.size) |> map { i: Int64 =>
        "${i + 1}) ${list[i].name}${if (list[i].question != "") { "  [ты спросил: ${list[i].question}]" } else { "" }}"
    } |> collectArray
    let runes = reply.toRuneArray()
    "Ты — приёмщик в магазине автозапчастей. Ты прочитал клиенту список деталей и спросил, всё ли верно.\n\n" +
        "СПИСОК:\n${String.join(lines, delimiter: "\n")}\n\nОТВЕТ КЛИЕНТА:\n\"\"\"\n${String(runes[..min(runes.size, MAX_EDIT_REPLY)])}\n" +
        "\"\"\"\n\nВерни СТРОГО JSON без markdown: {\"action\":\"\",\"items\":[]}\n\naction:\n" +
        "- \"confirm\" — клиент согласен со списком как есть.\n" +
        "- \"update\" — клиент исправил список: убрал, добавил или уточнил позицию, или ответил на твой вопрос в квадратных " +
        "скобках. В \"items\" верни ВЕСЬ новый список (позиции, которых клиент не касался, — без изменений), по одной детали на " +
        "элемент, каталожными названиями для легкового автомобиля на русском: разговорное название переведи в каталожное " +
        "(«граната» → «ШРУС наружный»), уточнения положения (передний/задний, левый/правый) сохрани. Без марки машины, VIN, " +
        "бренда и количества.\n" +
        "- \"cancel\" — клиенту больше ничего не нужно.\n" +
        "- \"other\" — ответ не про этот список.\n" +
        "При \"confirm\", \"cancel\" и \"other\" верни \"items\": []."
}

public class ListEdit {
    ListEdit(public let action: String, public let items: Array<String>) {}
}

public func parseListEditResponse(content: String): ?ListEdit {
    let text = content.replace("```json", "").replace("```", "").trimAscii()
    let start = text.indexOf("{") ?? return None
    let end = text.lastIndexOf("}") ?? return None
    if (end <= start) {
        return None
    }
    let parsed = try { JsonValue.fromStr(text[start..end + 1]).asObject() } catch (_: Exception) { return None }
    let action = jsonText(parsed, "action").trimAscii()
    if (!LIST_EDIT_ACTIONS.contains(action)) {
        return None
    }
    if (action != "update") {
        return ListEdit(action, [])
    }
    let items = cleanProposalItems(proposalNames(jsonStrings(parsed.get("items")))) |> map { item: ProposalItem => item.name } |>
        collectArray
    if (items.isEmpty()) { None } else { ListEdit(action, items) }
}

public func editProposedList(items: Array<ProposalItem>, reply: String, task: ?TaskModel): ?ListEdit {
    let model = task ?? return None
    try {
        parseListEditResponse(model.ask("list-edit", buildListEditPrompt(items, reply), LIST_EDIT_TOKENS))
    } catch (e: Exception) {
        println("[ListProposal] edit call failed")
        None
    }
}

let QUEUE_NUDGE = Regex("^(?:\\?+|ну\\??|го|жду|next|continue|дальше|далее|продолж${LETTER}*|следующ${LETTER}*(?:\\s+${LETTER}+)?|" +
    "(?:ну\\s+)?(?:что|как|чо|чё|че|шо)\\s+там(?:\\s+(?:с|по)\\s+.+)?\\??|покаж${LETTER}*(?:\\s+${LETTER}+){0,3}|" +
    "показыва${LETTER}*(?:\\s+${LETTER}+){0,2}|(?:какие|что)\\s+(?:есть\\s+)?вариант${LETTER}*\\??|нашл${LETTER}*\\??|нашел\\??|" +
    "готово\\??|ищи${LETTER}*\\s+дальше)$")
const MAX_NUDGE_CHARS = 60

public func isQueueNudge(text: String): Bool {
    let value = trimChars(lower(text).trimAscii().replace("ё", "е"), "", "!.,) ")
    if (value == "") {
        return true
    }
    if (value.toRuneArray().size > MAX_NUDGE_CHARS) {
        return false
    }
    QUEUE_NUDGE.find(value).isSome()
}
