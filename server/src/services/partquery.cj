package carmax_server.services

import std.collection.*
import std.convert.*
import std.env.*
import std.regex.*
import std.time.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.http.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

public const MAX_QUEUED_PARTS = 10
const MAX_PART_NAME_WORDS = 8
const MAX_PART_NAME_CHARS = 120
const MAX_EXTRACTED_NAME_CHARS = 60
const MIN_TEXT_CHARS_FOR_REFINE = 12
const MAX_PROFESSIONAL_NAME_CHARS = 120
const PROFESSIONALIZE_MAX_TOKENS = 80
const EXTRACTION_MAX_TOKENS = 700
const MAX_EXTRACTED_OPTIONS = 4
const MAX_CAR_MENTIONS = 5
const MIN_SEGMENT_CHARS = 3
const MAX_SEGMENT_CHARS = 120
const MIN_NAME_LETTERS = 3
const SAME_PART_SHARE = 0.6
const MAX_REPLY_INTENT_CHARS = 40
const DEFAULT_LLM_CACHE_SECONDS = 30 * 24 * 60 * 60

let PLACEHOLDER_PART_NAMES = ["", "-", "--", "?", "nothing", "none", "null", "undefined", "unknown", "unclear", "n/a",
    "na", "not specified", "not provided", "no part", "ничего", "нет", "неизвестно", "не указано", "не указана",
    "не понятно", "непонятно", "белгісіз", "жоқ"]
let FILLER_WORDS = ["привет", "приветствую", "здравствуйте", "здравствуй", "здрасте", "здарова", "добрый", "доброе",
    "доброго", "день", "дня", "утро", "утра", "вечер", "вечера", "ночи", "салам", "саламалейкум", "ассалам", "алейкум",
    "спасибо", "благодарю", "пожалуйста", "извините", "простите", "ок", "окей", "хорошо", "ладно", "мой", "моя", "мое",
    "моё", "это", "вот", "мне", "сәлем", "салем", "сәлеметсіз", "сәлеметсізбе", "ассалаумағалейкум", "рахмет", "рақмет",
    "жақсы", "қайырлы", "таң", "күн", "кеш", "бе", "hello", "hi", "hey", "yo", "good", "morning", "afternoon", "evening",
    "day", "thanks", "thank", "you", "please", "ok", "okay", "fine", "sorry", "vin", "вин", "код", "кода"]
let PART_NAME_STOPWORDS = ["для", "на", "в", "с", "и", "по", "от", "до", "к", "у", "за", "the", "a", "for", "of", "to",
    "and", "деталь", "запчасть", "part"]
let POSITION_AXES = [["передн", "задн"], ["лев", "прав"], ["верхн", "нижн"], ["внутренн", "наружн"]]

let BOT_COMMAND = Regex("^/[a-z0-9_]{1,32}(?:@[a-z0-9_]{1,32})?$")
let INSTRUCTION_OPENER = Regex("^\\s*(?:пожалуйста[\\s,]*)?(?:укажите|уточните|напишите|введите|пришлите|отправьте|" +
    "назовите|скажите|выберите|повторите|попробуйте|опишите|сообщите|предоставьте|загрузите|прикрепите|specify|provide|" +
    "please|enter|describe|upload|attach|tell\\s+me|send\\s+me|choose|select|repeat|try)(?!${LETTER})")
let REFUSAL = Regex("(?:не\\s+(?:удалось|могу|получилось|вижу|распозна|определ)|невозможно\\s+определ|нет\\s+(?:изображени|" +
    "фото|данных)|затрудняюсь|не\\s+ясно|неясно|unable\\s+to|cannot\\s+(?:identify|determine|see)|" +
    "can't\\s+(?:identify|determine|see)|not\\s+(?:clear|sure|possible)|no\\s+image|unclear|unknown)")
let GREETING_ONLY = Regex("^\\s*(?:салам|салем|сәлем|привет|здравствуй(?:те)?|добрый\\s+(?:день|вечер|утро)|доброе\\s+утро|" +
    "hi|hello|hey|assalam[a-z0-9_]*|рахмет|спасибо|thanks|thank\\s+you|ok|окей|хорошо|да|нет|yes|no)[\\s!.,)?]*$")
let TRUCK_TERMS = Regex("(?:грузов(?:ой|ая|ое|ые)|грузовик[a-z0-9_]*|тягач[a-z0-9_]*|полуприцеп[a-z0-9_]*|камаз[a-z0-9_]*|" +
    "маз\\b|daf\\b|man\\b|scania\\b|volvo\\s+fh\\b|iveco\\s+stralis\\b)")
let NOISE_MARKERS = Regex("(?:^|\\s)(?:сам(?:а|о|и|ы|е)?|тоже|также|ещ(?:е|ё)|нужн${LETTER}*|надо|хочу|ищу|есть|" +
    "подскаж${LETTER}*|давай${LETTER}*|на\\s+(?:тойот${LETTER}*|киа|kia|хендай|hyundai|мазд${LETTER}*|нисан${LETTER}*|" +
    "ниссан${LETTER}*|toyota|mazda|nissan|lexus|лексус|шевроле|chevrolet|фольксваген|volkswagen|ford|форд|bmw|бмв|" +
    "мерседес|mercedes|ауди|audi|шкода|skoda|рено|renault|дэу|daewoo|опель|opel|субару|subaru|митсубиси|mitsubishi))(?=$|\\s)")
let REQUEST_PREFIX = Regex("^\\s*(?:мне\\s+|нам\\s+)?(?:нуж${LETTER}*|надо|хочу(?:\\s+купить|\\s+заказать)?|ищу|" +
    "подбер(?:и|ь)те?|найд(?:и|і)те?|посмотр(?:и|ь)те?|прив(?:е|и)т(?:,|!|\\.|\\s)+|здравствуй(?:те)?(?:,|!|\\.|\\s)+|" +
    "приветствую(?:,|!|\\.|\\s)+|добр(?:ый|ое)\\s+(?:день|вечер|утро)(?:,|!|\\.|\\s)+|hi(?:,|!|\\.|\\s)+|" +
    "hey(?:,|!|\\.|\\s)+|hello(?:,|!|\\.|\\s)+|есть\\s+ли(?:\\s+у\\s+вас)?|у\\s+вас\\s+есть|i\\s+need|i\\s+want|" +
    "i'?m\\s+looking\\s+for|looking\\s+for|do\\s+you\\s+have|can\\s+you\\s+find|find\\s+me|please\\s+find|give\\s+me|" +
    "маған\\s+керек|керек|тауып\\s+бер(?:і|и)ңіз)\\s*(?::|-|–)?\\s*")
let NON_PART_SEGMENT = Regex("^(?:здравствуй(?:те)?|прив(?:е|и)т|приветствую|добрый\\s+день|добрый\\s+вечер|доброе\\s+утро|hi|" +
    "hey|hello|hola|спасибо|пожалуйста|thanks?|thank\\s+you|please|ладно|окей|ok|okay)$")
let QUALIFIER_WORD = Regex("^(?:\\d+|шт\\.?|штук(?:и|а)?|pcs?\\.?|pieces?|x|перед(?:н(?:ий|яя|ие|его))?|" +
    "зад(?:н(?:ий|яя|ие|его))?|прав(?:ый|ая|ые|ого|о)?|лев(?:ый|ая|ые|ого|о)?|верхн(?:ий|яя|ие)?|нижн(?:ий|яя|ие)?|" +
    "внутренн(?:ий|яя|ие)?|наружн(?:ый|ая|ые)?|front|rear|back|left|right|upper|lower|inner|outer|оба|обе|пара|" +
    "комплект|set|pair)\\.?$")
let SEGMENT_HEAD = Regex("^\\s*(?:\\d{1,2}\\s*(?:\\.|\\)|:|-)|-|–|—|•|\\*|·)\\s*")
let SEGMENT_TAIL = Regex("(?:\\.|;)+\\s*$")
let NUMBERED_MARKER = Regex("(?:^|\\s)\\d{1,2}\\s*(?:\\.|\\))\\s*${LETTER}")
let INLINE_SEPARATOR = Regex("\\s*,\\s*|\\s+(?:и|а\\s+также|and|plus|және)\\s+")
let CHECKOUT_INTENT = Regex("\\b(?:checkout|check\\s*out|place\\s+(?:the\\s+)?order|order\\s+(?:it\\s+)?all|" +
    "buy\\s+(?:them\\s+)?all|pay(?:ment|ing)?|proceed|finish\\s+(?:the\\s+)?order)\\b|оформ${LETTER}*|оплат${LETTER}*|" +
    "заверш${LETTER}*|закаж${LETTER}*\\s+(?:вс(?:е|ё)|их|это)|вс(?:е|ё)\\s+беру|беру\\s+вс(?:е|ё)|подтвержда${LETTER}*|" +
    "итого|рәсімде|төле")
let CART_REVIEW_INTENT = Regex("\\b(?:cart|basket|my\\s+list|what\\s+did\\s+i\\s+(?:pick|choose|select)|" +
    "show\\s+(?:me\\s+)?(?:the\\s+)?(?:cart|list|order))\\b|корзин|что\\s+я\\s+выбрал|мой\\s+список|список\\s+заказа|" +
    "покажи\\s+заказ|себет")
let SKIP_INTENT = Regex("\\b(?:skip\\s+(?:it|this|that)?|next\\s+part|forget\\s+(?:it|this)|no\\s+thanks)\\b|" +
    "пропуст${LETTER}*|эт(?:о|у)\\s+не\\s+нужн${LETTER}*|без\\s+не(?:е|ё)|следующ(?:ая|ий|ее|ую)\\s+" +
    "(?:деталь|запчаст${LETTER}*|позици${LETTER}*)|өткіз${LETTER}*")
let AFFIRMATIVE = Regex("^(?:y|yes|yep|yeah|yay|ok|okay|okey|sure|correct|confirm(?:ed)?|confirm\\s+it|that'?s\\s+right|" +
    "go\\s+ahead|place\\s+(?:the\\s+)?order|да|ага|угу|верно|всё\\s+верно|все\\s+верно|правильно|подтвержда(?:ю|е)[a-z0-9_]*|" +
    "подтверждаю|согласен|согласна|давай(?:те)?|оформляй(?:те)?|заказывай(?:те)?|иә|жарайды|дұрыс)$")
let NEGATIVE = Regex("^(?:n|no|nope|nah|cancel|stop|wait|not\\s+yet|нет|неа|отмена|отмени(?:ть)?|стоп|погоди|подожди|" +
    "не\\s+надо|жоқ|тоқта)$")
let PROFESSIONAL_LABEL = Regex("^(?:наименование|название)\\s*:\\s*")
let ALTERNATIVES = Regex("\\s(?:или|либо)\\s|,|;|/")
let SECOND_SENTENCE = Regex("(?:\\.|!|\\?|;|:)\\s+${LETTER}")

func lower(text: String): String {
    text.toLower()
}

func trimChars(value: String, leading: String, trailing: String): String {
    var runes = value.toRuneArray()
    var start = 0
    var end = runes.size
    while (start < end && leading.contains(String(runes[start]))) {
        start++
    }
    while (end > start && trailing.contains(String(runes[end - 1]))) {
        end--
    }
    String(runes[start..end])
}

func collapseSpaces(text: String): String {
    String.join(text.split(" ", removeEmpty: true) |> map { word: String => word.trimAscii() } |>
        filter { word: String => word != "" } |> collectArray, delimiter: " ")
}

func runeCount(text: String): Int64 {
    text.toRuneArray().size
}

public func isPlaceholderPartName(value: String): Bool {
    PLACEHOLDER_PART_NAMES.contains(trimChars(lower(value).trimAscii(), "«\"'`", "»\"'`.!,").trimAscii())
}

public func isConversationalFiller(value: String): Bool {
    let trimmed = value.trimAscii()
    if (trimmed == "") {
        return true
    }
    if (trimmed.toRuneArray() |> any { r: Rune => r.isAsciiNumber() }) {
        return false
    }
    let words = letterRuns(lower(trimmed))
    !words.isEmpty() && (words |> all { word: String => FILLER_WORDS.contains(word) })
}

public func normalizePartQuery(value: String): String {
    let trimmed = collapseSpaces(value.replace("\n", " ").replace("\t", " "))
    if (isPlaceholderPartName(trimmed)) { "" } else { trimmed }
}

func partNameTokens(value: String): Array<String> {
    letterRuns(lower(value).replace("ё", "е"), digits: true) |> filter { word: String =>
        runeCount(word) > 1 && !PART_NAME_STOPWORDS.contains(word)
    } |> collectArray
}

func positionAxes(tokens: Array<String>): Array<?Int64> {
    POSITION_AXES |> map { axis: Array<String> =>
        (0..axis.size |> filter { i: Int64 => tokens |> any { token: String => token.startsWith(axis[i]) } } |> first)
    } |> collectArray
}

public func namesSamePart(a: String, b: String): Bool {
    let left = partNameTokens(a)
    let right = partNameTokens(b)
    if (left.isEmpty() || right.isEmpty()) {
        return true
    }
    let leftAxes = positionAxes(left)
    let rightAxes = positionAxes(right)
    for (axis in 0..POSITION_AXES.size) {
        if (let (Some(l), Some(r)) <- (leftAxes[axis], rightAxes[axis])) {
            if (l != r) {
                return false
            }
        }
    }
    let shared = left |> filter { token: String => right.contains(token) } |> count
    Float64(shared) / Float64(max(left.size, right.size)) >= SAME_PART_SHARE
}

public func resolvePartQuery(modelPartName: String, imagePartName: String, suppliedPartName: String,
    rawSearchQuery: String, userText: String): (String, String) {
    let ladder = [("model", modelPartName, false), ("image", imagePartName, false), ("supplied", suppliedPartName, true),
        ("raw_query", rawSearchQuery, true), ("user_text", userText, true)]
    for ((source, value, isCustomerText) in ladder) {
        let partName = normalizePartQuery(value)
        if (partName == "" || (isCustomerText && isConversationalFiller(partName))) {
            continue
        }
        return (partName, source)
    }
    ("", "")
}

public func checkPartNameShape(value: String): String {
    let text = value.trimAscii()
    if (text == "") {
        return "empty"
    }
    let folded = lower(text)
    if (BOT_COMMAND.find(folded).isSome()) {
        return "bot_command"
    }
    if (runeCount(text) > MAX_PART_NAME_CHARS) {
        return "too_long"
    }
    if (GREETING_ONLY.find(folded).isSome()) {
        return "greeting"
    }
    if (INSTRUCTION_OPENER.find(folded).isSome()) {
        return "instruction_text"
    }
    if (REFUSAL.find(folded).isSome()) {
        return "model_refusal"
    }
    if (text.split(" ", removeEmpty: true).size > MAX_PART_NAME_WORDS) {
        return "too_long"
    }
    if (!(text.toRuneArray() |> any { r: Rune => r.isLetter() || r.isNumber() })) {
        return "no_letters"
    }
    ""
}

public func looksNoisy(partName: String): Bool {
    let value = partName.trimAscii()
    let size = runeCount(value)
    if (size < MIN_TEXT_CHARS_FOR_REFINE) {
        return false
    }
    size > MAX_EXTRACTED_NAME_CHARS || NOISE_MARKERS.find(lower(value)).isSome()
}

public func stripRequestPrefix(text: String): String {
    var out = text
    for (_ in 0..3) {
        let end = REQUEST_PREFIX.find(lower(out)).map { m: MatchData => m.matchPosition().end } ?? 0
        if (end == 0) {
            break
        }
        out = out[end..]
    }
    out
}

func cleanSegment(segment: String): String {
    var text = segment
    if (let Some(m) <- SEGMENT_HEAD.find(text)) {
        text = text[m.matchPosition().end..]
    }
    if (let Some(m) <- SEGMENT_TAIL.find(text)) {
        text = text[..m.matchPosition().start]
    }
    collapseSpaces(text.replace("\t", " ").replace("\n", " "))
}

func isQualifierOnly(segment: String): Bool {
    let tokens = lower(segment).split(" ", removeEmpty: true)
    !tokens.isEmpty() && (tokens |> all { token: String => QUALIFIER_WORD.find(token).isSome() })
}

func isSearchableSegment(segment: String): Bool {
    let text = segment.trimAscii()
    let size = runeCount(text)
    if (size < MIN_SEGMENT_CHARS || size > MAX_SEGMENT_CHARS || isQualifierOnly(text) ||
        NON_PART_SEGMENT.find(lower(text)).isSome()) {
        return false
    }
    looksLikeArticle(text) || (letterRuns(text) |> any { run: String => runeCount(run) >= MIN_NAME_LETTERS })
}

func finalizeSegments(segments: Array<String>): Array<String> {
    let merged = ArrayList<String>()
    for (segment in segments) {
        let cleaned = cleanSegment(stripRequestPrefix(cleanSegment(segment)))
        if (cleaned == "") {
            continue
        }
        if (!merged.isEmpty() && isQualifierOnly(cleaned)) {
            merged[merged.size - 1] = "${merged[merged.size - 1]} ${cleaned}"
        } else {
            merged.add(cleaned)
        }
    }
    let unique = ArrayList<String>()
    for (segment in merged where isSearchableSegment(segment) && !(unique |> any { u: String => lower(u) == lower(segment) })) {
        unique.add(segment)
        if (unique.size >= MAX_QUEUED_PARTS) {
            break
        }
    }
    unique.toArray()
}

func splitAt(text: String, starts: Array<Int64>): Array<String> {
    let pieces = ArrayList<String>()
    var from = 0
    for (start in starts where start > from) {
        pieces.add(text[from..start])
        from = start
    }
    pieces.add(text[from..])
    pieces.toArray()
}

func splitBy(text: String, separator: Regex): Array<String> {
    let pieces = ArrayList<String>()
    var from = 0
    for (m in separator.findAll(lower(text))) {
        let position = m.matchPosition()
        if (position.end > position.start) {
            pieces.add(text[from..position.start])
            from = position.end
        }
    }
    pieces.add(text[from..])
    pieces.toArray()
}

public func parsePartList(rawText: String): (Array<String>, String) {
    let text = rawText.trimAscii()
    if (text == "") {
        return ([], "empty")
    }
    if (isSkipIntent(text) || isCheckoutIntent(text) || isCartReviewIntent(text) || isAffirmative(text) || isNegative(text)) {
        return ([], "control_phrase")
    }
    let lines = text.replace("\r", "").split("\n") |> map { line: String => cleanSegment(stripRequestPrefix(line)) } |>
        filter { line: String => line != "" } |> collectArray
    if (lines.size >= 2) {
        let parts = finalizeSegments(lines)
        if (parts.size >= 2) {
            return (parts, "newline_list")
        }
    }
    let body = stripRequestPrefix(text)
    let markers = NUMBERED_MARKER.findAll(lower(body)) |> map { m: MatchData => m.matchPosition().start } |> collectArray
    let numbered = splitAt(body, markers) |> map { piece: String => cleanSegment(piece) } |> filter { p: String => p != "" } |>
        collectArray
    if (numbered.size >= 2) {
        let parts = finalizeSegments(numbered)
        if (parts.size >= 2) {
            return (parts, "numbered_list")
        }
    }
    if (body.contains(";")) {
        let parts = finalizeSegments(body.split(";") |> map { p: String => p.trimAscii() } |> collectArray)
        if (parts.size >= 2) {
            return (parts, "semicolon_list")
        }
    }
    let inline = splitBy(body, INLINE_SEPARATOR) |> map { p: String => cleanSegment(p) } |> filter { p: String => p != "" } |>
        collectArray
    if (splitBy(body, INLINE_SEPARATOR).size >= 2) {
        let standalone = inline |> all { p: String => isSearchableSegment(p) }
        let parts = finalizeSegments(inline)
        if (parts.size >= 2 && standalone) {
            return (parts, "inline_separator")
        }
        if (!standalone) {
            return ([], "qualified_single_part")
        }
    }
    ([], "single_part")
}

public func isCheckoutIntent(text: String): Bool {
    CHECKOUT_INTENT.find(lower(text)).isSome()
}

public func isCartReviewIntent(text: String): Bool {
    !isCartRestoreIntent(text) && CART_REVIEW_INTENT.find(lower(text)).isSome()
}

public func isSkipIntent(text: String): Bool {
    SKIP_INTENT.find(lower(text)).isSome()
}

func shortReply(text: String): ?String {
    let value = trimChars(lower(text).trimAscii(), "", "!., ")
    if (value == "" || runeCount(value) > MAX_REPLY_INTENT_CHARS) { None } else { value }
}

public func isAffirmative(text: String): Bool {
    shortReply(text).map { value: String => AFFIRMATIVE.find(value).isSome() } ?? false
}

public func isNegative(text: String): Bool {
    shortReply(text).map { value: String => NEGATIVE.find(value).isSome() } ?? false
}

public class ExtractedPart {
    public ExtractedPart(public let partName: String, public let raw: String, public let confidence: String,
        public let question: String, public let options: Array<String>) {}

    public var colloquial = false
    public var restored = false
}

public class PartExtraction {
    public PartExtraction(public let items: Array<ExtractedPart>, public let carMentions: Array<String>,
        public let source: String, public let reason: String) {}
}

func cleanName(value: String): String {
    collapseSpaces(value.replace("«", "").replace("»", "").replace("\"", "").replace("'", "").replace("`", "")
        .replace("\n", " ").replace("\t", " "))
}

func isUsableName(value: String, maxChars!: Int64 = MAX_EXTRACTED_NAME_CHARS): Bool {
    let name = cleanName(value)
    let size = runeCount(name)
    size >= MIN_NAME_LETTERS && size <= maxChars && (letterRuns(name) |> any { run: String => runeCount(run) >= MIN_NAME_LETTERS })
}

public func normalizeExtractionResult(parsed: JsonObject, maxNameChars!: Int64 = MAX_EXTRACTED_NAME_CHARS):
    ?(Array<ExtractedPart>, Array<String>) {
    let entries = match (parsed.get("items")) {
        case Some(list: JsonArray) => jsonObjects(list)
        case _ => return None
    }
    let items = ArrayList<ExtractedPart>()
    for (entry in entries) {
        let partName = cleanName(jsonText(entry, "partName"))
        if (!isUsableName(partName, maxChars: maxNameChars) || (items |> any { item: ExtractedPart => lower(item.partName) == lower(partName) })) {
            continue
        }
        let question = cleanName(jsonText(entry, "question"))
        let confidence = if (jsonText(entry, "confidence") == "high" || question == "") { "high" } else { "low" }
        let options = jsonStrings(entry.get("options")) |> map { o: String => cleanName(o) } |> filter { o: String => o != "" } |>
            take(MAX_EXTRACTED_OPTIONS) |> collectArray
        let raw = cleanName(jsonText(entry, "raw"))
        let item = ExtractedPart(partName, if (raw == "") { partName } else { raw }, confidence,
            if (confidence == "low") { question } else { "" }, if (confidence == "low" && options.size >= 2) { options } else { [] })
        item.colloquial = jsonTruthy(entry.get("colloquial"))
        items.add(item)
        if (items.size >= MAX_QUEUED_PARTS) {
            break
        }
    }
    let mentions = jsonStrings(parsed.get("carMentions")) |> map { m: String => cleanName(m) } |> filter { m: String => m != "" } |>
        take(MAX_CAR_MENTIONS) |> collectArray
    (items.toArray(), mentions)
}

public class TaskModel {
    public TaskModel(let db: Db, let agent: ChatAgent, let model!: String = catalogMatchModel()) {}

    public func ask(namespace: String, prompt: String, maxTokens: Int64, accept!: String = "json", system!: String = "",
        jsonObject!: Bool = false): String {
        let messages = ArrayList<JsonObject>()
        if (system != "") {
            messages.add(jsonOf([("role", JsonString("system")), ("content", JsonString(system))]))
        }
        messages.add(jsonOf([("role", JsonString("user")), ("content", JsonString(prompt))]))
        let options = jsonOf([("model", JsonString(model)), ("temperature", JsonInt(0))])
        let tokenLimit: JsonValue = if (maxTokens > 0) { JsonInt(maxTokens) } else { JsonNull() }
        if (maxTokens > 0) {
            options.put("max_tokens", JsonInt(maxTokens))
        }
        let responseFormat: JsonValue = if (jsonObject) { jsonOf([("type", JsonString("json_object"))]) } else { JsonNull() }
        if (jsonObject) {
            options.put("response_format", responseFormat)
        }
        let cacheOn = (getVariable("LLM_RESPONSE_CACHE") ?? "on").toAsciiLower() != "off"
        let identity = jsonOf([("model", JsonString(model)),
            ("messages", JsonArray(messages |> map { m: JsonObject => (m as JsonValue).getOrThrow() } |> collectArrayList)),
            ("response_format", responseFormat), ("max_tokens", tokenLimit)])
        let key = "llm-cache:${namespace}:${sha256(identity.toString())}"
        if (cacheOn) {
            if (let Some(hit) <- readAiCache(db, key)) {
                return jsonText(hit, "content")
            }
        }
        let completion = agent.chat(messages, options)
        let choice = (jsonObjects(completion.get("choices")) |> first) ?? JsonObject()
        if (jsonText(choice, "finish_reason") == "length") {
            return ""
        }
        let content = jsonText(firstMessage(completion), "content")
        if (cacheOn && cacheableReply(content, accept)) {
            writeAiCache(db, key, jsonOf([("content", JsonString(content))]), ttlVariable: "LLM_RESPONSE_CACHE_TTL_SECONDS",
                defaultSeconds: DEFAULT_LLM_CACHE_SECONDS)
        }
        content
    }
}

func cacheableReply(content: String, accept: String): Bool {
    if (content.trimAscii() == "") {
        return false
    }
    accept == "text" || (try { extractJson(content); true } catch (_: AiError) { false })
}

public func extractPartList(text: String, task: ?TaskModel): PartExtraction {
    let rawText = text.trimAscii()
    let degraded = { reason: String =>
        let (parts, _) = parsePartList(rawText)
        PartExtraction(parts |> map { p: String => ExtractedPart(p, p, "high", "", []) } |> collectArray, [], "regex", reason)
    }
    if (rawText == "") {
        return degraded("empty")
    }
    let model = task ?? return degraded("no_llm")
    let reply = try {
        model.ask("user-question", partExtractionPrompt(rawText), EXTRACTION_MAX_TOKENS)
    } catch (e: AiError) {
        println("[PartExtract] model call failed (${e.code})")
        return degraded("call_failed")
    }
    let parsed = try { extractJson(reply) } catch (_: AiError) {
        println("[PartExtract] reply was not usable JSON")
        return degraded("parse_failed")
    }
    let (items, mentions) = normalizeExtractionResult(parsed) ?? return degraded("malformed")
    PartExtraction(items, mentions, "llm", if (items.isEmpty()) { "no_parts" } else { "ok" })
}

public func refinePartName(partName: String, task: ?TaskModel): (String, Bool) {
    let original = partName.trimAscii()
    if (original == "" || !looksNoisy(original) || task.isNone()) {
        return (original, false)
    }
    let result = extractPartList(original, task)
    if (result.source != "llm" || result.items.isEmpty()) {
        return (original, false)
    }
    (result.items[0].partName, result.items[0].partName != original)
}

func usableProfessionalName(value: String): String {
    var name = cleanName(value).replace("```text", "").replace("```json", "").replace("```", "").trimAscii()
    if (let Some(m) <- PROFESSIONAL_LABEL.find(lower(name))) {
        name = name[m.matchPosition().end..].trimAscii()
    }
    let folded = lower(name)
    if (!isUsableName(name, maxChars: MAX_PROFESSIONAL_NAME_CHARS) || TRUCK_TERMS.find(folded).isSome() ||
        ALTERNATIVES.find(folded).isSome() || SECOND_SENTENCE.find(folded).isSome()) {
        return ""
    }
    name
}

public func professionalizePartName(partName: String, task: ?TaskModel): (String, Bool) {
    let original = cleanName(partName)
    let model = task ?? return (original, false)
    if (original == "" || !isUsableName(original)) {
        return (original, false)
    }
    let reply = try {
        model.ask("part-name", professionalPartNamePrompt(original), PROFESSIONALIZE_MAX_TOKENS, accept: "text")
    } catch (e: AiError) {
        println("[PartExtract] professional-name call failed (${e.code})")
        return (original, false)
    }
    let text = reply.trimAscii()
    let named = if (text.startsWith("{")) {
        try {
            let parsed = JsonValue.fromStr(text).asObject()
            ([jsonText(parsed, "partName"), jsonText(parsed, "name"), jsonText(parsed, "result")] |>
                filter { v: String => v != "" } |> first) ?? text
        } catch (_: Exception) {
            text
        }
    } else {
        text
    }
    let candidate = usableProfessionalName(named)
    if (candidate == "" || (namesKnownPart(original) && !namesKnownPart(candidate))) {
        (original, false)
    } else {
        (candidate, candidate != original)
    }
}

public class SearchPartName {
    public var partName = ""
    public var source = ""
    public var rejected = false
    public var vin = ""
    public var gatedName = ""
}

public func resolveSearchPartName(db: Db, modelPartName: String, imagePartName: String, suppliedPartName: String,
    rawSearchQuery: String, userText: String, modelVin: String, task: ?TaskModel, nameCheck: ?GenAI,
    activeQueueItem!: Bool = false, pickName!: (Array<String>) -> ?String = { names: Array<String> => jevPickPartName(names) }):
    SearchPartName {
    let result = SearchPartName()
    let turnText = stripVinTokens(userText)
    let (resolved, source) = resolvePartQuery(modelPartName, imagePartName, suppliedPartName, rawSearchQuery, turnText)
    result.partName = resolved
    result.source = source
    if (resolved != "") {
        if (checkPartNameShape(resolved) != "") {
            result.rejected = true
        } else if (!looksLikeArticle(resolved)) {
            if (let Some(client) <- nameCheck) {
                let verdict = verifyPartNameOnWeb(db, resolved, client)
                if (verdict.verdict == "not_part") {
                    result.rejected = true
                } else if (verdict.canonicalName != "") {
                    result.partName = verdict.canonicalName
                }
            }
        }
        if (result.rejected) {
            result.partName = ""
        }
    }
    result.gatedName = result.partName
    result.vin = if (isPlaceholderPartName(modelVin)) { "" } else { modelVin.trimAscii() }
    if (result.vin == "") {
        result.vin = extractVin(userText) ?? ""
    }
    if (result.partName != "") {
        if (let Some(embedded) <- extractVin(result.partName)) {
            if (result.vin == "") {
                result.vin = embedded
            }
            result.partName = stripVinTokens(result.partName)
        }
    }
    if (result.partName != "") {
        result.partName = normalizePartTerms(result.partName)
    }
    if (result.partName != "" && !activeQueueItem) {
        result.partName = refinePartName(result.partName, task)[0]
    }
    if (result.partName != "") {
        let (professional, _) = professionalizePartName(result.partName, task)
        if (professional != result.partName) {
            result.partName = pickName([result.partName, professional]) ?? professional
        }
    }
    result
}

func professionalPartNamePrompt(partName: String): String {
    "\"${cleanName(partName)}\" найди максимально профисиональное наименование этой детали по данному в начале названию " +
        "не использую терминологию для грузовых авто, если названий много выведи вариант по твоему самый точный.\n\n" +
        "Верни только одно максимально точное наименование детали для легкового автомобиля на русском языке, без кавычек, " +
        "пояснений, бренда, артикула, VIN и номера варианта. Не добавляй грузовую терминологию."
}

func partExtractionPrompt(rawText: String): String {
    """
Ты — приёмщик в магазине автозапчастей. Клиент написал сообщение. Твоя задача — точно понять, какие детали он хочет купить.

СООБЩЕНИЕ КЛИЕНТА:
\"\"\"
${rawText}
\"\"\"

Верни СТРОГО JSON, без markdown и без ```:
{"items":[{"partName":"","raw":"","confidence":"high","question":"","options":[]}],"carMentions":[],"notes":""}

ПРАВИЛА:

1. Один элемент items = одна деталь, которую клиент хочет купить. Сохраняй порядок, в котором клиент их назвал.

2. "partName" — каноническое название детали на русском: существительное-деталь + уточнения положения. Ничего лишнего.
   - Убирай: приветствия, "у вас есть", "мне нужна", "тоже нужна", "давайте", "подскажите".
   - Убирай частицы: "сама", "сам", "само", "ещё", "тоже", "также".
   - Убирай марку/модель/год машины и VIN — машина уже известна, она НЕ часть названия.
   - Убирай количество ("2 шт", "пара") — оно не часть названия.
   - НЕ переводи название на другой язык и не заменяй его синонимом. Клиент сказал "сальник привода" — так и оставь.

3. НАСЛЕДОВАНИЕ УТОЧНЕНИЙ (самое важное правило).
   Если клиент назвал положение один раз для группы деталей, оно относится ко всем деталям этой группы.
   Пример: "передняя правая втулка стабилизатора и сама стойка стабилизатора"
     -> items[0].partName = "передняя правая втулка стабилизатора"
     -> items[1].partName = "передняя правая стойка стабилизатора"   ← "передняя правая" унаследовано
   Пример: "передние колодки и диски" -> "передние тормозные колодки", "передние тормозные диски".
   Уточнение может стоять и ПОСЛЕ списка — оно всё равно относится ко всем деталям:
   Пример: "стойки стабилизатора, втулки стабилизатора, колодки и амортизаторы, всё переднее"
     -> "передние стойки стабилизатора", "передние втулки стабилизатора", "передние тормозные колодки", "передние амортизаторы"
   Пример: "колодки и диски все передние" / "колодки и диски спереди" / "колодки и диски на перед" -> обе детали передние.
   Пример: "колодки и барабаны, всё заднее" / "сзади" / "на зад" -> обе детали задние.
   Пример: "стойка стабилизатора и рычаг, оба левые" / "слева" -> обе детали левые; так же "правые" / "справа".
   Слово рядом с машиной ("…все переднее на elantra 2018") — это уточнение к деталям, а не часть машины: убирай машину, но уточнение сохраняй.
   Если клиент уже назвал положение для всего списка, НЕ спрашивай про положение ни одной детали из этого списка.
   Наследуй только когда это явно одна перечисляемая группа. Если клиент начал новое предложение про другой узел — не наследуй.

4. "confidence":
   - "high" — название полное и однозначно ищется в каталоге.
   - "low" — ты НЕ уверен, что именно нужно клиенту: название неполное, деталь не названа прямо, или непонятно про какой узел речь.
   Никогда не ставь "high", чтобы просто не задавать вопрос. Лучше уточнить, чем заказать не то.
   Но не спрашивай о том, что клиент уже сам уточнил своей формулировкой: "втулка на стойку"
   однозначно называет втулку стойки стабилизатора (а не втулку самого стабилизатора) — это
   "high", без question и без options. Не задавай вопрос про то различие, которое клиент уже
   сделал своими словами.

5. "question" и "options" — заполняй ТОЛЬКО при confidence "low".
   "question" — один короткий вопрос клиенту по-русски, который снимет неоднозначность.
   Пример: "Уточните, пожалуйста: стойка стабилизатора нужна передняя или задняя?"
   "options" — 2-4 конкретных варианта, между которыми выбирает "question". Каждый вариант —
   полное, отдельно ищущееся название детали, а не голое уточнение.
   Пример: question="Уточните, пожалуйста: нужна втулка стойки стабилизатора или втулка
   стабилизатора?", options=["втулка стойки стабилизатора", "втулка стабилизатора"].
   При confidence "high" — "question" пустая строка, "options" пустой массив.

6. "raw" — фрагмент исходного сообщения, из которого получен этот элемент. Дословно.

7. "carMentions" — марка/модель/год/VIN, если клиент их упомянул. Просто списком строк.

8. Если клиент не просит ни одной детали (приветствие, вопрос про адрес, "спасибо") — верни "items": [].

9. Не придумывай детали, которых клиент не называл. Максимум ${MAX_QUEUED_PARTS} элементов.
"""
}
