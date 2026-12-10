package carmax_server.services

import std.collection.*
import std.convert.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.util.*

const MIN_SHARED_PREFIX = 3
const MAX_UNSHARED_SUFFIX = 3
const MIN_SHARED_RATIO = 0.6
const MAX_COST_FRACTION = 2
const MAX_COST_MINOR = 999999999999

let COST_MARKER_STEMS = ["стоит", "стоят", "стоила", "стоило", "стоил", "стоимость", "стоимости", "цена", "цену", "цены",
    "ценой", "обойдется"]
let CURRENCY_STEMS = ["тг", "тенге", "тнг", "kzt", "₸"]
let ADD_VERB_STEMS = ["добав", "запиш", "запис", "допиш", "дописа", "впиш", "вписа", "add"]
let NEW_ADJ_STEMS = ["нов"]
let WORK_NOUN_STEMS = ["работ", "услуг"]
let DELETE_VERB_STEMS = ["удал", "убер", "убрат", "сотри", "сотр", "delete", "remove"]
let CHANGE_VERB_STEMS = ["измен", "исправ", "обнов", "перепиш", "переправ", "скоррект", "correct", "update"]
let FIELD_CHANGE_VERB_STEMS = ["помен", "смен", "постав", "сдела"]
let FIELD_NOUN_STEMS = ["стоимост", "цен", "статус", "назван", "описан", "мастер", "механик", "сумм"]
let WORK_TERM_STEMS = ["снят", "сним", "снять", "постав", "установ", "замен", "ремонт", "почин", "диагност", "промыв", "чист",
    "регулиров", "прокач", "шлифов", "сварк", "покрас", "балансиров", "развал", "схожден", "подтяж", "смаз", "заправ",
    "дефектов", "разбор", "сборк", "замер", "шиномонтаж", "проточк", "расточк", "калибров", "настройк", "подключ", "отключ",
    "долив", "слив", "монтаж", "демонтаж", "перебор", "капремонт"]
let LEAD_FILLER_STEMS = ["еще", "и", "а", "также", "тоже", "одна", "один", "одну", "тут", "вот", "давай", "надо", "нужно"]
let TRAIL_FILLERS = ["на", "до", "в", "к", "по", "за", "с"]
let HANDOVER_STEMS = ["теперь", "сейчас", "делает", "делал", "сделал", "заверш", "готов", "закончен", "закончи", "начал",
    "назначен", "запланир"]
let MENTION_FILLER_STEMS = ["оплат", "заплат", "клиент"]
let MENTION_FILLER_WORDS = ["через", "за", "и", "все", "вся", "весь"]
let KASPI_WORDS = ["каспи", "kaspi", "каспий", "переч", "перевод", "карт", "card", "transfer", "qr", "кьюар", "кью ар", "кюар",
    "куар"]
let CASH_WORDS = ["налич", "наликом", "cash"]
let UNPAID_WORDS = ["не оплач", "неоплач", "unpaid", "не плат", "отмен", "сбрось", "сброс"]
let PAID_WORDS = ["оплат", "заплат", "paid"]
let ALL_WORDS = ["все", "вся", "всю", "всех", "всем", "всей"]
let PARTS_WORDS = ["запчаст", "детал", "part"]
let WORKS_WORDS = ["работ", "услуг", "ремонт"]
let STATUS_WORDS: Array<(String, Array<String>)> = [("completed", ["заверш", "готов", "сделан", "закончен", "done", "complete",
    "finish"]), ("in-progress", ["в работ", "делает", "начал", "progress", "ongoing", "started"]),
    ("appointed", ["назначен", "запланир", "appointed", "scheduled", "planned"])]

public struct WordSpan {
    public WordSpan(public let token: String, public let start: Int64, public let end: Int64) {}
}

public struct RepairIntent {
    public RepairIntent(public let kind: String, public let workText: ?String, public let costText: ?String) {}
}

public func trimNullable(value: ?String): ?String {
    let text = normalizeName(value ?? "")
    if (text == "") { None } else { text }
}

func lowered(text: String): String {
    normalizeName(text).toLower().replace("ё", "е")
}

public func wordSpans(runes: Array<Rune>): Array<WordSpan> {
    let spans = ArrayList<WordSpan>()
    var start = -1
    for (i in 0..=runes.size) {
        let inside = i < runes.size && (runes[i].isLetter() || runes[i].isNumber())
        if (inside && start < 0) {
            start = i
        } else if (!inside && start >= 0) {
            spans.add(WordSpan(String(runes[start..i]).toLower().replace("ё", "е"), start, i))
            start = -1
        }
    }
    spans.toArray()
}

func startsWithAny(token: String, stems: Array<String>): Bool {
    stems |> any { stem: String => token.startsWith(stem) }
}

func isNumericToken(token: String): Bool {
    token != "" && (token.toRuneArray() |> all { c: Rune => c.isNumber() })
}

func spanText(runes: Array<Rune>, from: Int64, to: Int64): String {
    String(runes[from..to])
}

func numericRuns(runes: Array<Rune>, spans: Array<WordSpan>): Array<(Int64, Int64)> {
    let runs = ArrayList<(Int64, Int64)>()
    var index = 0
    while (index < spans.size) {
        if (!isNumericToken(spans[index].token)) {
            index++
            continue
        }
        var last = index
        while (last + 1 < spans.size && isNumericToken(spans[last + 1].token)) {
            let gap = spanText(runes, spans[last].end, spans[last + 1].start)
            let joins = (gap != "" && (gap.toRuneArray() |> all { c: Rune => c.isWhiteSpace() })) ||
                ((gap == "." || gap == ",") && spans[last + 1].token.size <= 2)
            if (!joins) {
                break
            }
            last++
        }
        runs.add((index, last))
        index = last + 1
    }
    runs.toArray()
}

func onlyTrailingPunctuation(text: String): Bool {
    text.toRuneArray() |> all { c: Rune => c.isWhiteSpace() || c == r'.' || c == r',' || c == r'!' || c == r';' || c == r')' }
}

public func extractCostText(text: ?String): ?String {
    let source = trimNullable(text) ?? return None
    let runes = source.toRuneArray()
    let spans = wordSpans(runes)
    let runs = numericRuns(runes, spans)
    if (runs.isEmpty()) {
        return None
    }
    for ((first, last) in runs) {
        let previous = if (first > 0) { spans[first - 1].token } else { "" }
        let next = if (last + 1 < spans.size) { spans[last + 1].token } else { "" }
        if (startsWithAny(previous, COST_MARKER_STEMS) || startsWithAny(next, CURRENCY_STEMS)) {
            return spanText(runes, spans[first].start, spans[last].end)
        }
    }
    let (first, last) = runs[runs.size - 1]
    let value = spanText(runes, spans[first].start, spans[last].end)
    if (onlyTrailingPunctuation(spanText(runes, spans[last].end, runes.size))) {
        return value
    }
    if (last + 1 < spans.size && startsWithAny(spans[last + 1].token, CURRENCY_STEMS) &&
        onlyTrailingPunctuation(spanText(runes, spans[last + 1].end, runes.size))) {
        return value
    }
    None
}

func isLeadMarker(token: String, next: String): Bool {
    startsWithAny(token, LEAD_FILLER_STEMS) || startsWithAny(token, ADD_VERB_STEMS) || startsWithAny(token, DELETE_VERB_STEMS) ||
        startsWithAny(token, CHANGE_VERB_STEMS) || startsWithAny(token, WORK_NOUN_STEMS) ||
        startsWithAny(token, FIELD_NOUN_STEMS) || startsWithAny(token, COST_MARKER_STEMS) ||
        (startsWithAny(token, NEW_ADJ_STEMS) && startsWithAny(next, WORK_NOUN_STEMS)) ||
        (startsWithAny(token, FIELD_CHANGE_VERB_STEMS) && startsWithAny(next, FIELD_NOUN_STEMS))
}

public func extractWorkMention(text: ?String, stopWords!: Array<String> = []): ?String {
    let source = trimNullable(text) ?? return None
    let runes = source.toRuneArray()
    let spans = wordSpans(runes)
    if (spans.isEmpty()) {
        return None
    }
    let stops = HashSet<String>()
    for (word in stopWords) {
        stops.add(all: normalizeTokens(word))
    }
    var first = 0
    while (first < spans.size && isLeadMarker(spans[first].token, if (first + 1 < spans.size) { spans[first + 1].token } else {
        "" })) {
        first++
    }
    var last = spans.size - 1
    for (index in first..spans.size) {
        if (startsWithAny(spans[index].token, HANDOVER_STEMS) || stops.contains(spans[index].token)) {
            last = index - 1
            break
        }
    }
    while (last >= first) {
        let token = spans[last].token
        if (isNumericToken(token) || startsWithAny(token, CURRENCY_STEMS) || startsWithAny(token, COST_MARKER_STEMS) ||
            TRAIL_FILLERS.contains(token)) {
            last--
            continue
        }
        break
    }
    if (last < first) {
        return None
    }
    trimNullable(spanText(runes, spans[first].start, spans[last].end))
}

public func hasRepairWorkTerm(text: ?String): Bool {
    let source = trimNullable(text) ?? return false
    wordSpans(source.toRuneArray()) |> any { span: WordSpan => startsWithAny(span.token, WORK_TERM_STEMS) }
}

public func detectRepairWorkIntent(text: ?String): RepairIntent {
    let source = trimNullable(text) ?? return RepairIntent("", None, None)
    let tokens = wordSpans(source.toRuneArray()) |> map { span: WordSpan => span.token } |> collectArray
    var add = false
    var remove = false
    var change = false
    var workTerm = false
    for (i in 0..tokens.size) {
        let token = tokens[i]
        let next = if (i + 1 < tokens.size) { tokens[i + 1] } else { "" }
        let afterNext = if (i + 2 < tokens.size) { tokens[i + 2] } else { "" }
        if (startsWithAny(token, ADD_VERB_STEMS) || (startsWithAny(token, NEW_ADJ_STEMS) && startsWithAny(next, WORK_NOUN_STEMS))) {
            add = true
        }
        if (startsWithAny(token, DELETE_VERB_STEMS)) {
            remove = true
        }
        if (startsWithAny(token, CHANGE_VERB_STEMS) || (startsWithAny(token, FIELD_CHANGE_VERB_STEMS) &&
            (startsWithAny(next, FIELD_NOUN_STEMS) || startsWithAny(afterNext, FIELD_NOUN_STEMS)))) {
            change = true
        }
        if (startsWithAny(token, WORK_TERM_STEMS)) {
            workTerm = true
        }
    }
    let workText = extractWorkMention(source)
    let costText = extractCostText(source)
    let kind = if (remove) { "delete" } else if (add) { "add" } else if (change) { "update" } else if (workTerm &&
        costText.isSome() && workText.isSome()) { "unclear" } else { "" }
    if (kind == "") { RepairIntent("", None, None) } else { RepairIntent(kind, workText, costText) }
}

public func parseCostText(value: ?String): ?String {
    let text = trimNullable(value) ?? return None
    let runes = text.toRuneArray()
    let candidates = ArrayList<String>()
    var i = 0
    while (i < runes.size) {
        if (!runes[i].isNumber()) {
            i++
            continue
        }
        let start = i
        while (i < runes.size && (runes[i].isNumber() || runes[i].isWhiteSpace() || runes[i] == r'.' || runes[i] == r',' ||
            runes[i] == r'\u{A0}')) {
            i++
        }
        candidates.add(String(runes[start..i]))
    }
    if (candidates.size != 1) {
        return None
    }
    let token = String(candidates[0].toRuneArray() |> filter { c: Rune => !c.isWhiteSpace() && c != r'\u{A0}' } |> collectArray)
    let separators = ArrayList<Int64>()
    let tokenRunes = token.toRuneArray()
    for (index in 0..tokenRunes.size where tokenRunes[index] == r'.' || tokenRunes[index] == r',') {
        separators.add(index)
    }
    let digitsOnly = { s: String => String(s.toRuneArray() |> filter { c: Rune => c.isNumber() } |> collectArray) }
    let canonical = if (separators.size > 1) {
        let lastSeparator = separators[separators.size - 1]
        let fraction = tokenRunes.size - lastSeparator - 1
        if (fraction > MAX_COST_FRACTION) {
            return None
        }
        "${digitsOnly(String(tokenRunes[..lastSeparator]))}.${String(tokenRunes[lastSeparator + 1..])}"
    } else if (separators.size == 1) {
        let fraction = tokenRunes.size - separators[0] - 1
        if (fraction >= 1 && fraction <= MAX_COST_FRACTION) {
            "${String(tokenRunes[..separators[0]])}.${String(tokenRunes[separators[0] + 1..])}"
        } else {
            digitsOnly(token)
        }
    } else {
        token
    }
    let minor = parseAmountMinor(canonical) ?? return None
    if (minor > MAX_COST_MINOR) { None } else { amountText(minor) }
}

func containsAny(text: String, words: Array<String>): Bool {
    words |> any { word: String => text.contains(word) }
}

public struct PaymentReading {
    public PaymentReading(public let method: ?String, public let stated: Bool, public let paidWithoutMethod: Bool) {}
}

public func parsePaymentMention(value: ?String): PaymentReading {
    let text = lowered(value ?? "")
    if (text == "") {
        return PaymentReading(None, false, false)
    }
    if (containsAny(text, UNPAID_WORDS)) {
        return PaymentReading(None, true, false)
    }
    if (containsAny(text, KASPI_WORDS)) {
        return PaymentReading("kaspi", true, false)
    }
    if (containsAny(text, CASH_WORDS) || normalizeTokens(text).contains("нал")) {
        return PaymentReading("cash", true, false)
    }
    PaymentReading(None, false, containsAny(text, PAID_WORDS))
}

public func readPaymentIntent(mention: ?String, original: ?String): PaymentReading {
    let fromMention = parsePaymentMention(mention)
    if (fromMention.stated) {
        return fromMention
    }
    let fromSentence = parsePaymentMention(original)
    if (fromSentence.stated) {
        return fromSentence
    }
    PaymentReading(None, false, fromMention.paidWithoutMethod || fromSentence.paidWithoutMethod)
}

public func detectPaymentScope(mention: ?String, original: ?String): ?String {
    let haystack = lowered("${mention ?? ""} ${original ?? ""}")
    if (haystack == "" || !(normalizeTokens(haystack) |> any { token: String => ALL_WORDS.contains(token) })) {
        return None
    }
    let parts = containsAny(haystack, PARTS_WORDS) || (haystack.contains("запас") && haystack.contains("част"))
    let works = containsAny(haystack, WORKS_WORDS)
    if (parts && !works) { "all_parts" } else if (works && !parts) { "all_works" } else { "all" }
}

public func hasPaymentIntent(text: String): Bool {
    let reading = readPaymentIntent(None, text)
    reading.stated || reading.paidWithoutMethod || detectPaymentScope(None, text).isSome()
}

public func parseStatusMention(value: ?String): ?String {
    let text = lowered(value ?? "")
    if (text == "") {
        return None
    }
    for ((status, words) in STATUS_WORDS) {
        if (containsAny(text, words)) {
            return status
        }
    }
    None
}

public func matchByTokenSequence(rows: Array<JsonObject>, mention: ?String, nameOf: (JsonObject) -> String): (Array<JsonObject>,
    Bool) {
    let mentionTokens = normalizeTokens(trimNullable(mention) ?? "")
    if (mentionTokens.isEmpty()) {
        return ([], false)
    }
    let groups = ArrayList<(String, ArrayList<JsonObject>)>()
    for (row in rows) {
        let key = String.join(normalizeTokens(nameOf(row)), delimiter: " ")
        if (key == "") {
            continue
        }
        match (groups |> filter { g: (String, ArrayList<JsonObject>) => g[0] == key } |> first<(String, ArrayList<JsonObject>)>) {
            case Some((_, members)) => members.add(row)
            case None => groups.add((key, ArrayList<JsonObject>([row])))
        }
    }
    let matched = ArrayList<JsonObject>()
    var ambiguous = false
    for ((key, members) in groups) {
        if (!containsTokenSequence(mentionTokens, key.split(" "))) {
            continue
        }
        if (members.size == 1) {
            matched.add(members[0])
        } else {
            ambiguous = true
        }
    }
    (matched.toArray(), ambiguous || matched.size > 1)
}

public func tokensAlike(left: String, right: String): Bool {
    if (left == right) {
        return true
    }
    let (shorter, longer) = if (left.size <= right.size) { (left.toRuneArray(), right.toRuneArray()) } else {
        (right.toRuneArray(), left.toRuneArray()) }
    var shared = 0
    while (shared < shorter.size && shorter[shared] == longer[shared]) {
        shared++
    }
    shared >= MIN_SHARED_PREFIX && longer.size - shared <= MAX_UNSHARED_SUFFIX &&
        Float64(shared) / Float64(longer.size) >= MIN_SHARED_RATIO
}

func isMentionFiller(token: String): Bool {
    startsWithAny(token, MENTION_FILLER_STEMS) || MENTION_FILLER_WORDS.contains(token)
}

public func matchByNameOverlap(rows: Array<JsonObject>, mention: ?String, nameOf: (JsonObject) -> String): (Array<JsonObject>,
    Bool) {
    let mentionTokens = normalizeTokens(trimNullable(mention) ?? "") |> filter { t: String => !isMentionFiller(t) } |> collectArray
    if (mentionTokens.isEmpty()) {
        return ([], false)
    }
    let scored = ArrayList<(JsonObject, Int64, Float64)>()
    for (row in rows) {
        let rowTokens = normalizeTokens(nameOf(row))
        if (rowTokens.isEmpty()) {
            continue
        }
        let consumed = HashSet<Int64>()
        var matched = 0
        for (token in mentionTokens) {
            for (position in 0..rowTokens.size where !consumed.contains(position) && tokensAlike(rowTokens[position], token)) {
                consumed.add(position)
                matched++
                break
            }
        }
        if (matched > 0) {
            scored.add((row, matched, Float64(matched) / Float64(rowTokens.size)))
        }
    }
    let complete = scored |> filter { e: (JsonObject, Int64, Float64) => e[1] == mentionTokens.size } |> collectArray
    let partial = if (mentionTokens.size >= 2) {
        scored |> filter { e: (JsonObject, Int64, Float64) => e[1] >= 2 &&
            Float64(e[1]) / Float64(mentionTokens.size) >= MIN_SHARED_RATIO } |> collectArray
    } else {
        Array<(JsonObject, Int64, Float64)>()
    }
    let pool = if (complete.isEmpty()) { partial } else { complete }
    if (pool.isEmpty()) {
        return ([], false)
    }
    var best = pool[0]
    for (entry in pool where entry[1] > best[1] || (entry[1] == best[1] && entry[2] > best[2])) {
        best = entry
    }
    let leader = best
    let winners = pool |> filter { e: (JsonObject, Int64, Float64) => e[1] == leader[1] && e[2] == leader[2] } |>
        map { e: (JsonObject, Int64, Float64) => e[0] } |> collectArray
    (winners, winners.size > 1)
}
