package carmax_server.util

import std.collection.*
import std.regex.*
import std.unicode.*

let SUPPLIER_NAMES = ["rossko", "росско", "россko", "alatrade", "алатрейд", "алатрэйд", "shatem", "шатем", "шатэм",
    "autotrade", "автотрейд", "автотрэйд", "carreta", "каррета", "карета", "exist", "эксист", "экзист"]
let SUPPLIER_JOINERS = [",", "и", "and", "или", "or"]
let SUPPLIER_LIST_JOINER = Regex("(?:,|\\sи\\s|\\sand\\s|\\sили\\s|\\sor\\s)")
const BEFORE_NAME = "(«\"'.,;:—–-"
const AFTER_NAME = ")»\"'.,;:!?—–-"
const DASHES = "—–-"
const TOKEN_BREAKS = ",;()«»\"'"
const TOKEN_TAIL = ".,;:!?)»\"'"
public let PARTS_SHOP_NAME = "Магазин автозапчастей"
public let PARTS_SHOP_STREET = "ул. Петрова 23"
public let PARTS_SHOP_ADDRESS = "${PARTS_SHOP_STREET}, со стороны дороги, а не со стороны двора"
public let REPAIR_SHOP_NAME = "Автосервис"
public let REPAIR_SHOP_STREET = "ул. Петрова 28"
public let REPAIR_SHOP_ADDRESS = "${REPAIR_SHOP_STREET}, рядом с центром Баракат со стороны ангара"
public let SHOPS_ARE_ACROSS_THE_ROAD = "Магазин и автосервис находятся напротив друг друга, через дорогу."
let OWN_SHOP_STREETS = [PARTS_SHOP_STREET.toLower(), REPAIR_SHOP_STREET.toLower()]
let STREET_KEYWORDS = ["пр-т.", "пр-т", "прт.", "прт", "проспект.", "проспект", "просп.", "просп", "пр.", "ул.", "улица",
    "мкр.", "мкр", "микрорайон", "ш.", "шоссе", "б-р", "бульвар", "пер.", "переулок"]
let MAX_STREET_WORDS = 3
let WAREHOUSE_BY_ENDING = [("ами", "складами"), ("ах", "складах"), ("ам", "складам"), ("ов", "складов"), ("ом", "складом"),
    ("а", "склада"), ("у", "складу"), ("е", "складе"), ("и", "склады")]
let LOCATION_ADJECTIVES = [("других", "других"), ("другого", "другом"), ("наших", "наших"), ("нашего", "нашем")]
let ENGLISH_CHATTER = [
    Regex("\\bclarifying question\\b"),
    Regex("\\balready\\s+(?:been\\s+)?(?:displayed|printed|shown|written|rendered|listed|asked)\\b"),
    Regex("\\babove\\s+(?:your|my|this|the)\\s+(?:reply|response|answer)\\b"),
    Regex("\\b(?:this|the current|the next)\\s+turn\\b"),
    Regex("\\b(?:tool|function)[\\s_-]?calls?\\b"),
    Regex("\\bsystem\\s+(?:prompt|message|instruction)s?\\b"),
    Regex("\\b(?:the|this)\\s+(?:customer|client|user)(?:'s)?\\s+(?:is|has|was|needs|wants|asked|will|should|must|can|answer|reply|message)\\b")
]
let TOOL_CALL_LEAKS = [
    Regex("(?:<\\|[^|>]*\\|>\\s*)*\\bto\\s*=\\s*functions?\\.[A-Za-z_]\\w*\\s*(?:code)?\\s*:?\\s*(?:\\{[\\s\\S]*?\\})?", [IgnoreCase]),
    Regex("<\\|(?:start|end|return|channel|message|constrain|call)\\|>", [IgnoreCase]),
    Regex("\\bfunctions?\\.[A-Za-z_]\\w*\\s*\\(\\s*\\{[\\s\\S]*?\\}\\s*\\)", [IgnoreCase])
]
let ENGLISH_TIER_SENTENCE = Regex("(?:offers|results)\\s+from\\s+\\S+\\s+(?:are\\s+)?shown\\s+first[.,;]?\\s*", [IgnoreCase])
let QUESTION_SHOWN_VERBS = ["выведен", "показан", "отображ", "напечатан"]
let CLIENT_FORMS = ["клиент", "клиенту", "клиента", "клиентом"]
let CLIENT_SHOWN_VERBS = ["показ", "выведен", "отображ", "задан"]

class Scan {
    let src: Array<Rune>
    let low: Array<Rune>

    init(text: String) {
        src = text.toRuneArray()
        low = src |> map { r: Rune => r.toLowerCase() } |> collectArray
    }

    prop size: Int64 {
        get() { src.size }
    }

    func at(i: Int64): Rune {
        if (i < src.size) { low[i] } else { r'\u{0}' }
    }

    func word(i: Int64, expected: String): ?Int64 {
        var p = i
        for (r in expected.toRuneArray()) {
            if (p >= src.size || low[p] != r) {
                return None
            }
            p++
        }
        p
    }

    func run(i: Int64, keep: (Rune) -> Bool): Int64 {
        var p = i
        while (p < src.size && keep(low[p])) {
            p++
        }
        p
    }

    func spaces(i: Int64): Int64 {
        run(i) { r: Rune => r.isWhiteSpace() }
    }

    func spaces1(i: Int64): ?Int64 {
        let p = spaces(i)
        if (p > i) { p } else { None }
    }

    func oneOf(i: Int64, chars: String): Bool {
        i < src.size && chars.contains(low[i].toString())
    }

    func text(from: Int64, to: Int64): String {
        String(src[from..to])
    }
}

func replaceAllMatches(text: String, matcher: (Scan, Int64) -> ?(Int64, String)): String {
    let scan = Scan(text)
    let out = StringBuilder()
    var i = 0
    while (i < scan.size) {
        match (matcher(scan, i)) {
            case Some((end, replacement)) where end > i =>
                out.append(replacement)
                i = end
            case _ =>
                out.append(scan.src[i])
                i++
        }
    }
    out.toString()
}

func replaceRegex(text: String, pattern: Regex, replacement: String): String {
    if (text == "") { text } else { pattern.replaceAll(text, replacement) }
}

func russianLower(r: Rune): Bool {
    (r >= r'а' && r <= r'я') || r == r'ё'
}

func matchLeadingCase(source: String, replacement: String): String {
    let first = source.toRuneArray()
    let rest = replacement.toRuneArray()
    if (first.size == 0 || rest.size == 0 || !first[0].isUpperCase()) {
        return replacement
    }
    rest[0].toUpperCase().toString() + String(rest[1..])
}

public func stripSystemChatter(text: String): String {
    if (text == "") {
        return ""
    }
    let untagged = replaceAllMatches(text) { s: Scan, i: Int64 =>
        let opened = s.word(i, "[system_meta:") ?? return None
        let closed = s.run(opened) { r: Rune => r != r']' }
        if (closed < s.size) { (closed + 1, "") } else { None }
    }
    let kept = splitParagraphs(untagged) |> map { paragraph: String =>
        if (isChatter(paragraph)) {
            String.join(paragraph.split("\n") |> filter { line: String => !isChatter(line) } |> collectArray, delimiter: "\n")
        } else {
            paragraph
        }
    } |> filter { paragraph: String => paragraph.trim() != "" } |> collectArray
    String.join(kept, delimiter: "\n\n")
}

func splitParagraphs(text: String): ArrayList<String> {
    let paragraphs = ArrayList<String>()
    let runes = text.toRuneArray()
    var start = 0
    var i = 0
    while (i < runes.size) {
        if (runes[i] == r'\n' && i + 1 < runes.size && runes[i + 1] == r'\n') {
            paragraphs.add(String(runes[start..i]))
            while (i < runes.size && runes[i] == r'\n') {
                i++
            }
            start = i
        } else {
            i++
        }
    }
    paragraphs.add(String(runes[start..]))
    paragraphs
}

func isChatter(chunk: String): Bool {
    let lowered = chunk.toAsciiLower()
    if (ENGLISH_CHATTER |> any { pattern: Regex => pattern.find(lowered).isSome() }) {
        return true
    }
    let words = chunk.toLower().replace("\t", " ").replace("\n", " ").replace("\r", " ").split(" ", removeEmpty: true)
    for (i in 0..words.size) {
        let tail = letterTail(words[i])
        let next = { offset: Int64 => if (i + offset < words.size) { words[i + offset] } else { "" } }
        if (tail.startsWith("вопрос") && next(1) == "уже") {
            let verbAt = if (next(2) == "был") { 3 } else { 2 }
            let verb = next(verbAt)
            if ((QUESTION_SHOWN_VERBS |> any { v: String => verb.startsWith(v) }) && letterTail(verb) == verb &&
                next(verbAt + 1).startsWith("выше")) {
                return true
            }
        }
        if (CLIENT_FORMS.contains(tail) && next(1) == "уже" && (CLIENT_SHOWN_VERBS |> any { v: String => next(2).startsWith(v) })) {
            return true
        }
    }
    false
}

func letterTail(word: String): String {
    let runes = word.toRuneArray()
    var start = runes.size
    while (start > 0 && runes[start - 1].isLetter()) {
        start--
    }
    String(runes[start..])
}

public func stripStreetAddresses(text: String): String {
    if (text == "") {
        return ""
    }
    replaceAllMatches(text) { s: Scan, i: Int64 =>
        let afterComma = if (s.at(i) == r',') { i + 1 } else { i }
        let start = s.spaces(afterComma)
        for (keyword in STREET_KEYWORDS) {
            if (let Some(end) <- s.word(start, keyword).flatMap { k: Int64 => streetTail(s, k) }) {
                let found = s.text(i, end)
                return (end, if (OWN_SHOP_STREETS.contains(streetKey(found))) { found } else { "" })
            }
        }
        None
    }
}

func streetTail(s: Scan, keywordEnd: Int64): ?Int64 {
    var p = s.spaces(keywordEnd)
    var words = 0
    while (true) {
        if (words >= 1 && s.at(p).isAsciiNumber()) {
            var end = s.run(p) { r: Rune => r.isAsciiNumber() }
            if (end < s.size && s.at(end).isLetter()) {
                end++
            }
            if (s.at(end) == r'/' && s.at(end + 1).isAsciiNumber()) {
                end = s.run(end + 1) { r: Rune => r.isAsciiNumber() }
            }
            return end
        }
        if (words == MAX_STREET_WORDS) {
            return None
        }
        var q = s.run(p) { r: Rune => r.isLetter() || r == r'-' }
        if (q == p) {
            return None
        }
        if (s.at(q) == r'.') {
            q++
        }
        p = s.spaces1(q) ?? return None
        words++
    }
    None
}

func streetKey(value: String): String {
    let runes = value.toRuneArray()
    var start = 0
    while (start < runes.size && (runes[start] == r',' || runes[start].isWhiteSpace())) {
        start++
    }
    String.join(String(runes[start..]).toLower().split(" ", removeEmpty: true), delimiter: " ")
}

public func stripToolCallLeakage(text: String): String {
    var out = text
    for (pattern in TOOL_CALL_LEAKS) {
        out = replaceRegex(out, pattern, " ")
    }
    out
}

public func stripSupplierNames(text: String): String {
    if (text == "") {
        return ""
    }
    var out = replaceAllMatches(text) { s: Scan, i: Int64 => russianTierSentence(s, i).map { end: Int64 => (end, " ") } }
    out = replaceRegex(out, ENGLISH_TIER_SENTENCE, " ")
    out = replaceAllMatches(out) { s: Scan, i: Int64 => ourSupplierClause(s, i).map { end: Int64 => (end, " ") } }
    out = replaceAllMatches(out) { s: Scan, i: Int64 =>
        supplierRun(s, i, true).map { end: Int64 =>
            let listed = SUPPLIER_LIST_JOINER.find(s.text(i, end).toLower()).isSome()
            (end, if (listed) { "других поставщиков" } else { "другого поставщика" })
        }
    }
    replaceAllMatches(out) { s: Scan, i: Int64 => supplierRun(s, i, false).map { end: Int64 => (end, " ") } }
}

func russianTierSentence(s: Scan, i: Int64): ?Int64 {
    let head = s.run(s.word(i, "результат") ?? return None, russianLower)
    let p = s.spaces1(head) ?? return None
    let withFrom = s.word(p, "от").flatMap { q: Int64 => s.spaces1(q) }.flatMap { q: Int64 => tierSentenceTail(s, q) }
    withFrom ?? tierSentenceTail(s, p)
}

func tierSentenceTail(s: Scan, p: Int64): ?Int64 {
    let source = s.run(p) { r: Rune => !r.isWhiteSpace() }
    if (source == p) {
        return None
    }
    let shown = s.run(s.word(s.spaces1(source) ?? return None, "показан") ?? return None, russianLower)
    var end = s.run(s.word(s.spaces1(shown) ?? return None, "перв") ?? return None, russianLower)
    if (s.oneOf(end, ".,;")) {
        end++
    }
    s.spaces(end)
}

func ourSupplierClause(s: Scan, i: Int64): ?Int64 {
    let dash = s.spaces(i)
    if (!s.oneOf(dash, DASHES)) {
        return None
    }
    let p = s.spaces(dash + 1)
    let starts = ArrayList<Int64>()
    if (let Some(afterThis) <- s.word(p, "это").flatMap { q: Int64 => s.spaces1(q) }) {
        starts.add(afterThis)
    }
    starts.add(p)
    for (start in starts) {
        for (adjective in ["наш", "наши"]) {
            let noun = s.word(start, adjective).flatMap { q: Int64 => s.spaces1(q) }.flatMap { q: Int64 => s.word(q, "поставщик") }
            if (let Some(stem) <- noun) {
                let end = s.run(stem, russianLower)
                return if (s.oneOf(end, ".,;")) { end + 1 } else { end }
            }
        }
    }
    None
}

func supplierAt(s: Scan, p: Int64): ?Int64 {
    for (name in SUPPLIER_NAMES) {
        if (let Some(end) <- s.word(p, name)) {
            return end
        }
    }
    None
}

func supplierRun(s: Scan, i: Int64, allowList: Bool): ?Int64 {
    if (i > 0 && !s.at(i - 1).isWhiteSpace() && !s.oneOf(i - 1, BEFORE_NAME)) {
        return None
    }
    let ends = ArrayList<Int64>([supplierAt(s, i) ?? return None])
    while (allowList) {
        let p = s.spaces(ends[ends.size - 1])
        let next = SUPPLIER_JOINERS |> filterMap { joiner: String => s.word(p, joiner).flatMap { q: Int64 => supplierAt(s, s.spaces(q)) } } |> first
        match (next) {
            case Some(end) => ends.add(end)
            case None => break
        }
    }
    var k = ends.size - 1
    while (k >= 0) {
        if (ends[k] == s.size || s.at(ends[k]).isWhiteSpace() || s.oneOf(ends[k], AFTER_NAME)) {
            return ends[k]
        }
        k--
    }
    None
}

public func supplierWordToWarehouse(text: String): String {
    if (text == "") {
        return ""
    }
    let located = replaceAllMatches(text) { s: Scan, i: Int64 => supplierLocation(s, i) }
    let renamed = replaceAllMatches(located) { s: Scan, i: Int64 =>
        let stem = s.word(i, "поставщик") ?? return None
        for ((ending, warehouse) in WAREHOUSE_BY_ENDING) {
            if (let Some(end) <- s.word(stem, ending)) {
                return (end, matchLeadingCase(s.text(i, end), warehouse))
            }
        }
        (stem, matchLeadingCase(s.text(i, stem), "склад"))
    }
    replaceAllMatches(renamed) { s: Scan, i: Int64 =>
        if ((i > 0 && s.src[i - 1].isLetter()) || s.at(i) != r'с') {
            return None
        }
        let end = s.word(s.spaces1(i + 1) ?? return None, "склад") ?? return None
        (end, matchLeadingCase(s.text(i, i + 1), "со") + s.text(i + 1, end))
    }
}

func supplierLocation(s: Scan, i: Int64): ?(Int64, String) {
    if ((i > 0 && s.src[i - 1].isLetter()) || s.at(i) != r'у') {
        return None
    }
    let p = s.spaces1(i + 1) ?? return None
    let options = ArrayList<(Int64, String)>()
    for ((adjective, prepositional) in LOCATION_ADJECTIVES) {
        if (let Some(q) <- s.word(p, adjective).flatMap { a: Int64 => s.spaces1(a) }) {
            options.add((q, "${prepositional} "))
            break
        }
    }
    options.add((p, ""))
    for ((start, rendered) in options) {
        if (let Some(stem) <- s.word(start, "поставщик")) {
            for ((ending, noun) in [("ов", "складах"), ("а", "складе")]) {
                if (let Some(end) <- s.word(stem, ending)) {
                    if (!s.at(end).isLetter()) {
                        return (end, matchLeadingCase(s.text(i, end), "на ${rendered}${noun}"))
                    }
                }
            }
        }
    }
    None
}

let NUMBER_LINE_LABELS = ["Артикул:", "OEM-номер:"]
let NUMBER_LINE_KINDS = ["(оригинал)", "(аналог)"]

func numberLineValue(line: String): ?String {
    let trimmed = line.trimAscii()
    let label = (NUMBER_LINE_LABELS |> filter { l: String => trimmed.startsWith(l) } |> first) ?? return None
    let words = trimmed[label.size..].split(" ", removeEmpty: true)
    if (words.size == 1 || (words.size == 2 && NUMBER_LINE_KINDS.contains(words[1]))) {
        Some(words[0])
    } else {
        None
    }
}

public func collectShownArticles(texts: Array<String>): HashSet<String> {
    let shown = HashSet<String>()
    for (text in texts) {
        for (line in text.split("\n")) {
            if (let Some(number) <- numberLineValue(line)) {
                shown.add(normalizeArticle(number))
            }
        }
        let current = StringBuilder()
        for (r in (text + " ").toRuneArray()) {
            if (isTokenBreak(r)) {
                var token = current.toString()
                current.reset()
                while (token.size > 0 && TOKEN_TAIL.contains(String(token.toRuneArray()[token.toRuneArray().size - 1]))) {
                    let runes = token.toRuneArray()
                    token = String(runes[..runes.size - 1])
                }
                if (isArticleToken(token)) {
                    shown.add(normalizeArticle(token))
                }
            } else {
                current.append(r)
            }
        }
    }
    shown
}

public func stripArticleNumbers(text: String, keep!: ?HashSet<String> = None): String {
    if (text == "") {
        return ""
    }
    let kept = text.split("\n") |> filter { line: String =>
        match (numberLineValue(line)) {
            case Some(number) => keep.map { allowed: HashSet<String> => allowed.contains(normalizeArticle(number)) } ?? false
            case None => true
        }
    } |> collectArray
    let withoutLines = String.join(kept, delimiter: "\n")
    if (let Some(allowed) <- keep) {
        return replaceAllMatches(withoutLines) { s: Scan, i: Int64 =>
            if (i > 0 && !isTokenBreak(s.src[i - 1])) {
                return None
            }
            let end = s.run(i) { r: Rune => !isTokenBreak(r) }
            if (end == i) {
                return None
            }
            var coreEnd = end
            while (coreEnd > i && TOKEN_TAIL.contains(s.src[coreEnd - 1].toString())) {
                coreEnd--
            }
            let core = s.text(i, coreEnd)
            if (isArticleToken(core) && !allowed.contains(normalizeArticle(core))) { (end, s.text(coreEnd, end)) } else {
                (end, s.text(i, end))
            }
        }
    }
    let unlabeled = replaceAllMatches(withoutLines) { s: Scan, i: Int64 =>
        if (i == 0) {
            if (let Some(end) <- articleLabel(s, 0)) {
                return (end, "")
            }
        }
        if (!s.at(i).isWhiteSpace() && !s.oneOf(i, BEFORE_NAME)) {
            return None
        }
        articleLabel(s, i + 1).map { end: Int64 => (end, s.text(i, i + 1)) }
    }
    replaceAllMatches(unlabeled) { s: Scan, i: Int64 =>
        if (i > 0 && !isTokenBreak(s.src[i - 1])) {
            return None
        }
        let end = s.run(i) { r: Rune => !isTokenBreak(r) }
        if (end == i) {
            return None
        }
        var coreEnd = end
        while (coreEnd > i && TOKEN_TAIL.contains(s.src[coreEnd - 1].toString())) {
            coreEnd--
        }
        if (isArticleToken(s.text(i, coreEnd))) { (end, s.text(coreEnd, end)) } else { (end, s.text(i, end)) }
    }
}

func isTokenBreak(r: Rune): Bool {
    r.isWhiteSpace() || TOKEN_BREAKS.contains(r.toString())
}

func articleLabel(s: Scan, p: Int64): ?Int64 {
    let label = firstFound([
        { => s.word(p, "артикул").map { q: Int64 => s.run(q, russianLower) } },
        { => s.word(p, "арт").map { q: Int64 => optionalDot(s, q) } },
        { => s.word(p, "номер").flatMap { q: Int64 => s.spaces1(q) }.flatMap { q: Int64 => s.word(q, "детали") } },
        { => s.word(p, "парт").flatMap { q: Int64 =>
            firstFound([{ => if (s.oneOf(q, "- ")) { s.word(q + 1, "номер") } else { None<Int64> } }, { => s.word(q, "номер") }])
        } },
        { => s.word(p, "part").map { q: Int64 => s.spaces(q) }.flatMap { q: Int64 =>
            firstFound([{ => s.word(q, "no").map { n: Int64 => optionalDot(s, n) } }, { => s.word(q, "number") }])
        } },
        { => s.word(p, "art").map { q: Int64 => optionalDot(s, q) } },
        { => s.word(p, "oem").map { q: Int64 =>
            let spaced = s.spaces(q)
            firstFound(["код", "номер", "number", "code"] |> map { kind: String => { => s.word(spaced, kind) } } |> collectArray) ?? q
        } },
        { => s.word(p, "каталожн").map { q: Int64 => s.run(q, russianLower) }.flatMap { q: Int64 => s.spaces1(q) }
            .flatMap { q: Int64 => s.word(q, "номер") }.map { q: Int64 => s.run(q, russianLower) } }
    ])
    let end = s.spaces(label ?? return None)
    let marked = if (s.oneOf(end, ":№#")) { end + 1 } else { end }
    s.spaces(marked)
}

func firstFound(attempts: Array<() -> ?Int64>): ?Int64 {
    for (attempt in attempts) {
        if (let Some(end) <- attempt()) {
            return end
        }
    }
    None
}

func optionalDot(s: Scan, p: Int64): Int64 {
    if (s.at(p) == r'.') { p + 1 } else { p }
}

func isArticleToken(token: String): Bool {
    let raw = token.trim()
    if (raw == "" || isUrl(raw) || startsWithDimensions(raw)) {
        return false
    }
    let normalized = normalizeArticle(raw)
    if (normalized == "" || isLicencePlate(normalized)) {
        return false
    }
    let runes = normalized.toRuneArray()
    (runes |> any { r: Rune => r.isAsciiUpperCase() }) && (runes |> any { r: Rune => r.isAsciiNumber() }) && looksLikeArticle(raw)
}

func isUrl(raw: String): Bool {
    let lowered = raw.toAsciiLower()
    ["http://", "https://", "www."] |> any { prefix: String => lowered.startsWith(prefix) && lowered.size > prefix.size }
}

func startsWithDimensions(raw: String): Bool {
    let s = Scan(raw)
    let number = { p: Int64 =>
        let whole = s.run(p) { r: Rune => r.isAsciiNumber() }
        if (whole == p) {
            None<Int64>
        } else if (s.oneOf(whole, ".,") && s.at(whole + 1).isAsciiNumber()) {
            s.run(whole + 1) { r: Rune => r.isAsciiNumber() }
        } else {
            whole
        }
    }
    var p = number(0) ?? return false
    var groups = 0
    while (true) {
        let sign = s.spaces(p)
        if (!s.oneOf(sign, "xх×")) {
            break
        }
        p = number(s.spaces(sign + 1)) ?? break
        groups++
    }
    groups > 0
}

func isLicencePlate(normalized: String): Bool {
    let runes = normalized.toRuneArray()
    let digits = { from: Int64, to: Int64 => runes[from..to] |> all { r: Rune => r.isAsciiNumber() } }
    (runes.size == 7 || runes.size == 8) && digits(0, 3) && digits(runes.size - 2, runes.size) &&
        (runes[3..runes.size - 2] |> all { r: Rune => r.isAsciiUpperCase() })
}

public func tidyRedactedText(text: String): String {
    var out = replaceAllMatches(text) { s: Scan, i: Int64 =>
        let end = s.run(i) { r: Rune => r == r' ' || r == r'\t' }
        if (end - i >= 2) { (end, " ") } else { None }
    }
    out = replaceAllMatches(out) { s: Scan, i: Int64 =>
        let comma = s.spaces(i)
        if (s.at(comma) != r',') {
            return None
        }
        let dash = s.spaces(comma + 1)
        if (s.oneOf(dash, DASHES) && s.at(dash + 1).isWhiteSpace()) { (dash, " ") } else { None }
    }
    out = replaceAllMatches(out) { s: Scan, i: Int64 =>
        let mark = s.spaces1(i) ?? return None
        if (s.oneOf(mark, ",;:.!?")) { (mark + 1, s.text(mark, mark + 1)) } else { None }
    }
    out = replaceAllMatches(out) { s: Scan, i: Int64 =>
        if (!s.oneOf(i, ",;")) {
            return None
        }
        let next = s.spaces(i + 1)
        if (s.oneOf(next, ",;")) { (next, "") } else { None }
    }
    out = replaceAllMatches(out) { s: Scan, i: Int64 =>
        let close = if (s.at(i) == r'(') { r')' } else if (s.at(i) == r'«') { r'»' } else { return None }
        let end = s.spaces(i + 1)
        if (s.at(end) == close) { (end + 1, "") } else { None }
    }
    out = replaceAllMatches(out) { s: Scan, i: Int64 =>
        let dash = s.spaces1(i) ?? return None
        if (!s.oneOf(dash, DASHES)) {
            return None
        }
        let next = s.spaces1(dash + 1) ?? return None
        if (s.oneOf(next, DASHES) && s.at(next + 1).isWhiteSpace()) { (next, " ") } else { None }
    }
    out = replaceAllMatches(out) { s: Scan, i: Int64 =>
        if (i > 0 && s.src[i - 1] != r'\n') {
            return None
        }
        let mark = s.run(i) { r: Rune => r == r' ' || r == r'\t' }
        if (s.oneOf(mark, ",;:—–")) { (s.spaces(mark + 1), "") } else { None }
    }
    out = replaceAllMatches(out) { s: Scan, i: Int64 =>
        let end = s.run(i) { r: Rune => r == r'\n' }
        if (end - i >= 3) { (end, "\n\n") } else { None }
    }
    let lines = out.split("\n") |> map { line: String =>
        let runes = line.toRuneArray()
        var end = runes.size
        while (end > 0 && (runes[end - 1] == r' ' || runes[end - 1] == r'\t')) {
            end--
        }
        String(runes[0..end])
    } |> collectArray
    String.join(lines, delimiter: "\n").trim()
}

public func sanitizeClientText(text: String, allowArticles!: Bool = false, shownArticles!: ?HashSet<String> = None): String {
    if (text == "") {
        return ""
    }
    let withoutToolCalls = stripToolCallLeakage(stripStreetAddresses(stripSystemChatter(text)))
    let withoutSuppliers = supplierWordToWarehouse(stripSupplierNames(withoutToolCalls))
    tidyRedactedText(if (allowArticles) { withoutSuppliers } else { stripArticleNumbers(withoutSuppliers, keep: shownArticles) })
}

public func hasLeakedIdentifiers(text: String): Bool {
    let scan = Scan(text)
    for (i in 0..scan.size) {
        if (supplierRun(scan, i, false).isSome()) {
            return true
        }
    }
    let tokens = ArrayList<String>()
    let current = StringBuilder()
    for (r in text.toRuneArray()) {
        if (isTokenBreak(r)) {
            tokens.add(current.toString())
            current.reset()
        } else {
            current.append(r)
        }
    }
    tokens.add(current.toString())
    tokens |> any { token: String =>
        let runes = token.toRuneArray()
        var end = runes.size
        while (end > 0 && ".,;:!?".contains(runes[end - 1].toString())) {
            end--
        }
        isArticleToken(String(runes[0..end]))
    }
}
