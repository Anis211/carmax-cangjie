package carmax_server.services

import std.collection.*
import std.convert.*
import stdx.encoding.json.*
import carmax_server.util.*

const MONEY_MARK = "💰"
const PLACE_MARK = "📍"
const ARTICLE_MARK = "Артикул:"
const AVAILABILITY_PREFIX = "Наличие:"
const ORIGINAL_SUFFIX = " — оригинал"
const HAS_ORIGINAL_SUFFIX = " (есть оригинал)"
const TITLE_SEPARATOR = " — "
const MAX_ENTRY_NUMBER = 99
const COMPANIONS_MARKER = "🔧 Для установки"
let ARTICLE_KINDS = ["оригинал", "аналог"]
let VARIANT_WORDS = ["вариант", "варианта", "вариантов"]
let TIMING_STARTS = ["сегодня", "завтра", "послезавтра", "через "]
public let CART_CONFIRM_REPLY = "Да, подтверждаю заказ"
public let CART_DECLINE_REPLY = "Нет, хочу изменить заказ"
let SET_QUANTITY_LEAD = "${SET_QUANTITY_QUESTION} Обычно берут "

public class OfferChoice {
    public var index = 0
    public var kind = "offer"
    public var title = ""
    public var variantCount = 0
    public var hasOriginal = false
    public var articles = ArrayList<(String, String)>()
    public var price = ""
    public var city = ""
    public var timing = ""
    public var section = ""

    public prop reply: String {
        get() { if (kind == "country") { title } else { "Вариант ${index}" } }
    }

    func toJson(): JsonObject {
        jsonObjectOf([("index", JsonInt(index)), ("kind", JsonString(kind)), ("title", JsonString(title)),
            ("variantCount", JsonInt(variantCount)), ("hasOriginal", JsonBool(hasOriginal)),
            ("articles", JsonArray(articles |> map { entry: (String, String) =>
                (jsonObjectOf([("article", JsonString(entry[0])), ("kind", JsonString(entry[1]))]) as JsonValue).getOrThrow()
            } |> collectArrayList)), ("price", JsonString(price)), ("city", JsonString(city)), ("timing", JsonString(timing)),
            ("section", JsonString(section)), ("reply", JsonString(reply))])
    }
}

public class OfferChoices {
    public OfferChoices(public let header: String, public let entries: Array<OfferChoice>, public let before: String,
        public let after: String) {}

    public func toJson(): JsonObject {
        jsonObjectOf([("header", JsonString(header)), ("before", JsonString(before)), ("after", JsonString(after)),
            ("entries", JsonArray(entries |> map { entry: OfferChoice => (entry.toJson() as JsonValue).getOrThrow() } |>
                collectArrayList))])
    }
}

func entryNumber(line: String): ?(Int64, String) {
    let close = line.indexOf(")") ?? return None
    let digits = line[..close]
    if (digits.size == 0 || digits.size > 2 || !(digits.toRuneArray() |> all { r: Rune => r.isAsciiNumber() })) {
        return None
    }
    let rest = line[close + 1..].trimAscii()
    if (rest == "") { None } else { (Int64.parse(digits), rest) }
}

func sectionTitleOf(line: String): ?String {
    let text = line.trimAscii()
    if (text == FRESH_SECTION_TITLE || text == PREVIOUS_SECTION_TITLE) { text } else { None }
}

func variantCountOf(text: String): ?Int64 {
    let space = text.indexOf(" ") ?? return None
    let digits = text[..space]
    if (digits.size == 0 || digits.size > 2 || !(digits.toRuneArray() |> all { r: Rune => r.isAsciiNumber() }) ||
        !VARIANT_WORDS.contains(text[space + 1..])) {
        return None
    }
    Int64.parse(digits)
}

func splitCountTitle(text: String): ?(String, Int64) {
    let at = text.lastIndexOf(TITLE_SEPARATOR) ?? return None
    let count = variantCountOf(text[at + TITLE_SEPARATOR.size..]) ?? return None
    let title = text[..at].trimAscii()
    if (title == "") { None } else { (title, count) }
}

func readArticle(line: String): ?(String, String) {
    let rest = line[ARTICLE_MARK.size..].trimAscii()
    let space = rest.indexOf(" ")
    let article = match (space) {
        case Some(at) => rest[..at]
        case None => rest
    }
    if (article == "") {
        return None
    }
    let kind = space.map { at: Int64 => rest[at..].trimAscii() } ?? ""
    if (kind == "") {
        return (article, "")
    }
    for (candidate in ARTICLE_KINDS where kind == "(${candidate})") {
        return (article, candidate)
    }
    None
}

func readAvailability(entry: OfferChoice, value: String): Unit {
    let raw = value.trimAscii()
    let text = if (raw.startsWith(AVAILABILITY_PREFIX)) { raw[AVAILABILITY_PREFIX.size..].trimAscii() } else { raw }
    if (text == "") {
        return
    }
    if (let Some(at) <- text.indexOf(TITLE_SEPARATOR) && at > 0) {
        entry.city = text[..at].trimAscii()
        entry.timing = text[at + TITLE_SEPARATOR.size..].trimAscii()
        return
    }
    if (TIMING_STARTS |> any { start: String => lower(text).startsWith(start) }) {
        entry.timing = text
    } else {
        entry.city = text
    }
}

func buildChoice(index: Int64, rawTitle: String, details: Array<String>, section: String): OfferChoice {
    let entry = OfferChoice()
    entry.index = index
    entry.section = section
    for (line in details) {
        if (line.startsWith(ARTICLE_MARK)) {
            readArticle(line).map { found: (String, String) => entry.articles.add(found) }
        } else if (line.startsWith(MONEY_MARK)) {
            entry.price = line[MONEY_MARK.size..].trimAscii()
        } else {
            readAvailability(entry, line[PLACE_MARK.size..])
        }
    }
    var title = rawTitle.trimAscii()
    let countryOriginal = title.endsWith(HAS_ORIGINAL_SUFFIX)
    let countryCore = if (countryOriginal) { title[..title.size - HAS_ORIGINAL_SUFFIX.size] } else { title }
    if (let Some((name, count)) <- splitCountTitle(countryCore)) {
        entry.kind = "country"
        entry.title = name
        entry.variantCount = count
        entry.hasOriginal = countryOriginal
        return entry
    }
    if (title.endsWith(ORIGINAL_SUFFIX)) {
        entry.hasOriginal = true
        title = title[..title.size - ORIGINAL_SUFFIX.size].trimAscii()
    }
    entry.title = title
    entry
}

func isDetailLine(line: String): Bool {
    line.startsWith(MONEY_MARK) || line.startsWith(PLACE_MARK) || line.startsWith(ARTICLE_MARK)
}

func sectionAbove(lines: Array<String>, entryIndex: Int64): ?(String, Int64) {
    for (index in entryIndex - 1..=0 : -1) {
        let line = lines[index].trimAscii()
        if (line == "") {
            continue
        }
        return sectionTitleOf(line).map { title: String => (title, index) }
    }
    None
}

public func parseOfferChoices(text: String): ?OfferChoices {
    if (!text.contains(MONEY_MARK) && !text.contains(PLACE_MARK)) {
        return None
    }
    let lines = text.split("\n")
    var firstEntry: ?Int64 = None
    for (index in 0..lines.size where firstEntry.isNone()) {
        if (entryNumber(lines[index].trimAscii()).map { found: (Int64, String) => found[0] } == Some(1)) {
            firstEntry = index
        }
    }
    let blockStart = firstEntry ?? return None
    var section = sectionAbove(lines, blockStart)
    let listStart = section.map { found: (String, Int64) => found[1] } ?? blockStart
    var blockEnd = -1
    var expected = 1
    var cursor = blockStart
    let entries = ArrayList<OfferChoice>()
    while (cursor < lines.size && expected <= MAX_ENTRY_NUMBER) {
        let (number, title) = entryNumber(lines[cursor].trimAscii()) ?? break
        if (number != expected) {
            break
        }
        var scan = cursor + 1
        let details = ArrayList<String>()
        while (scan < lines.size && isDetailLine(lines[scan].trimAscii())) {
            details.add(lines[scan].trimAscii())
            scan++
        }
        if (details.isEmpty()) {
            break
        }
        entries.add(buildChoice(expected, title, details.toArray(), section.map { found: (String, Int64) => found[0] } ?? ""))
        blockEnd = scan - 1
        expected++
        while (scan < lines.size && lines[scan].trimAscii() == "") {
            scan++
        }
        if (scan < lines.size) {
            if (let Some(next) <- sectionTitleOf(lines[scan])) {
                section = (next, scan)
                blockEnd = scan
                scan++
                while (scan < lines.size && lines[scan].trimAscii() == "") {
                    scan++
                }
            }
        }
        cursor = scan
    }
    if (entries.isEmpty()) {
        return None
    }
    var headerIndex = -1
    if (section.isNone()) {
        for (index in blockStart - 1..=0 : -1) {
            let line = lines[index].trimAscii()
            if (line == "") {
                continue
            }
            if (splitCountTitle(line).isSome()) {
                headerIndex = index
            }
            break
        }
    }
    let beforeEnd = if (headerIndex >= 0) { headerIndex } else { listStart }
    OfferChoices(if (headerIndex >= 0) { lines[headerIndex].trimAscii() } else { "" }, entries.toArray(),
        String.join(lines[..beforeEnd], delimiter: "\n").trimAscii(), String.join(lines[blockEnd + 1..], delimiter: "\n").trimAscii())
}

public func fixedReplyChoices(text: String): Array<(String, String)> {
    if (text.contains(LIST_CONFIRM_QUESTION)) {
        return [("✅ Да, всё верно", LIST_CONFIRM_REPLY), ("✏️ Исправить", LIST_FIX_REPLY)]
    }
    if (text.contains(PART_UNAVAILABLE_QUESTION)) {
        return [("🚫 Не нужна — дальше", PART_SKIP_REPLY), ("📦 Заказать оригинал", PART_ORIGINAL_REPLY)]
    }
    if (text.contains(CART_CONFIRM_QUESTION)) {
        return [("✅ Да, подтверждаю", CART_CONFIRM_REPLY), ("✏️ Нет, есть изменения", CART_DECLINE_REPLY)]
    }
    if (text.contains(COMPANIONS_MARKER) && text.contains(COMPANIONS_QUESTION)) {
        return [("➕ Добавить в заказ", COMPANIONS_YES_REPLY), ("Не нужно", COMPANIONS_NO_REPLY)]
    }
    if (text.contains(KIT_INCLUDED_NOTE) || text.contains(REPAIR_SHOP_COMPANIONS_NOTE)) {
        return [("👌 Понятно", KIT_ACK_REPLY)]
    }
    let lead = text.indexOf(SET_QUANTITY_LEAD) ?? return []
    let rest = text[lead + SET_QUANTITY_LEAD.size..]
    let count = rest.indexOf(" шт.").flatMap { end: Int64 => Int64.tryParse(rest[..end]) } ?? return []
    if (count < 1 || count > MAX_ENTRY_NUMBER) {
        return []
    }
    [("${count} шт — комплект", "${count} шт"), ("1 шт", "1 шт")]
}

public func putChoices(target: JsonObject, text: String): Unit {
    let replies = fixedReplyChoices(text)
    if (!replies.isEmpty()) {
        target.put("replyChoices", JsonArray(replies |> map { choice: (String, String) =>
            (jsonObjectOf([("label", JsonString(choice[0])), ("reply", JsonString(choice[1]))]) as JsonValue).getOrThrow()
        } |> collectArrayList))
        return
    }
    if (let Some(choices) <- parseOfferChoices(text)) {
        target.put("offerChoices", choices.toJson())
    }
}
