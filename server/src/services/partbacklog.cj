package carmax_server.services

import std.collection.*
import std.convert.*
import std.regex.*
import std.unicode.*

public class QueueSignal {
    public QueueSignal(public let kind: String, public let item!: ?QueueItem = None) {}
}

let RESET_SIGNALS = phrases(["отмена", "отменить", "отмени", "отмените", "отменяю", "забудь", "забудьте", "нет~,~вместо",
    "нет~.~вместо", "нет~!~вместо", "нет~-~вместо", "нет~вместо"].concat(["начнем", "давай", "давайте"] |> flatMap { lead: String =>
    ["", " все"] |> flatMap { all: String => ["с начала", "заново", "сначала"] |> map { how: String => "${lead}${all} ${how}" } }
} |> collectArray))
let DROP_SIGNALS = phrases(["не надо", "не нужн*", "не ищ*", "убер*", "убрать", "убрати", "удал*", "отмени", "отмените"])
let DETAIL_TAG = Regex("\\[SYSTEM_META:\\s*part_detail=\"(\\d+)\"\\]")
let DETAIL_PREFIX = "чтобы подобрать деталь точно, нужно уточнение:"
let DETAIL_SUFFIX = "напишите, пожалуйста, эти данные — и я продолжу поиск."
let MAX_DETAIL_ANSWER = 60
let STEM_MIN_WORD = 3
let STEM_LENGTH = 4

func headStem(query: String): String {
    let head = (normalizeQueueQuery(query).split(" ") |> filter { word: String => word.toRuneArray().size >= STEM_MIN_WORD } |>
        first) ?? ""
    let runes = head.toRuneArray()
    String(runes[..min(STEM_LENGTH, runes.size)])
}

func namedQueueItems(queue: ?PartQueue, text: String): Array<QueueItem> {
    let words = normalizeQueueQuery(text).split(" ", removeEmpty: true)
    let open = queue.map { q: PartQueue => q.open() } ?? []
    open |> filter { item: QueueItem =>
        let stem = headStem(item.query)
        stem != "" && (words |> any { word: String => word.startsWith(stem) })
    } |> collectArray
}

public func readQueueSignal(text: String, queue: ?PartQueue): ?QueueSignal {
    if (text.trimAscii() == "") {
        return None
    }
    let lowered = lowerRunes(text)
    let drops = findPhrase(lowered, DROP_SIGNALS).isSome() || isCartEditIntent(text)
    if (drops) {
        let named = namedQueueItems(queue, text)
        if (named.size == 1) {
            return QueueSignal("drop", item: named[0])
        }
    }
    if (findPhrase(lowered, RESET_SIGNALS).isSome()) {
        return QueueSignal("reset")
    }
    if (drops) { QueueSignal("edit") } else { None }
}

public func stripResetSignal(text: String, queue: ?PartQueue): String {
    let stems = (queue.map { q: PartQueue => q.open() } ?? []) |> map { item: QueueItem => headStem(item.query) } |>
        filter { stem: String => stem != "" } |> collectArray
    let kept = removePhrases(text, RESET_SIGNALS).split(" ", removeEmpty: true) |> filter { word: String =>
        let key = normalizeQueueQuery(word)
        !(stems |> any { stem: String => key.startsWith(stem) })
    } |> collectArray
    let runes = String.join(kept, delimiter: " ").toRuneArray()
    var start = 0
    while (start < runes.size && (runes[start].isWhiteSpace() || ",.;:!-".contains(String(runes[start])))) {
        start++
    }
    squeezeSpaces(String(runes[start..]))
}

func restoreCase(query: String, source: String): String {
    let spelled = HashMap<String, String>()
    let runes = source.toRuneArray()
    var start = 0
    while (start < runes.size) {
        var end = start
        while (end < runes.size && (runes[end].isLetter() || runes[end].isNumber() || runes[end] == r'-')) {
            end++
        }
        if (end > start) {
            let word = String(runes[start..end])
            spelled[word.toLower()] = word
            start = end
        } else {
            start++
        }
    }
    String.join(query.split(" ") |> map { word: String =>
        match (spelled.get(word.toLower())) {
            case Some(original) where (original.toRuneArray().size >= 2 && original == original.toUpper() &&
                (original.toRuneArray() |> any { rune: Rune => rune.isLetter() })) ||
                (original.toRuneArray() |> any { rune: Rune => rune.isAsciiLetter() }) => original
            case _ => word
        }
    } |> collectArray, delimiter: " ")
}

public func singlePartQuery(listText: String): ?String {
    if (!namesPart(listText)) {
        return None
    }
    let parts = parsePartRequests(listText)
    if (parts.size != 1) {
        return None
    }
    let query = partQueryText(parts[0]).trimAscii()
    if (query == "") { None } else { restoreCase(query, listText) }
}

public func partDetailTag(queueItemId: Int64): String {
    if (queueItemId > 0) { "[SYSTEM_META: part_detail=\"${queueItemId}\"]" } else { "" }
}

public func readPartDetailTag(message: String): ?Int64 {
    DETAIL_TAG.find(message, group: true).flatMap { found: MatchData => found.matchString(1) }.flatMap { id: String => Int64.tryParse(id) }.
        flatMap { id: Int64 => if (id > 0) { id } else { None } }
}

public func readDetailAnswer(text: String): ?String {
    let value = squeezeSpaces(text)
    let runes = value.toRuneArray()
    if (value == "" || runes.size > MAX_DETAIL_ANSWER || value.contains("?")) {
        return None
    }
    let hasWord = (0..runes.size - 1) |> any { i: Int64 => runes[i].isLetter() && runes[i + 1].isLetter() }
    if (!hasWord && !(runes |> any { rune: Rune => isDigitRune(rune) })) {
        return None
    }
    if (namesPart(value) || isAffirmative(value) || isNegative(value) || isSkipIntent(value) || isCheckoutIntent(value) ||
        readQueueSignal(value, None).isSome()) {
        return None
    }
    var end = runes.size
    while (end > 0 && ".!,;".contains(String(runes[end - 1]))) {
        end--
    }
    String(runes[..end])
}

public func formatDetailReask(item: QueueItem): String {
    var question = squeezeSpaces(item.detailQuestion.replace("\n", " "))
    if (ruLower(question).startsWith(DETAIL_PREFIX)) {
        question = question[DETAIL_PREFIX.size..].trimAscii()
    }
    let suffixAt = ruLower(question).indexOf(DETAIL_SUFFIX.replace("ё", "е"))
    if (let Some(at) <- suffixAt) {
        question = question[..at].trimAscii()
    }
    "По «${item.query}»: ${if (question == "") { "уточните, пожалуйста, какая именно нужна." } else { question }}"
}

public func formatParkedSkip(item: QueueItem): String {
    "По «${item.query}» уточнения не было — пропускаю."
}

public func formatOpenItemsLine(queue: ?PartQueue): String {
    let open = queue.map { q: PartQueue => q.open() } ?? []
    if (open.size < 2) {
        return ""
    }
    let line = { label: String, status: String =>
        let names = open |> filter { item: QueueItem => item.status == status } |> map { item: QueueItem => item.query } |>
            collectArray
        if (names.isEmpty()) { "" } else { "${label}: ${String.join(names, delimiter: ", ")}." }
    }
    String.join([line("В работе", "pending"), line("Жду вашего выбора", "searched"), line("Жду уточнения", "awaiting_detail")] |>
        filter { text: String => text != "" } |> collectArray, delimiter: "\n")
}
