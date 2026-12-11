package carmax_server.services

import std.collection.*
import std.convert.*
import std.env.*
import std.regex.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.util.*

const MAX_BUTTON_RUNES = 64
const MAX_CALLBACK_BYTES = 64
const MAX_CHOICE_INDEX = 99
const MIN_DEDUPE_RUNES = 15
const MAX_TYPED_CAR_CHOICE = 80
const MAX_TYPED_CAR_TOKENS = 4
const MIN_CAR_WORD = 3
const MIN_PLATE_MATCH = 5
const SKELETON_RUNES = 4
let STRIKE_MARK = r'\u{0336}'
let OFFER_MORE_CALLBACK = "oc1:m"
let OFFER_BACK_CALLBACK = "oc1:b"
let OFFER_SKIP_CALLBACK = "oc1:s"
let OFFER_NAV_LEVEL_REPLY = "Список вариантов"
let MORE_OPTIONS_REPLY = "Показать больше вариантов"
let QUEUE_SKIP_REPLY = "Пропустить эту позицию"
let OTHER_WAREHOUSES_NOTE = "Могу проверить наличие на других складах по запросу."
let NOT_IN_ASTANA_NOTE = "В Астане подходящих предложений не нашлось"
let QUEUE_POSITION_NOTE = Regex("Позиция\\s+\\d+\\s+из\\s+\\d+")
let MORE_OPTIONS_NOTE = Regex("напишите\\s+«покажи\\s+ещ(?:е|ё)»")
let ORIGINAL_ORDER_WORDS = "заказать оригинал"
let OTHER_CAR = Regex("(?:^|\\s)(?:друг(?:ой|ая|ую|ое)|нов(?:ая|ый|ую|ое)|ещ(?:е|ё)\\s+одн${LETTER}*)\\s+(?:авто${LETTER}*|" +
    "машин${LETTER}*|тачк${LETTER}*)|(?:^|\\s)(?:нет|нету)\\s+(?:в\\s+списке|тут|здесь|среди\\s+них)|^друг(?:ой|ая|ую|ое)$")
let CAR_FILLER_WORDS = ["на", "для", "это", "вот", "номер", "вариант", "по", "под", "мою", "моя", "мой", "у", "меня", "та", "тот",
    "ту", "которая", "который", "пожалуйста", "да"]
let CAR_FILLER_STEMS = ["давай", "машин", "авто", "тачк"]
let CAR_ORDINAL_STEMS: Array<Array<String>> = [["перв"], ["втор"], ["трет"], ["четвёрт", "четверт"], ["пят"], ["шест"]]
let CAR_ORDINAL_WORDS: Array<Array<String>> = [["один", "одна"], ["два", "две"], ["три"], ["четыре"], [], []]
let CAR_ORDINAL_SUFFIXES = ["я", "й", "ю", "ая", "ую", "ья", "ью"]
let CYRILLIC_LATIN = HashMap<Rune, String>([(r'а', "a"), (r'б', "b"), (r'в', "v"), (r'г', "g"), (r'д', "d"), (r'е', "e"),
    (r'ё', "e"), (r'ж', "zh"), (r'з', "z"), (r'и', "i"), (r'й', "i"), (r'к', "k"), (r'л', "l"), (r'м', "m"), (r'н', "n"),
    (r'о', "o"), (r'п', "p"), (r'р', "r"), (r'с', "s"), (r'т', "t"), (r'у', "u"), (r'ф', "f"), (r'х', "h"), (r'ц', "ts"),
    (r'ч', "ch"), (r'ш', "sh"), (r'щ', "sch"), (r'ъ', ""), (r'ы', "y"), (r'ь', ""), (r'э', "e"), (r'ю', "yu"), (r'я', "ya")])
let CITY_LOCATIVE = HashMap<String, String>([("астана", "в Астане"), ("алматы", "в Алматы"), ("караганда", "в Караганде"),
    ("шымкент", "в Шымкенте"), ("актобе", "в Актобе"), ("павлодар", "в Павлодаре"), ("костанай", "в Костанае"),
    ("атырау", "в Атырау"), ("актау", "в Актау"), ("кокшетау", "в Кокшетау"), ("петропавловск", "в Петропавловске"),
    ("семей", "в Семее"), ("тараз", "в Таразе"), ("уральск", "в Уральске"), ("усть-каменогорск", "в Усть-Каменогорске"),
    ("москва", "в Москве"), ("екатеринбург", "в Екатеринбурге"), ("новосибирск", "в Новосибирске"), ("омск", "в Омске")])

public class OfferTap {
    public OfferTap(public let action: String, public let kind: String, public let index: Int64, public let reply: String,
        public let navId!: String = "", public let navLevel!: String = "", public let navEntry!: ?Int64 = None) {}

    public var label = ""

    public func navArgs(): JsonObject {
        let nav = jsonOf([("id", JsonString(navId)), ("level", JsonString(navLevel))])
        if (let Some(n) <- navEntry) {
            nav.put("n", JsonInt(n))
        }
        nav
    }
}

let FIXED_TAPS: Array<(String, String, String)> = [("oc1:l:y", LIST_CONFIRM_REPLY, "list_confirm"),
    ("oc1:l:n", LIST_FIX_REPLY, "list_fix"), ("oc1:u:s", PART_SKIP_REPLY, "part_skip"),
    ("oc1:u:o", PART_ORIGINAL_REPLY, "part_original"), ("oc1:y", CART_CONFIRM_REPLY, "confirm"),
    ("oc1:n", CART_DECLINE_REPLY, "decline"), ("oc1:k:y", COMPANIONS_YES_REPLY, "companions"),
    ("oc1:k:n", COMPANIONS_NO_REPLY, "companions"), ("oc1:k:ok", KIT_ACK_REPLY, "kit_ack"),
    (OFFER_SKIP_CALLBACK, QUEUE_SKIP_REPLY, "skip")]

public func inlineButtonsOn(): Bool {
    (getVariable("TELEGRAM_INLINE_BUTTONS") ?? "").trimAscii().toAsciiLower() == "on"
}

func choiceIndex(text: String): ?Int64 {
    if (text.size < 1 || text.size > 2 || text.startsWith("0")) {
        return None
    }
    Int64.tryParse(text).flatMap { n: Int64 => if (n >= 1 && n <= MAX_CHOICE_INDEX) { n } else { None } }
}

public func decodeOfferCallback(data: String): ?OfferTap {
    let parts = data.split(":")
    if (parts.size >= 3 && parts.size <= 4 && parts[0] == "nv" && isNavId(parts[1]) && parseOfferNavLevel(parts[2]).isSome()) {
        if (parts.size == 3) {
            return OfferTap("nav", "nav_level", 0, OFFER_NAV_LEVEL_REPLY, navId: parts[1], navLevel: parts[2])
        }
        let n = choiceIndex(parts[3]) ?? return None
        return OfferTap("nav", "nav_entry", n, "Вариант ${n}", navId: parts[1], navLevel: parts[2], navEntry: n)
    }
    if (data == OFFER_MORE_CALLBACK) {
        return OfferTap("more", "more", 0, "")
    }
    if (data == OFFER_BACK_CALLBACK) {
        return OfferTap("back", "back", 0, "")
    }
    for ((callback, reply, kind) in FIXED_TAPS where callback == data) {
        return OfferTap("pick", kind, 0, reply)
    }
    if (parts.size < 3 || parts[0] != "oc1") {
        return None
    }
    let n = choiceIndex(parts[2]) ?? return None
    match (parts[1]) {
        case "q" where parts.size == 3 => OfferTap("pick", "quantity", 0, "${n} шт")
        case "v" where parts.size == 3 => OfferTap("pick", "offer", n, "Вариант ${n}")
        case "p" where parts.size == 3 => OfferTap("pick", "", n, "")
        case "c" =>
            let prefix = "oc1:c:${parts[2]}:"
            OfferTap("pick", "country", n, data[prefix.size..].trimAscii())
        case _ => None
    }
}

func offerChoiceLabel(entry: OfferChoice): String {
    if (entry.kind == "country") { entry.title } else { "${entry.index}) ${entry.title}" }
}

public func resolveOfferTap(text: String, data: String): ?OfferTap {
    let tap = decodeOfferCallback(data) ?? return None
    match (tap.action) {
        case "back" => tap
        case "more" =>
            let (label, _) = moreChoiceFor(text) ?? return None
            let more = OfferTap("more", "more", 0, MORE_OPTIONS_REPLY)
            more.label = label
            more
        case _ where tap.reply != "" =>
            tap.label = tap.reply
            tap
        case _ =>
            let entry = parseOfferChoices(text).flatMap { parsed: OfferChoices =>
                parsed.entries |> filter { e: OfferChoice => e.index == tap.index } |> first } ?? return None
            let picked = OfferTap("pick", entry.kind, entry.index, entry.reply)
            picked.label = offerChoiceLabel(entry)
            picked
    }
}

func moreChoiceFor(text: String): ?(String, String) {
    if (text.contains(OTHER_WAREHOUSES_NOTE)) {
        return ("🔎 Проверить другие склады", OFFER_MORE_CALLBACK)
    }
    if (MORE_OPTIONS_NOTE.find(lower(text)).isSome()) {
        return ("Показать ещё варианты", OFFER_MORE_CALLBACK)
    }
    None
}

func skipChoiceFor(text: String): ?(String, String) {
    if (text.contains(NOT_IN_ASTANA_NOTE) && QUEUE_POSITION_NOTE.find(text).isSome()) {
        ("🚫 На заказ не нужна", OFFER_SKIP_CALLBACK)
    } else {
        None
    }
}

func fixedCallback(reply: String): String {
    for ((callback, known, _) in FIXED_TAPS where known == reply) {
        return callback
    }
    "oc1:q:${reply.split(" ")[0]}"
}

func clipToRunes(text: String, budget: Int64): String {
    let runes = text.toRuneArray()
    if (runes.size <= budget) {
        return text
    }
    if (budget <= 1) { "…" } else { "${String(runes[..budget - 1])}…" }
}

func joinWithinButton(head: String, facts: Array<String>): String {
    var label = head
    for (fact in facts where fact != "") {
        let candidate = "${label} · ${fact}"
        if (runeCount(candidate) <= MAX_BUTTON_RUNES) {
            label = candidate
        }
    }
    let runes = label.toRuneArray()
    if (runes.size > MAX_BUTTON_RUNES) { String(runes[..MAX_BUTTON_RUNES]) } else { label }
}

func buttonPrice(price: String): String {
    if (!price.contains(String(STRIKE_MARK))) {
        return price.trimAscii()
    }
    let runes = price.toRuneArray()
    let kept = StringBuilder()
    var i = 0
    while (i < runes.size) {
        if (i + 1 < runes.size && runes[i + 1] == STRIKE_MARK) {
            i += 2
        } else {
            kept.append(runes[i])
            i++
        }
    }
    var text = kept.toString()
    while (text.contains("  ")) {
        text = text.replace("  ", " ")
    }
    text.trimAscii()
}

func placePhrase(entry: OfferChoice): String {
    String.join([entry.city, entry.timing] |> filter { part: String => part != "" } |> collectArray, delimiter: ", ")
}

func offerButtonLabel(entry: OfferChoice): String {
    let head = "${entry.index}) "
    if (entry.kind == "country") {
        return joinWithinButton("${head}${clipToRunes(entry.title, MAX_BUTTON_RUNES - runeCount(head))}",
            [buttonPrice(entry.price), if (entry.hasOriginal) { "есть оригинал" } else { "" }, placePhrase(entry)])
    }
    let facts = [buttonPrice(entry.price), if (entry.hasOriginal) { "оригинал" } else { "" }, placePhrase(entry)] |>
        filter { fact: String => fact != "" } |> collectArray
    if (facts.isEmpty()) {
        return joinWithinButton("${head}${clipToRunes(entry.title, MAX_BUTTON_RUNES - runeCount(head))}", [])
    }
    joinWithinButton("${head}${facts[0]}", facts[1..])
}

func entryCallback(entry: OfferChoice): ?String {
    if (entry.kind != "country") {
        return "oc1:v:${entry.index}"
    }
    let label = entry.title.trimAscii()
    let encoded = "oc1:c:${entry.index}:${label}"
    if (label != "" && encoded.size <= MAX_CALLBACK_BYTES) { encoded } else { None }
}

func navCallback(id: String, level: String): String {
    "nv:${id}:${level}"
}

func offerNamesBlock(entries: Array<OfferChoice>): String {
    let named = entries |> filter { entry: OfferChoice => entry.title.trimAscii() != "" } |> collectArray
    if (named.isEmpty()) {
        return ""
    }
    if (named |> any { entry: OfferChoice => !entry.articles.isEmpty() }) {
        return String.join(named |> map { entry: OfferChoice =>
            if (entry.articles.isEmpty()) {
                "${entry.index}) ${entry.title}"
            } else {
                let (article, kind) = entry.articles[0]
                "${entry.index}) ${entry.title} — артикул ${article}${if (kind == "") { "" } else { " (${kind})" }}"
            }
        } |> collectArray, delimiter: "\n")
    }
    if (HashSet<String>(named |> map { entry: OfferChoice => entry.title } |> collectArray).size == 1) {
        return named[0].title
    }
    String.join(named |> map { entry: OfferChoice => "${entry.index}) ${entry.title}" } |> collectArray, delimiter: "\n")
}

func countryArticlesBlock(entries: Array<OfferChoice>): String {
    let lines = entries |> filter { entry: OfferChoice => entry.kind == "country" && !entry.articles.isEmpty() } |>
        map { entry: OfferChoice =>
            let numbers = entry.articles |> map { found: (String, String) =>
                if (found[1] == "") { found[0] } else { "${found[0]} (${found[1]})" } } |> collectArray
            "${entry.index}) ${entry.title} — ${String.join(numbers, delimiter: ", ")}"
        } |> collectArray
    if (lines.isEmpty()) { "" } else { "Артикулы:\n${String.join(lines, delimiter: "\n")}" }
}

func sectionIndexBlock(entries: Array<OfferChoice>): String {
    let runs = ArrayList<(String, Int64, Int64)>()
    for (entry in entries where entry.section != "") {
        if (!runs.isEmpty() && runs[runs.size - 1][0] == entry.section) {
            runs[runs.size - 1] = (entry.section, runs[runs.size - 1][1], entry.index)
        } else {
            runs.add((entry.section, entry.index, entry.index))
        }
    }
    if (runs.size < 2) {
        return ""
    }
    String.join(runs.toArray() |> map { run: (String, Int64, Int64) =>
        "${run[0]}: ${if (run[1] == run[2]) { "${run[1]}" } else { "${run[1]}–${run[2]}" }}" } |> collectArray, delimiter: "\n")
}

func joinBlocks(blocks: Array<String>): String {
    String.join(blocks |> filter { block: String => block.trimAscii() != "" } |> collectArray, delimiter: "\n\n")
}

func navLink(nav: JsonObject, key: String): String {
    match (nav.get(key)) {
        case Some(value: JsonString) => value.getValue()
        case _ => ""
    }
}

public func buttonOfferMessage(source: String, offerNav: ?JsonObject): (String, Array<Array<(String, String)>>) {
    let fixed = fixedReplyChoices(source)
    if (!fixed.isEmpty()) {
        return (source, fixed |> map { choice: (String, String) => [(choice[0], fixedCallback(choice[1]))] } |> collectArray)
    }
    let parsed = parseOfferChoices(source) ?? return (source, [])
    var selfSufficient = true
    let rows = ArrayList<Array<(String, String)>>()
    for (entry in parsed.entries) {
        let callback = match (offerNav) {
            case Some(nav) => Some("${navCallback(jsonText(nav, "id"), jsonText(nav, "level"))}:${entry.index}")
            case None => entryCallback(entry)
        }
        if (callback.isNone()) {
            selfSufficient = false
        }
        rows.add([(offerButtonLabel(entry), callback ?? "oc1:p:${entry.index}")])
    }
    if (let Some(nav) <- offerNav) {
        let navRow = ArrayList<(String, String)>()
        if (navLink(nav, "parent") != "") {
            navRow.add(("⬅️ Назад", navCallback(jsonText(nav, "id"), navLink(nav, "parent"))))
        }
        if (navLink(nav, "next") != "") {
            navRow.add(("Показать ещё варианты", navCallback(jsonText(nav, "id"), navLink(nav, "next"))))
        }
        if (!navRow.isEmpty()) {
            rows.add(navRow.toArray())
        }
        if (navLink(nav, "next") == "" && source.contains(OTHER_WAREHOUSES_NOTE)) {
            rows.add([("🔎 Проверить другие склады", OFFER_MORE_CALLBACK)])
        }
    } else if (let Some(more) <- moreChoiceFor(source)) {
        rows.add([more])
    }
    if (let Some(skip) <- skipChoiceFor(source)) {
        rows.add([skip])
    }
    if (!selfSufficient) {
        return (source, rows.toArray())
    }
    let countries = parsed.entries |> any { entry: OfferChoice => entry.kind == "country" }
    (joinBlocks([parsed.before, parsed.header, if (countries) { countryArticlesBlock(parsed.entries) } else {
        offerNamesBlock(parsed.entries) }, sectionIndexBlock(parsed.entries), parsed.after]), rows.toArray())
}

func cityLocative(city: String): String {
    let name = city.trimAscii()
    if (name == "") {
        return ""
    }
    CITY_LOCATIVE.get(lower(name)) ?? "склад: ${name}"
}

func stockedAt(place: String): String {
    if (place.startsWith("склад: ")) { "есть на складе ${place["склад: ".size..]}" } else { "есть ${place}" }
}

func spokenAvailability(entry: OfferChoice): String {
    let place = cityLocative(entry.city)
    let timing = entry.timing.trimAscii()
    if (timing == "") {
        return if (place == "") { "" } else { stockedAt(place) }
    }
    if (lower(timing) == "сегодня") {
        return if (place == "") { "можно забрать сегодня" } else { "${stockedAt(place)}, можно забрать сегодня" }
    }
    if (place == "") { "будет у нас ${timing}" } else { "${place}, будет у нас ${timing}" }
}

func variantsPhrase(count: Int64): String {
    if (count <= 0) {
        return ""
    }
    let word = if (count % 10 == 1 && count % 100 != 11) {
        "вариант"
    } else if (count % 10 >= 2 && count % 10 <= 4 && (count % 100 < 12 || count % 100 > 14)) {
        "варианта"
    } else {
        "вариантов"
    }
    "${count} ${word}"
}

func spokenOfferLine(entry: OfferChoice): String {
    let price = entry.price.trimAscii()
    let place = spokenAvailability(entry)
    let (title, facts) = if (entry.kind == "country") {
        (entry.title, [variantsPhrase(entry.variantCount), if (entry.hasOriginal) { "есть оригинал" } else { "" }, price, place])
    } else {
        ("${entry.title}${if (entry.hasOriginal) { " (оригинал)" } else { "" }}", [price, place])
    }
    let present = facts |> filter { fact: String => fact != "" } |> collectArray
    "${entry.index}) ${title}${if (present.isEmpty()) { "" } else { " — ${String.join(present, delimiter: ", ")}" }}"
}

func spokenListBlock(entries: Array<OfferChoice>): String {
    let lines = ArrayList<String>()
    var section = ""
    for (entry in entries) {
        if (entry.section != "" && entry.section != section) {
            if (!lines.isEmpty()) {
                lines.add("")
            }
            lines.add(entry.section)
            section = entry.section
        }
        lines.add(spokenOfferLine(entry))
    }
    String.join(lines.toArray(), delimiter: "\n")
}

func spokenListHints(source: String, offerNav: ?JsonObject): String {
    let hints = ArrayList<String>()
    if (let Some(nav) <- offerNav && navLink(nav, "parent") != "") {
        hints.add("Чтобы вернуться к общему списку, напишите «назад».")
    }
    if (let Some(nav) <- offerNav && navLink(nav, "next") != "" && MORE_OPTIONS_NOTE.find(lower(source)).isNone()) {
        hints.add("Если ничего не подошло, напишите «ещё» — покажу другие варианты.")
    }
    if (skipChoiceFor(source).isSome()) {
        hints.add("Если эта деталь сейчас не нужна, напишите «пропустить» — перейдём к следующей.")
    }
    String.join(hints.toArray(), delimiter: " ")
}

public func plainOfferMessage(source: String, offerNav: ?JsonObject): String {
    if (!fixedReplyChoices(source).isEmpty()) {
        if (source.contains(PART_UNAVAILABLE_QUESTION) && !lower(source).contains(ORIGINAL_ORDER_WORDS)) {
            return source.replace(PART_UNAVAILABLE_QUESTION, "${PART_UNAVAILABLE_QUESTION} Можем пропустить её или заказать " +
                "оригинал под заказ — как вам удобнее?")
        }
        return source
    }
    let parsed = parseOfferChoices(source) ?? return source
    joinBlocks([parsed.before, parsed.header, spokenListBlock(parsed.entries), parsed.after, spokenListHints(source, offerNav)])
}

public func escapeTelegramHtml(text: String): String {
    text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
}

public func strikeToHtml(text: String): String {
    let runes = text.toRuneArray()
    let out = StringBuilder()
    var i = 0
    while (i < runes.size) {
        if (i + 1 < runes.size && runes[i + 1] == STRIKE_MARK) {
            let run = StringBuilder()
            while (i + 1 < runes.size && runes[i + 1] == STRIKE_MARK) {
                run.append(runes[i])
                i += 2
            }
            out.append("<s>${escapeTelegramHtml(run.toString())}</s>")
        } else {
            out.append(escapeTelegramHtml(runes[i].toString()))
            i++
        }
    }
    out.toString()
}

func normalizedSentence(text: String): String {
    lower(String.join(text.trimAscii().split(" ", removeEmpty: true), delimiter: " "))
}

func keepDistinct(pieces: Array<(String, String)>): String {
    let kept = StringBuilder()
    var last = ""
    for ((content, separator) in pieces) {
        let normalized = normalizedSentence(content)
        if (runeCount(normalized) >= MIN_DEDUPE_RUNES && normalized == last) {
            continue
        }
        kept.append(content)
        kept.append(separator)
        if (normalized != "") {
            last = normalized
        }
    }
    trimEnd(kept.toString())
}

func trimEnd(text: String): String {
    let runes = text.toRuneArray()
    var end = runes.size
    while (end > 0 && runes[end - 1].isWhiteSpace()) {
        end--
    }
    String(runes[..end])
}

func splitPieces(text: String, separates: (Rune, ?Rune) -> Bool): Array<(String, String)> {
    let pieces = ArrayList<(String, String)>()
    var content = StringBuilder()
    var separator = StringBuilder()
    var previous: ?Rune = None
    for (r in text.toRuneArray()) {
        if ((separator.size > 0 && r.isWhiteSpace()) || (separator.size == 0 && separates(r, previous))) {
            separator.append(r)
        } else {
            if (separator.size > 0) {
                pieces.add((content.toString(), separator.toString()))
                content = StringBuilder()
                separator = StringBuilder()
            }
            content.append(r)
        }
        previous = r
    }
    pieces.add((content.toString(), separator.toString()))
    pieces.toArray()
}

public func collapseRepeatedSentences(text: String): String {
    let lines = keepDistinct(splitPieces(text, { r: Rune, _: ?Rune => r == r'\n' }))
    String.join(lines.split("\n") |> map { line: String =>
        keepDistinct(splitPieces(line, { r: Rune, previous: ?Rune =>
            r.isWhiteSpace() && (previous == Some(r'.') || previous == Some(r'!') || previous == Some(r'?')) }))
    } |> collectArray, delimiter: "\n")
}

func carWordsOf(car: JsonObject): Array<String> {
    (typedWords(jsonText(car, "make")).concat(typedWords(jsonText(car, "model")))) |> filter { word: String =>
        runeCount(word) >= MIN_CAR_WORD && !(word.toRuneArray() |> all { r: Rune => r.isAsciiNumber() }) } |> collectArray
}

func typedWords(text: String): Array<String> {
    let words = ArrayList<String>()
    var current = StringBuilder()
    for (r in lower(text).toRuneArray()) {
        if (r.isLetter() || r.isNumber() || r == r'-') {
            current.append(r)
        } else if (current.size > 0) {
            words.add(current.toString())
            current = StringBuilder()
        }
    }
    if (current.size > 0) {
        words.add(current.toString())
    }
    words.toArray()
}

func isFiller(word: String): Bool {
    CAR_FILLER_WORDS.contains(word) || (CAR_FILLER_STEMS |> any { stem: String => word.startsWith(stem) })
}

func ordinalPosition(word: String): Int64 {
    if (word.size >= 1 && word.size <= 2 && (word.toRuneArray() |> all { r: Rune => r.isAsciiNumber() })) {
        return Int64.parse(word)
    }
    for (i in 0..CAR_ORDINAL_STEMS.size) {
        let digit = "${i + 1}"
        let rest = if (word.startsWith("${digit}-")) {
            word[digit.size + 1..]
        } else if (word.startsWith(digit)) {
            word[digit.size..]
        } else {
            ""
        }
        if ((CAR_ORDINAL_STEMS[i] |> any { stem: String => word.startsWith(stem) }) || CAR_ORDINAL_WORDS[i].contains(word) ||
            (rest != "" && CAR_ORDINAL_SUFFIXES.contains(rest))) {
            return i + 1
        }
    }
    0
}

func compactPlate(value: String): String {
    let kept = StringBuilder()
    for (r in value.toUpper().toRuneArray()) {
        if (r.isAsciiNumber() || r.isAsciiUpperCase() || (r >= r'А' && r <= r'Я') || r == r'Ё') {
            kept.append(r)
        }
    }
    kept.toString()
}

func skeleton(word: String): String {
    let latin = StringBuilder()
    for (r in lower(word).toRuneArray()) {
        latin.append(CYRILLIC_LATIN.get(r) ?? r.toString())
    }
    let letters = StringBuilder()
    for (r in latin.toString().replace("x", "ks").toRuneArray()) {
        let mapped = if (r == r'c' || r == r'q') { r'k' } else if (r == r'f' || r == r'w') { r'v' } else { r }
        if ((mapped >= r'a' && mapped <= r'z') || mapped.isAsciiNumber()) {
            letters.append(mapped)
        }
    }
    let runes = letters.toString().toRuneArray()
    if (runes.isEmpty()) {
        return ""
    }
    let shape = StringBuilder()
    shape.append(runes[0])
    for (r in runes[1..] where !"aeiouy".contains(r.toString())) {
        shape.append(r)
    }
    let shaped = shape.toString().toRuneArray()
    String(shaped[..(if (shaped.size < SKELETON_RUNES) { shaped.size } else { SKELETON_RUNES })])
}

func carIdOf(car: JsonObject): String {
    jsonScalar(car.get("id"))
}

public func matchTypedCarChoice(text: String, cars: Array<JsonObject>): ?String {
    let source = text.trimAscii()
    if (source == "" || cars.isEmpty() || runeCount(source) > MAX_TYPED_CAR_CHOICE) {
        return None
    }
    if (OTHER_CAR.find(lower(source)).isSome()) {
        return CAR_OPTION_OTHER
    }
    let tokens = typedWords(source) |> filter { word: String => !isFiller(word) } |> collectArray
    if (tokens.isEmpty() || tokens.size > MAX_TYPED_CAR_TOKENS) {
        return None
    }
    if (tokens.size == 1) {
        var only = tokens[0]
        while (only.endsWith(")") || only.endsWith(".")) {
            only = only[..only.size - 1]
        }
        let position = ordinalPosition(only)
        if (position >= 1 && position <= cars.size) {
            return carIdOf(cars[position - 1])
        }
    }
    let compact = compactPlate(source)
    if (compact.size >= MIN_PLATE_MATCH) {
        let byPlate = cars |> filter { car: JsonObject =>
            let plate = compactPlate(jsonText(car, "license_plate"))
            plate.size >= MIN_PLATE_MATCH && (compact.contains(plate) || plate.contains(compact))
        } |> collectArray
        if (byPlate.size == 1) {
            return carIdOf(byPlate[0])
        }
        let byVin = cars |> filter { car: JsonObject =>
            let vin = compactPlate(jsonText(car, "vin"))
            vin.size >= MIN_PLATE_MATCH && vin.endsWith(compact)
        } |> collectArray
        if (byVin.size == 1) {
            return carIdOf(byVin[0])
        }
    }
    let isYear = { word: String => word.size == 4 && (word.toRuneArray() |> all { r: Rune => r.isAsciiNumber() }) }
    let typed = tokens |> filter { word: String => !isYear(word) } |> collectArray
    if (typed.isEmpty() || (typed |> any { word: String => runeCount(word) < MIN_CAR_WORD })) {
        return None
    }
    let shapes = typed |> map { word: String => skeleton(word) } |> collectArray
    let matches = cars |> filter { car: JsonObject =>
        let known = HashSet<String>(carWordsOf(car) |> map { word: String => skeleton(word) } |> collectArray)
        shapes |> all { shape: String => known.contains(shape) }
    } |> collectArray
    let year = tokens |> filter { word: String => isYear(word) } |> first
    let narrowed = match (year) {
        case Some(wanted) => matches |> filter { car: JsonObject => jsonScalar(car.get("year")) == wanted } |> collectArray
        case None => matches
    }
    if (narrowed.size == 1) { carIdOf(narrowed[0]) } else { None }
}
