package carmax_server.parts

import std.collection.*
import std.sort.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.util.*

const MAX_PHRASES = 8
public const MAX_SYNONYMS_PER_PHRASE = 12
const MAX_TERM_CHARS = 160
const MODIFIER_WINDOW = 3
const MIN_STEM_MATCH = 4
const MIN_SCORED_WORD_CHARS = 3
const LEXICAL_COVERAGE_WEIGHT = 0.9
const COVERAGE_SHARE = 0.75
const PRECISION_SHARE = 0.25
const ROOT_MATCH_SCORE = 0.7
const ROOT_WORD_BONUS = 0.2
const FAMILY_BONUS = 0.3
const FASTENER_BONUS = 0.4
const DIRECTION_BONUS = 0.3
const DEFAULT_GROUP_LIMIT = 5
const DEFAULT_MINIMUM_SCORE = 0.5

let VALID_SCOPES = ["assembly", "component", "component_position", "system"]
let FEMININE_HEADS = ["втулка", "пружина", "опора", "прокладка", "гайка", "колодка", "подушка", "граната", "ступица", "фара"]
let MODIFIER_PREFIXES = ["зажиган", "охлажден", "сцеплен", "топливн", "масл", "воздушн", "салон", "тормозн", "рулев",
    "выхлопн", "впускн", "выпускн", "верхн", "нижн", "наружн", "внутренн"]
let MODIFIER_WORDS = ["в", "на", "для", "и", "с", "из"]
let MOUNT_HEAD_STEMS = ["опор", "подушк", "крепл", "кронштейн"]
let MOUNT_CONTEXT_STEMS = ["двигател", "мотор", "двс", "кпп", "коробк", "трансмисс"]
let MOUNT_ROOTS = ["двигател", "мотор", "двс", "кпп", "коробк", "подушк"]
let FASTENER_STEMS = ["болт", "гайк", "шпильк"]
let FASTENER_GROUP_STEMS = ["крепл", "болт", "гайк"]
const ARM_BUSHING_ROOT = "рычаг"
const STABILIZER_BUSHING_ROOT = "стабил"

struct HeadEntry {
    HeadEntry(let head: String, let scope: String, let prefixes: Array<String>, let words!: Array<String> = []) {}

    func matches(token: String): Bool {
        words.contains(token) || (prefixes |> any { prefix: String => token.startsWith(prefix) })
    }
}

let HEADS: Array<HeadEntry> = [
    HeadEntry("сайлентблок", "component_position", ["сайлентблок"]),
    HeadEntry("втулка", "component_position", ["втул"]),
    HeadEntry("рычаг", "assembly", ["рычаг"]),
    HeadEntry("стабилизатор", "assembly", ["стабилизатор"]),
    HeadEntry("стойка", "component", ["стойк"]),
    HeadEntry("амортизатор", "assembly", ["амортизатор"]),
    HeadEntry("пружина", "component", ["пружин"]),
    HeadEntry("подшипник", "component", ["подшипник"]),
    HeadEntry("опора", "component", ["опор"]),
    HeadEntry("пыльник", "component", ["пыльник"]),
    HeadEntry("отбойник", "component", ["отбойник"]),
    HeadEntry("прокладка", "component", ["проклад"]),
    HeadEntry("сальник", "component", ["сальник"]),
    HeadEntry("фильтр", "component", ["фильтр"]),
    HeadEntry("колодка", "component", ["колод"]),
    HeadEntry("диск", "component", ["диск"]),
    HeadEntry("болт", "component", ["болт"]),
    HeadEntry("гайка", "component", ["гайк"]),
    HeadEntry("свеча", "component", ["свеч"]),
    HeadEntry("радиатор", "component", ["радиатор"]),
    HeadEntry("генератор", "component", ["генератор"]),
    HeadEntry("стартер", "component", ["стартер"]),
    HeadEntry("насос", "component", ["насос"]),
    HeadEntry("ремень", "component", ["ремень", "ремн"]),
    HeadEntry("шланг", "component", ["шланг"]),
    HeadEntry("патрубок", "component", ["патрубок"]),
    HeadEntry("датчик", "component", ["датчик"]),
    HeadEntry("катушка", "component", ["катушк"]),
    HeadEntry("термостат", "component", ["термостат"]),
    HeadEntry("аккумулятор", "component", ["аккумулятор"]),
    HeadEntry("суппорт", "component", ["суппорт"]),
    HeadEntry("барабан", "component", ["барабан"]),
    HeadEntry("цилиндр", "component", ["цилиндр"]),
    HeadEntry("форсунка", "component", ["форсунк"]),
    HeadEntry("свечной", "component", ["свечн"]),
    HeadEntry("трос", "component", ["трос"]),
    HeadEntry("щетка", "component", ["щетк"]),
    HeadEntry("фара", "component", [], words: ["фар", "фара", "фары", "фару", "фаре"]),
    HeadEntry("бампер", "component", ["бампер"]),
    HeadEntry("крыло", "component", ["крыл"]),
    HeadEntry("капот", "component", ["капот"]),
    HeadEntry("зеркало", "component", ["зеркал"]),
    HeadEntry("стекло", "component", ["стекл"]),
    HeadEntry("решетка", "component", ["решетк"]),
    HeadEntry("глушитель", "component", ["глушител"]),
    HeadEntry("турбина", "component", ["турбин"]),
    HeadEntry("сцепление", "assembly", ["сцеплен"]),
    HeadEntry("ступица", "component", ["ступиц"]),
    HeadEntry("шрус", "component", ["шрус"]),
    HeadEntry("подушка", "component", ["подушк"]),
    HeadEntry("крепление", "component", ["креплен"]),
    HeadEntry("кронштейн", "component", ["кронштейн"]),
    HeadEntry("наконечник", "component", ["наконечник"]),
    HeadEntry("граната", "component", ["гранат"]),
    HeadEntry("гидрокомпенсатор", "component", ["гидрокомпенсатор", "гидрик"])
]

let COMPONENT_ROOTS: Array<(String, Array<String>)> = [
    ("сайлентблок", ["втулк", "подвеск", "шарнир"]),
    ("втулк", ["втулк", "подвеск"]),
    ("стойк", ["стойк", "стабил", "амортизатор"]),
    ("стабил", ["стойк", "стабил", "втулк"]),
    ("прокладк", ["прокладк", "крышк", "головк", "гбц"]),
    ("сальник", ["сальник", "коленвал", "распредвал"]),
    ("колодк", ["колодк", "тормоз"]),
    ("отбойник", ["отбойник", "амортизатор", "пружин"]),
    ("опора", ["опора", "амортизатор", "стойк"]),
    ("пыльник", ["пыльник", "амортизатор", "шрус"]),
    ("болт", ["болт", "крепл", "гбц", "головк"]),
    ("гайк", ["гайк", "крепл"]),
    ("шпильк", ["шпильк", "крепл"]),
    ("фильтр", ["фильтр", "масл", "воздушн"]),
    ("амортизатор", ["амортизатор", "стойк", "пружин"]),
    ("пружин", ["пружин", "амортизатор"]),
    ("рычаг", ["рычаг", "подвеск", "стабил"]),
    ("подушк", ["подушк"])
]

struct SealFamily {
    SealFamily(let context: Array<String>, let roots: Array<String>) {}
}

let SEAL_FAMILIES = [
    SealFamily(["привод", "полуос", "шрус", "гранат"], ["привод", "полуос", "шрус"]),
    SealFamily(["коленвал", "коленчат"], ["коленвал", "коленчат"]),
    SealFamily(["распредвал", "распределительн"], ["распредвал", "распределительн"]),
    SealFamily(["дифференциал", "редуктор", "хвостовик"], ["дифференциал", "редуктор", "хвостовик"]),
    SealFamily(["ступиц"], ["ступиц"]),
    SealFamily(["клапан", "маслосъемн"], ["клапан", "маслосъемн"]),
    SealFamily(["кпп", "коробк", "трансмисс"], ["кпп", "коробк", "трансмисс"])
]

public class SearchPhrase {
    public SearchPhrase(public let text: String, public let head: String, public let scope: String,
        public let synonyms!: Array<String> = []) {}

    func json(): JsonObject {
        jsonObjectOf([("text", JsonString(text)), ("head", JsonString(head)), ("scope", JsonString(scope)),
            ("synonyms", JsonArray(synonyms |> map { s: String => (JsonString(s) as JsonValue).getOrThrow() } |> collectArrayList))])
    }
}

public class SearchConstraints {
    public var vehicleAxle = ""
    public var componentPosition = ""
    public var vehicleSide = ""

    func json(): JsonObject {
        let fields = ArrayList<(String, JsonValue)>()
        for ((key, value) in [("vehicleAxle", vehicleAxle), ("vehicleSide", vehicleSide), ("componentPosition", componentPosition)]
            where value != "") {
            fields.add((key, JsonString(value)))
        }
        jsonObjectOf(fields.toArray())
    }
}

public class SearchIntent {
    public SearchIntent(public let originalQuery: String, public let phrases: Array<SearchPhrase>,
        public let constraints: SearchConstraints) {}

    public func json(): JsonObject {
        jsonObjectOf([("originalQuery", JsonString(originalQuery)),
            ("phrases", JsonArray(phrases |> map { p: SearchPhrase => (p.json() as JsonValue).getOrThrow() } |> collectArrayList)),
            ("constraints", constraints.json())])
    }
}

struct HeadMatch {
    HeadMatch(let entry: HeadEntry, let direction: String, let side: String) {}
}

func headAt(token: String): ?HeadEntry {
    HEADS |> filter { entry: HeadEntry => entry.matches(token) } |> first
}

func directionOf(token: String): String {
    if ((token.startsWith("перед") && !token.startsWith("передач")) || token.startsWith("спереди")) {
        "front"
    } else if (token.startsWith("зад") || token.startsWith("тыл") || token.startsWith("сзади")) {
        "rear"
    } else {
        ""
    }
}

func sideOf(token: String): String {
    if (token.startsWith("лев") || token.startsWith("слева")) {
        "left"
    } else if (token.startsWith("прав") || token.startsWith("справа")) {
        "right"
    } else {
        ""
    }
}

func isModifierToken(token: String): Bool {
    MODIFIER_WORDS.contains(token) || (MODIFIER_PREFIXES |> any { prefix: String =>
        token.startsWith(prefix) && (token[prefix.size..].toRuneArray() |> all { r: Rune => r.isLetter() })
    })
}

func runeCount(text: String): Int64 {
    text.toRuneArray().size
}

func fallbackHead(tokens: Array<String>): ?String {
    tokens |> filter { token: String =>
        runeCount(token) > 2 && !isModifierToken(token) && directionOf(token) == "" && sideOf(token) == ""
    } |> first
}

public func wordsShareStem(left: String, right: String): Bool {
    if (left == "" || right == "") {
        return false
    }
    if (left == right) {
        return true
    }
    let a = left.toRuneArray()
    let b = right.toRuneArray()
    let limit = min(a.size, b.size)
    var shared = 0
    while (shared < limit && a[shared] == b[shared]) {
        shared++
    }
    shared >= min(MIN_STEM_MATCH, limit) && shared >= MIN_STEM_MATCH
}

func adjectiveFor(head: String, direction: String): String {
    let feminine = FEMININE_HEADS.contains(head)
    match (direction) {
        case "front" => if (feminine) { "передняя" } else { "передний" }
        case "rear" => if (feminine) { "задняя" } else { "задний" }
        case _ => ""
    }
}

func scopedPhraseText(found: HeadMatch): String {
    let words = ArrayList<String>()
    match (found.side) {
        case "left" => words.add("левый")
        case "right" => words.add("правый")
        case _ => ()
    }
    if (found.direction != "") {
        words.add(adjectiveFor(found.entry.head, found.direction))
    }
    words.add(found.entry.head)
    String.join(words.toArray(), delimiter: " ")
}

func scanModifiers(tokens: Array<String>, index: Int64): (String, String) {
    let nearby = ArrayList<String>()
    var i = index - 1
    while (i >= 0 && index - i <= MODIFIER_WINDOW && headAt(tokens[i]).isNone()) {
        nearby.add(tokens[i])
        i--
    }
    i = index + 1
    while (i < tokens.size && i - index <= MODIFIER_WINDOW && headAt(tokens[i]).isNone()) {
        nearby.add(tokens[i])
        i++
    }
    let direction = (nearby |> map { t: String => directionOf(t) } |> filter { d: String => d != "" } |> first) ?? ""
    let side = (nearby |> map { t: String => sideOf(t) } |> filter { d: String => d != "" } |> first) ?? ""
    (direction, side)
}

func splitDeterministically(originalQuery: String): SearchIntent {
    let normalized = normalizeSearchTerm(originalQuery)
    let tokens = normalized.split(" ", removeEmpty: true)
    let matches = ArrayList<HeadMatch>()
    for (index in 0..tokens.size) {
        if (let Some(entry) <- headAt(tokens[index])) {
            let (direction, side) = scanModifiers(tokens, index)
            matches.add(HeadMatch(entry, direction, side))
        }
    }
    let assemblies = matches |> filter { m: HeadMatch => m.entry.scope == "assembly" } |> collectArray
    let components = matches |> filter { m: HeadMatch => m.entry.scope != "assembly" } |> collectArray
    let constraints = SearchConstraints()
    let assemblyDirection = firstDirection(assemblies)
    let componentDirection = firstDirection(components)
    if (assemblyDirection != "") {
        constraints.vehicleAxle = assemblyDirection
        if (componentDirection != "" && componentDirection != assemblyDirection) {
            constraints.componentPosition = componentDirection
        }
    } else if (componentDirection != "") {
        constraints.vehicleAxle = componentDirection
    }
    let querySides = HashSet<String>(tokens |> map { t: String => sideOf(t) } |> filter { s: String => s != "" } |> collectArray)
    if (querySides.size > 1) {
        constraints.vehicleSide = "both"
    } else if (let Some(scoped) <- (matches |> filter { m: HeadMatch => m.side != "" } |> first)) {
        constraints.vehicleSide = scoped.side
    }
    let phrases = ArrayList<SearchPhrase>()
    let seen = HashSet<String>()
    let addPhrase = { found: HeadMatch, generic: Bool =>
        let text = if (generic) { found.entry.head } else { scopedPhraseText(found) }
        if (text != "" && seen.add("${found.entry.scope}\u{0}${text}")) {
            phrases.add(SearchPhrase(text, found.entry.head, found.entry.scope))
        }
    }
    for (found in assemblies) {
        addPhrase(found, false)
        if (found.direction != "" || found.side != "") {
            addPhrase(found, true)
        }
    }
    for (found in components) {
        addPhrase(found, false)
    }
    if (phrases.isEmpty() && normalized != "") {
        phrases.add(SearchPhrase(normalized, fallbackHead(tokens) ?? normalized, "component"))
    }
    SearchIntent(originalQuery.trimAscii(), phrases.toArray(), constraints)
}

func firstDirection(matches: Array<HeadMatch>): String {
    (matches |> filter { m: HeadMatch => m.direction != "" } |> first)?.direction ?? ""
}

func detectAssemblyFamily(phrases: Array<SearchPhrase>): String {
    for (phrase in phrases where phrase.scope == "assembly") {
        match (phrase.head) {
            case "рычаг" => return "arm"
            case "стабилизатор" => return "stabilizer"
            case _ => ()
        }
    }
    ""
}

func synonymsForPhrase(phrase: SearchPhrase, assemblyFamily: String): Array<String> {
    let text = normalizeSearchTerm(phrase.text)
    let head = normalizeSearchTerm(phrase.head)
    let direction = if (phrase.scope == "assembly" || phrase.scope == "component_position") {
        (text.split(" ", removeEmpty: true) |> map { t: String => directionOf(t) } |> filter { d: String => d != "" } |> first) ?? ""
    } else {
        ""
    }
    let masculine = adjectiveFor("", direction)
    let feminine = adjectiveFor("втулка", direction)
    let genitive = match (direction) {
        case "front" => "передней"
        case "rear" => "задней"
        case _ => ""
    }
    let synonyms = ArrayList<String>([text])
    if (head == "рычаг") {
        if (direction != "") {
            synonyms.add(all: ["${masculine} рычаг", "рычаг ${genitive} подвески"])
        } else {
            synonyms.add(all: ["рычаг", "контрольный рычаг"])
        }
    } else if (head == "сайлентблок" || head == "втулка") {
        if (direction != "") {
            synonyms.add("${masculine} сайлентблок")
            if (assemblyFamily == "arm") {
                synonyms.add(all: ["${feminine} втулка рычага", "${masculine} резинометаллический шарнир"])
            } else if (assemblyFamily == "stabilizer") {
                synonyms.add("${feminine} втулка стабилизатора")
            }
        } else {
            synonyms.add(all: [head, "сайлентблок"])
            if (assemblyFamily == "arm") {
                synonyms.add(all: ["втулка рычага", "резинометаллический шарнир"])
            } else if (assemblyFamily == "stabilizer") {
                synonyms.add("втулка стабилизатора")
            }
        }
    } else if (head == "стойка" && text.contains("стабилизатор")) {
        synonyms.add(all: ["стойка стабилизатора", "тяга стабилизатора"])
    } else if (head == "прокладка") {
        synonyms.add(all: ["прокладка", "уплотнение"])
    } else if (head == "пыльник") {
        synonyms.add(all: ["пыльник", "защитный чехол"])
    } else if (head == "отбойник") {
        synonyms.add(all: ["отбойник", "буфер хода сжатия"])
    } else if (head != "") {
        synonyms.add(head)
    }
    takeTerms(dedupeTerms(synonyms.toArray()), MAX_SYNONYMS_PER_PHRASE)
}

func takeTerms(terms: Array<String>, limit: Int64): Array<String> {
    terms[..min(terms.size, limit)]
}

func dedupeTerms(values: Array<String>): Array<String> {
    let seen = HashSet<String>()
    let result = ArrayList<String>()
    for (value in values) {
        let normalized = normalizeSearchTerm(value)
        if (normalized != "" && runeCount(normalized) <= MAX_TERM_CHARS && seen.add(normalized)) {
            result.add(normalized)
        }
    }
    result.toArray()
}

func parseJsonDocument(raw: String): ?JsonValue {
    var cleaned = raw.trimAscii()
    if (cleaned == "") {
        return None
    }
    for (fence in ["```json", "```JSON", "```"] where cleaned.startsWith(fence)) {
        cleaned = cleaned[fence.size..].trimAscii()
        break
    }
    if (cleaned.endsWith("```")) {
        cleaned = cleaned[..cleaned.size - 3].trimAscii()
    }
    try {
        JsonValue.fromStr(cleaned)
    } catch (_: Exception) {
        None
    }
}

func phraseSource(parsed: ?JsonValue): ?JsonArray {
    match (parsed) {
        case Some(list: JsonArray) => list
        case Some(object: JsonObject) => match (object.get("phrases")) {
            case Some(list: JsonArray) => list
            case _ => None
        }
        case _ => None
    }
}

public func parseSplitStageOutput(raw: String): ?Array<SearchPhrase> {
    let source = phraseSource(parseJsonDocument(raw)) ?? return None
    let phrases = ArrayList<SearchPhrase>()
    for (entry in jsonObjects(source)) {
        let text = normalizeSearchTerm(jsonScalar(entry.get("text")))
        let head = normalizeSearchTerm(jsonScalar(entry.get("head")))
        let scope = jsonScalar(entry.get("scope"))
        if (text != "" && head != "" && VALID_SCOPES.contains(scope) && phrases.size < MAX_PHRASES) {
            phrases.add(SearchPhrase(text, head, scope))
        }
    }
    if (phrases.isEmpty()) { None } else { phrases.toArray() }
}

public func parseSplitStageConstraints(raw: String): ?SearchConstraints {
    let source = match (parseJsonDocument(raw)) {
        case Some(object: JsonObject) => match (object.get("constraints")) {
            case Some(found: JsonObject) => found
            case _ => return None
        }
        case _ => return None
    }
    let result = SearchConstraints()
    let axle = jsonText(source, "vehicleAxle")
    let position = jsonText(source, "componentPosition")
    let side = jsonText(source, "vehicleSide")
    if (axle == "front" || axle == "rear") {
        result.vehicleAxle = axle
    }
    if (position == "front" || position == "rear") {
        result.componentPosition = position
    }
    if (side == "left" || side == "right" || side == "both") {
        result.vehicleSide = side
    }
    if (result.vehicleAxle == "" && result.componentPosition == "" && result.vehicleSide == "") { None } else { result }
}

public func parseExpansionStageOutput(raw: String): ?HashMap<String, Array<String>> {
    let source = phraseSource(parseJsonDocument(raw)) ?? return None
    let byPhrase = HashMap<String, Array<String>>()
    for (entry in jsonObjects(source)) {
        let text = normalizeSearchTerm(jsonScalar(entry.get("text")))
        let synonyms = match (entry.get("synonyms")) {
            case Some(list: JsonArray) => list
            case _ => continue
        }
        if (text == "") {
            continue
        }
        let values = ArrayList<String>([text])
        for (index in 0..synonyms.size()) {
            values.add(jsonScalar(synonyms[index]))
        }
        byPhrase[text] = takeTerms(dedupeTerms(values.toArray()), MAX_SYNONYMS_PER_PHRASE)
    }
    if (byPhrase.isEmpty()) { None } else { byPhrase }
}

func mergePhrases(base: Array<SearchPhrase>, model: Array<SearchPhrase>): Array<SearchPhrase> {
    let result = ArrayList<SearchPhrase>()
    let seen = HashSet<String>()
    for (phrase in base.concat(model) where result.size < MAX_PHRASES) {
        if (seen.add("${phrase.scope}\u{0}${normalizeSearchTerm(phrase.text)}")) {
            result.add(SearchPhrase(phrase.text, phrase.head, phrase.scope))
        }
    }
    result.toArray()
}

func splitStagePrompt(originalQuery: String): String {
    "Split the Russian automotive part request into modifier-scoped phrases. Keep axle modifiers attached to assemblies and nested " +
        "position modifiers attached to components. Also report the vehicle-level qualifiers the customer stated, omitting any key they " +
        "did not state. Return JSON only: {\"phrases\":[{\"text\":\"...\",\"head\":\"...\",\"scope\":\"assembly|component|component_position|system\"}]," +
        "\"constraints\":{\"vehicleAxle\":\"front|rear\",\"vehicleSide\":\"left|right|both\",\"componentPosition\":\"front|rear\"}}. " +
        "Use vehicleSide \"both\" when the customer named both sides (\"правая и левая\", \"обе стороны\", \"с двух сторон\") -- never pick one of them. " +
        "REQUEST: ${originalQuery}"
}

func expansionStagePrompt(phrases: Array<SearchPhrase>, constraints: SearchConstraints): String {
    let input = jsonObjectOf([
        ("phrases", JsonArray(phrases |> map { p: SearchPhrase => (p.json() as JsonValue).getOrThrow() } |> collectArrayList)),
        ("constraints", constraints.json())])
    "Expand every phrase with Russian automotive synonyms and morphological variants. Do not move modifiers between scopes. " +
        "Return JSON only: {\"phrases\":[{\"text\":\"...\",\"synonyms\":[\"...\"]}]}. INPUT: ${input.toString()}"
}

public func buildSearchIntent(originalQuery: String, stage!: ?(String) -> String = None): SearchIntent {
    let fallback = splitDeterministically(originalQuery)
    var modelPhrases: Array<SearchPhrase> = []
    let constraints = SearchConstraints()
    if (let Some(ask) <- stage) {
        try {
            let raw = ask(splitStagePrompt(fallback.originalQuery))
            modelPhrases = parseSplitStageOutput(raw) ?? []
            if (let Some(model) <- parseSplitStageConstraints(raw)) {
                constraints.vehicleAxle = model.vehicleAxle
                constraints.componentPosition = model.componentPosition
                constraints.vehicleSide = model.vehicleSide
            }
        } catch (_: Exception) {
            modelPhrases = []
        }
    }
    if (fallback.constraints.vehicleAxle != "") {
        constraints.vehicleAxle = fallback.constraints.vehicleAxle
    }
    if (fallback.constraints.componentPosition != "") {
        constraints.componentPosition = fallback.constraints.componentPosition
    }
    if (fallback.constraints.vehicleSide != "") {
        constraints.vehicleSide = fallback.constraints.vehicleSide
    }
    let phrases = mergePhrases(fallback.phrases, modelPhrases)
    let assemblyFamily = detectAssemblyFamily(phrases)
    let expanded = expandWithModel(stage, phrases, constraints)
    let withSynonyms = phrases |> map { phrase: SearchPhrase =>
        let terms = [phrase.text].concat(synonymsForPhrase(phrase, assemblyFamily))
            .concat(expanded.get(normalizeSearchTerm(phrase.text)) ?? [])
        SearchPhrase(phrase.text, phrase.head, phrase.scope, synonyms: takeTerms(dedupeTerms(terms), MAX_SYNONYMS_PER_PHRASE))
    } |> collectArray
    SearchIntent(fallback.originalQuery, withSynonyms, constraints)
}

func expandWithModel(stage: ?(String) -> String, phrases: Array<SearchPhrase>, constraints: SearchConstraints):
    HashMap<String, Array<String>> {
    let none = HashMap<String, Array<String>>()
    let ask = stage ?? return none
    try {
        parseExpansionStageOutput(ask(expansionStagePrompt(phrases, constraints))) ?? none
    } catch (_: Exception) {
        none
    }
}

public func hasRecognizedHead(intent: SearchIntent): Bool {
    intent.phrases |> any { phrase: SearchPhrase => headAt(normalizeSearchTerm(phrase.head)).isSome() }
}

public func namesKnownPart(partName: String): Bool {
    hasRecognizedHead(buildSearchIntent(partName))
}

public func searchTerms(intent: SearchIntent): Array<String> {
    let values = ArrayList<String>([intent.originalQuery])
    for (phrase in intent.phrases) {
        values.add(phrase.text)
        values.add(all: phrase.synonyms)
    }
    dedupeTerms(values.toArray())
}

func isMountQuery(terms: Array<String>): Bool {
    (terms |> any { term: String => mentionsAny(term, MOUNT_HEAD_STEMS) }) &&
        (terms |> any { term: String => mentionsAny(term, MOUNT_CONTEXT_STEMS) || namesPowerUnit(term) })
}

func namesPowerUnit(term: String): Bool {
    let words = term.split(" ", removeEmpty: true)
    for (i in 0..words.size - 1) {
        if (words[i].contains("силов") && words[i + 1].startsWith("агрегат")) {
            return true
        }
    }
    false
}

func startsWord(name: String, root: String): Bool {
    name.startsWith(root) || name.contains(" ${root}")
}

func componentRootsFor(terms: Array<String>, assemblyFamily: String, sealFamilies: Array<SealFamily>): Array<(String, Array<String>)> {
    let mount = isMountQuery(terms)
    COMPONENT_ROOTS |> map { entry: (String, Array<String>) =>
        let (colloquial, roots) = entry
        let adjusted = match (colloquial) {
            case "сайлентблок" | "втулк" => bushingRootsFor(roots, assemblyFamily)
            case "опора" | "подушк" where mount => MOUNT_ROOTS
            case "сальник" where !sealFamilies.isEmpty() => sealRootsFor(sealFamilies)
            case _ => roots
        }
        (colloquial, adjusted)
    } |> collectArray
}

func sealRootsFor(families: Array<SealFamily>): Array<String> {
    let roots = ArrayList<String>(["сальник"])
    for (family in families) {
        roots.add(all: family.roots)
    }
    roots.toArray()
}

func bushingRootsFor(base: Array<String>, assemblyFamily: String): Array<String> {
    match (assemblyFamily) {
        case "stabilizer" => base.concat([STABILIZER_BUSHING_ROOT])
        case "arm" => base.concat([ARM_BUSHING_ROOT])
        case _ => base.concat([ARM_BUSHING_ROOT, STABILIZER_BUSHING_ROOT])
    }
}

func longWords(text: String): Array<String> {
    text.split(" ", removeEmpty: true) |> filter { w: String => runeCount(w) >= MIN_SCORED_WORD_CHARS } |> collectArray
}

public func scoreGroupName(intent: SearchIntent, groupName: String): Float64 {
    let terms = searchTerms(intent)
    let name = normalizeSearchTerm(groupName)
    if (name == "") {
        return 0.0
    }
    let assemblyFamily = detectAssemblyFamily(intent.phrases)
    let sealFamilies = SEAL_FAMILIES |> filter { family: SealFamily =>
        terms |> any { term: String => mentionsAny(term, family.context) }
    } |> collectArray
    var score = 0.0
    for ((colloquial, roots) in componentRootsFor(terms, assemblyFamily, sealFamilies)) {
        if (!(terms |> any { term: String => term.contains(colloquial) })) {
            continue
        }
        if (mentionsAny(name, roots)) {
            score = max(score, ROOT_MATCH_SCORE)
            if (roots |> any { root: String => startsWord(name, root) }) {
                score += ROOT_WORD_BONUS
            }
        }
        if (colloquial == "прокладк" && (name.contains("головк") || name.contains("гбц"))) {
            score += FAMILY_BONUS
        }
        if (colloquial == "сальник" && (sealFamilies |> any { f: SealFamily => mentionsAny(name, f.roots) })) {
            score += FAMILY_BONUS
        }
        if (colloquial == "втулк") {
            if (assemblyFamily != "stabilizer" && (name.contains("рычаг") || name.contains("подвеск"))) {
                score += FAMILY_BONUS
            }
            if (assemblyFamily != "arm" && name.contains("стабил")) {
                score += FAMILY_BONUS
            }
        }
    }
    if ((terms |> any { term: String => mentionsAny(term, FASTENER_STEMS) }) && mentionsAny(name, FASTENER_GROUP_STEMS)) {
        score += FASTENER_BONUS
    }
    let nameWords = longWords(name)
    var bestCoverage = 0.0
    for (term in terms) {
        let queryWords = longWords(term)
        if (queryWords.isEmpty() || nameWords.isEmpty()) {
            continue
        }
        let matched = (queryWords |> filter { q: String => nameWords |> any { n: String => wordsShareStem(n, q) } } |> collectArray).size
        if (matched == 0) {
            continue
        }
        let coverage = Float64(matched) / Float64(queryWords.size)
        let precision = Float64(matched) / Float64(nameWords.size)
        bestCoverage = max(bestCoverage, coverage * COVERAGE_SHARE + precision * PRECISION_SHARE)
    }
    score += bestCoverage * LEXICAL_COVERAGE_WEIGHT
    let constraints = intent.constraints
    if ((constraints.vehicleAxle == "front" && name.contains("передн")) || (constraints.vehicleAxle == "rear" && name.contains("задн"))) {
        score += DIRECTION_BONUS
    }
    if ((constraints.vehicleSide == "right" && name.contains("прав")) || (constraints.vehicleSide == "left" && name.contains("лев"))) {
        score += DIRECTION_BONUS
    }
    score
}

public func rankGroupsByIntent(intent: SearchIntent, groups: Array<JsonObject>, limit!: Int64 = DEFAULT_GROUP_LIMIT,
    minimumScore!: Float64 = DEFAULT_MINIMUM_SCORE): (Array<JsonObject>, Float64) {
    let scored = ArrayList<(JsonObject, Float64)>()
    for (group in groups where isSearchableGroup(group)) {
        let score = scoreGroupName(intent, jsonText(group, "name"))
        if (score >= minimumScore) {
            scored.add((group, score))
        }
    }
    sort(scored, by: { a: (JsonObject, Float64), b: (JsonObject, Float64) => b[1].compare(a[1]) }, stable: true)
    let top = if (scored.isEmpty()) { 0.0 } else { scored[0][1] }
    (scored.toArray()[..min(scored.size, max(0, limit))] |> map { e: (JsonObject, Float64) => e[0] } |> collectArray, top)
}

public func isSearchableGroup(group: JsonObject): Bool {
    let link = match (group.get("isLink")) {
        case Some(flag: JsonBool) => flag.getValue()
        case _ => false
    }
    link && jsonText(group, "name").trimAscii() != ""
}
