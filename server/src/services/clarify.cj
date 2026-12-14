package carmax_server.services

import std.collection.*
import std.convert.*
import std.regex.*
import stdx.encoding.json.*
import carmax_server.parts.*
import carmax_server.util.*

public const ASK_PART_SIDE_TOOL = "ask_part_side"
public const ASK_PART_CLARIFY_TOOL = "ask_part_clarify"
const MAX_SIDE_QUERY_CHARS = 120
const QUALIFIER_REPLY_MAX_CHARS = 40
const RESTATED_PART_MAX_CHARS = 120
const MAX_CLARIFY_OPTIONS = 4
const MAX_CHOICE_CANDIDATES = 4
const MAX_GROUPS_PER_TAG = 6
const MAX_ARTICLES_PER_GROUP = 7
const MIN_LABEL_STEM_CHARS = 4
const LABEL_ENDING_CHARS = 2
let SIDE_TAG = Regex("\\[SYSTEM_META:\\s*part_side=\"[0-9a-f]*\"\\]")
let PART_CLARIFY_TAG = Regex("\\[SYSTEM_META:\\s*part_clarify=\"[0-9a-f]*\"\\]")
let BRAND_CHOICE_TAG = Regex("\\[SYSTEM_META:\\s*brand_choice=\"[0-9a-f]*\"\\]")
let COUNTRY_GROUP_TAG = Regex("\\[SYSTEM_META:\\s*country_group=\"[0-9a-f]*\"\\]")
let FRONT_SIDE = Regex("(?:^|\\s)(?:перед${LETTER}*|фронт${LETTER}*|спереди|front)(?:$|\\s)")
let REAR_SIDE = Regex("(?:^|\\s)(?:зад${LETTER}*|тыл${LETTER}*|сзади|rear|back)(?:$|\\s)")
let SIDE_PARTS: Array<(String, Regex, ?Regex)> = [
    ("lr", Regex("(?:^|\\s)фар(?:а|ы|у|е)?(?:$|\\s)"), None),
    ("lr", Regex("(?:^|\\s)зеркал${LETTER}*(?:$|\\s)"), None),
    ("lr", Regex("(?:^|\\s)фонар${LETTER}*(?:$|\\s)"), None),
    ("fb", Regex("(?:^|\\s)бампер${LETTER}*(?:$|\\s)"), None),
    ("fb", Regex("тормозн${LETTER}*\\s+диск|диск${LETTER}*\\s+тормозн"), None),
    ("fb", Regex("тормозн${LETTER}*\\s+колодк|колодк${LETTER}*\\s+тормозн"), None),
    ("both", Regex("(?:^|\\s)рычаг${LETTER}*(?:$|\\s)"), Regex("передач|коробк|(?:^|\\s)кпп(?:$|\\s)")),
    ("both", Regex("(?:^|\\s)амортизатор${LETTER}*(?:$|\\s)"), None),
    ("both", Regex("(?:^|\\s)ступиц${LETTER}*(?:$|\\s)"), None),
    ("both", Regex("(?:^|\\s)крыл(?:о|а)${LETTER}*(?:$|\\s)"), None),
    ("both", Regex("(?:^|\\s)двер(?:ь|и)${LETTER}*(?:$|\\s)"), None)]
let QUALIFIER_STEMS: Array<(String, Regex)> = [
    ("перед", Regex("(?:^|\\s)(?:перед${LETTER}*|спереди|front)(?:$|\\s)")),
    ("зад", Regex("(?:^|\\s)(?:зад${LETTER}*|сзади|rear|back)(?:$|\\s)")),
    ("лев", Regex("(?:^|\\s)(?:лев${LETTER}*|слева|left)(?:$|\\s)")),
    ("прав", Regex("(?:^|\\s)(?:прав${LETTER}*|справа|right)(?:$|\\s)")),
    ("верхн", Regex("(?:^|\\s)(?:верхн${LETTER}*|сверху|upper|top)(?:$|\\s)")),
    ("нижн", Regex("(?:^|\\s)(?:нижн${LETTER}*|снизу|lower|bottom)(?:$|\\s)")),
    ("внутренн", Regex("(?:^|\\s)(?:внутренн${LETTER}*|inner|internal)(?:$|\\s)")),
    ("наружн", Regex("(?:^|\\s)(?:наружн${LETTER}*|внешн${LETTER}*|outer|external)(?:$|\\s)"))]
let BRAND_REVEAL = Regex("как${LETTER}*\\s+фирм|как${LETTER}*\\s+бренд|как${LETTER}*\\s+производител|кто\\s+производ|" +
    "чь(?:е|ё)\\s+производств|как${LETTER}*\\s+марк|what\\s+brand|who\\s+makes")

func sideText(value: String): String {
    collapseSpaces(lower(value).replace("ё", "е"))
}

func hits(pattern: Regex, text: String): Bool {
    pattern.find(text).isSome()
}

public func detectAmbiguousPart(rawText: String): ?(String, String) {
    let query = collapseSpaces(stripRequestPrefix(stripVinTokens(rawText)))
    if (query == "" || runeCount(query) > MAX_SIDE_QUERY_CHARS) {
        return None
    }
    let text = sideText(query)
    for ((axis, pattern, exclude) in SIDE_PARTS where hits(pattern, text)) {
        if (exclude.map { e: Regex => hits(e, text) } ?? false) {
            continue
        }
        let axle = hits(FRONT_SIDE, text) || hits(REAR_SIDE, text)
        let side = hits(LEFT_SIDE, text) || hits(RIGHT_SIDE, text)
        let named = match (axis) {
            case "lr" => side
            case "fb" => axle
            case _ => axle || side
        }
        if (!named) {
            return (query, axis)
        }
    }
    None
}

public func buildSideClarificationQuestion(query: String, axis: String): String {
    match (axis) {
        case "lr" => "Уточните, пожалуйста: «${query}» нужна слева, справа, или с обеих сторон?"
        case "fb" => "Уточните, пожалуйста: «${query}» нужна спереди, сзади, или и то, и другое?"
        case _ => "Уточните, пожалуйста, для какой стороны нужна деталь «${query}»: перед-лево, перед-право, зад-лево или " +
            "зад-право? Можно назвать несколько."
    }
}

func namedStems(first: (Bool, String), second: (Bool, String), both: Bool): Array<String> {
    let stems = [first, second] |> filter { pair: (Bool, String) => pair[0] } |> map { pair: (Bool, String) => pair[1] } |>
        collectArray
    if (stems.isEmpty() && both) { [first[1], second[1]] } else { stems }
}

public func resolveSideAnswer(query: String, axis: String, answerText: String): ?Array<String> {
    let text = sideText(answerText)
    if (text == "" || query == "") {
        return None
    }
    let both = hits(BOTH_SIDES, text)
    let axle = namedStems((hits(FRONT_SIDE, text), "перед"), (hits(REAR_SIDE, text), "зад"), both)
    let side = namedStems((hits(LEFT_SIDE, text), "лев"), (hits(RIGHT_SIDE, text), "прав"), both)
    let queries = match (axis) {
        case "lr" => side |> map { stem: String => "${query} ${stem}" } |> collectArray
        case "fb" => axle |> map { stem: String => "${query} ${stem}" } |> collectArray
        case _ => axle |> flatMap { a: String => side |> map { s: String => "${query} ${a} ${s}" } } |> collectArray
    }
    if (queries.isEmpty()) { None } else { queries }
}

public func sideClarifyTag(query: String, axis: String, queueItemId!: ?Int64 = None): String {
    let payload = jsonObjectOf([("q", JsonString(query)), ("x", JsonString(axis))])
    if (let Some(id) <- queueItemId) {
        payload.put("i", JsonInt(id))
    }
    metaTag("part_side", payload)
}

public func readSideClarifyItem(message: String): ?Int64 {
    let payload = tagJson(message, SIDE_TAG).flatMap { value: JsonValue => value as JsonObject } ?? return None
    Int64.tryParse(jsonScalar(payload.get("i")))
}

public func readSideClarifyState(message: String): ?(String, String) {
    let payload = tagJson(message, SIDE_TAG).flatMap { value: JsonValue => value as JsonObject } ?? return None
    let query = jsonText(payload, "q")
    let axis = jsonText(payload, "x")
    if (query == "" || !["lr", "fb", "both"].contains(axis)) { None } else { (query, axis) }
}

func cleanOptions(values: Array<String>): Array<String> {
    let kept = values |> map { value: String => value.trimAscii() } |> filter { value: String => value != "" } |> collectArray
    kept[..min(kept.size, MAX_CLARIFY_OPTIONS)]
}

public func partClarifyTag(items: Array<ExtractedPart>, index: Int64): String {
    if (index < 0 || index >= items.size || (items |> any { item: ExtractedPart => item.partName == "" })) {
        return ""
    }
    let payload = jsonObjectOf([("i", JsonInt(index)), ("p", stringArray(items |> map { item: ExtractedPart => item.partName } |>
        collectArray))])
    let options = cleanOptions(items[index].options)
    if (options.size >= 2) {
        payload.put("o", stringArray(options))
    }
    metaTag("part_clarify", payload)
}

public class PartClarifyState {
    public PartClarifyState(public let items: Array<String>, public let index: Int64, public let options: Array<String>) {}
}

public func readPartClarifyState(message: String): ?PartClarifyState {
    let payload = tagJson(message, PART_CLARIFY_TAG).flatMap { value: JsonValue => value as JsonObject } ?? return None
    let names = match (payload.get("p")) {
        case Some(list: JsonArray) => list.getItems() |> map { v: JsonValue => jsonScalar(v) } |> filter { n: String => n != "" } |>
            collectArray
        case _ => Array<String>()
    }
    let index = match (payload.get("i")) {
        case Some(i: JsonInt) => i.getValue()
        case _ => -1
    }
    if (names.isEmpty() || index < 0 || index >= names.size) {
        return None
    }
    let options = cleanOptions(match (payload.get("o")) {
        case Some(list: JsonArray) => list.getItems() |> map { v: JsonValue => jsonScalar(v) } |> collectArray
        case _ => Array<String>()
    })
    PartClarifyState(names, index, if (options.size >= 2) { options } else { [] })
}

public func resolveClarifyAnswer(pendingName: String, answerText: String, options: Array<String>): ?String {
    let pending = pendingName.trimAscii()
    let answer = answerText.trimAscii()
    if (pending == "" || answer == "") {
        return None
    }
    if (runeCount(answer) > QUALIFIER_REPLY_MAX_CHARS) {
        return if (runeCount(answer) <= RESTATED_PART_MAX_CHARS) { answer } else { None }
    }
    let lowered = lower(answer)
    let qualifiers = QUALIFIER_STEMS |> filter { q: (String, Regex) => hits(q[1], lowered) } |>
        map { q: (String, Regex) => q[0] } |> collectArray
    if (!qualifiers.isEmpty()) {
        let missing = qualifiers |> filter { stem: String => !lower(pending).contains(stem) } |> collectArray
        return if (missing.isEmpty()) { pending } else { collapseSpaces("${String.join(missing, delimiter: " ")} ${pending}") }
    }
    let offered = cleanOptions(options)
    if (offered.size < 2) {
        return None
    }
    if (let Some(ordinal) <- findOrdinalValue(answer, offered.size)) {
        return offered[ordinal - 1]
    }
    let folded = collapseSpaces(lowered)
    let matches = offered |> filter { option: String =>
        let candidate = collapseSpaces(lower(option))
        candidate == folded || candidate.contains(folded)
    } |> collectArray
    if (matches.size == 1) { matches[0] } else { None }
}

public func brandChoiceTag(candidates: Array<VendorOffer>): String {
    let entries = candidates[..min(candidates.size, MAX_CHOICE_CANDIDATES)] |> map { offer: VendorOffer =>
        (normalizeArticle(offer.article), offer.brand.trimAscii())
    } |> filter { entry: (String, String) => entry[0] != "" || entry[1] != "" } |> collectArray
    if (entries.size < 2) {
        return ""
    }
    metaTag("brand_choice", JsonArray(entries |> map { entry: (String, String) =>
        (jsonObjectOf([("a", JsonString(entry[0])), ("b", JsonString(entry[1]))]) as JsonValue).getOrThrow()
    } |> collectArrayList))
}

public func readBrandChoiceState(message: String): ?Array<String> {
    let list = tagJson(message, BRAND_CHOICE_TAG).flatMap { value: JsonValue => value as JsonArray } ?? return None
    let entries = list.getItems() |> filterMap { item: JsonValue => item as JsonObject } |>
        filter { entry: JsonObject => jsonText(entry, "a") != "" || jsonText(entry, "b") != "" } |>
        map { entry: JsonObject => jsonText(entry, "a") } |> collectArray
    if (entries.size < 2) { None } else { entries }
}

func resolveArticles(articles: Array<String>, offers: Array<VendorOffer>): ?Array<VendorOffer> {
    if (offers.isEmpty() || articles.isEmpty()) {
        return None
    }
    let resolved = ArrayList<VendorOffer>()
    for (article in articles) {
        let offer = (offers |> filter { o: VendorOffer => article != "" && normalizeArticle(o.article) == article } |> first) ??
            return None
        if (!(resolved |> any { known: VendorOffer => refEq(known, offer) })) {
            resolved.add(offer)
        }
    }
    if (resolved.size == articles.size) { resolved.toArray() } else { None }
}

func distinctArticles(articles: Array<String>): Array<String> {
    let seen = HashSet<String>()
    articles |> filter { article: String => article == "" || seen.add(article) } |> collectArray
}

public func matchBrandChoiceCandidates(articles: Array<String>, offers: Array<VendorOffer>): ?Array<VendorOffer> {
    let wanted = distinctArticles(articles)
    if (wanted.size < 2) { None } else { resolveArticles(wanted, offers) }
}

public class TaggedCountryGroup {
    public TaggedCountryGroup(public let key: String, public let label: String, public let articles: Array<String>,
        public let expanded: Bool) {}
}

public class CountryGroupState {
    public CountryGroupState(public let groups: Array<TaggedCountryGroup>, public let expanded: ?TaggedCountryGroup) {}
}

public func countryGroupTag(groups: Array<CountryGroup>, expandedKey: ?String): String {
    let entries = ArrayList<JsonValue>()
    var expandedKept = false
    for (group in groups[..min(groups.size, MAX_GROUPS_PER_TAG)]) {
        let articles = group.offers.toArray() |> map { offer: VendorOffer => normalizeArticle(offer.article) } |>
            filter { article: String => article != "" } |> collectArray
        let label = group.label.trimAscii()
        if (label == "" || articles.isEmpty()) {
            continue
        }
        let entry = jsonObjectOf([("k", JsonString(group.key)), ("l", JsonString(label)),
            ("a", stringArray(articles[..min(articles.size, MAX_ARTICLES_PER_GROUP)]))])
        if (expandedKey == Some(group.key)) {
            entry.put("x", JsonInt(1))
            expandedKept = true
        }
        entries.add(entry)
    }
    if (entries.size < 2 || (expandedKey.isSome() && !expandedKept)) {
        return ""
    }
    metaTag("country_group", JsonArray(entries))
}

public func readCountryGroupState(message: String): ?CountryGroupState {
    let list = tagJson(message, COUNTRY_GROUP_TAG).flatMap { value: JsonValue => value as JsonArray } ?? return None
    let items = list.getItems()
    let groups = items[..min(items.size, MAX_GROUPS_PER_TAG)] |> filterMap { item: JsonValue => item as JsonObject } |>
        map { entry: JsonObject =>
            let articles = match (entry.get("a")) {
                case Some(a: JsonArray) => a.getItems() |> map { v: JsonValue => jsonScalar(v) } |> filter { s: String => s != "" } |>
                    collectArray
                case _ => Array<String>()
            }
            TaggedCountryGroup(jsonText(entry, "k"), jsonText(entry, "l").trimAscii(),
                articles[..min(articles.size, MAX_ARTICLES_PER_GROUP)], jsonScalar(entry.get("x")) == "1")
        } |> filter { group: TaggedCountryGroup => group.label != "" && !group.articles.isEmpty() } |> collectArray
    if (groups.size < 2) {
        return None
    }
    let expanded = groups |> filter { group: TaggedCountryGroup => group.expanded } |> collectArray
    CountryGroupState(groups, if (expanded.size == 1) { expanded[0] } else { None })
}

func pickTokens(text: String): Array<String> {
    letterRuns(lower(text).replace("ё", "е"), digits: true)
}

func groupMatchesText(group: TaggedCountryGroup, tokens: Array<String>): Bool {
    if (group.key.startsWith("brand:")) {
        return false
    }
    let label = String.join(pickTokens(group.label), delimiter: " ")
    if (label == "") {
        return false
    }
    let runes = label.toRuneArray()
    let stem = if (runes.size > LABEL_ENDING_CHARS) { String(runes[..runes.size - LABEL_ENDING_CHARS]) } else { label }
    if (runeCount(stem) >= MIN_LABEL_STEM_CHARS) {
        return tokens |> any { token: String => token.startsWith(stem) }
    }
    String.join(tokens, delimiter: " ") == label || tokens.contains(label)
}

public func matchCountryGroupPick(state: CountryGroupState, text: String, allowOrdinal: Bool): ?TaggedCountryGroup {
    let tokens = pickTokens(text)
    let named = state.groups |> filter { group: TaggedCountryGroup => !tokens.isEmpty() && groupMatchesText(group, tokens) } |>
        collectArray
    if (named.size == 1) {
        return named[0]
    }
    if (named.size > 1 || !allowOrdinal) {
        return None
    }
    findOrdinalValue(text, state.groups.size).map { n: Int64 => state.groups[n - 1] }
}

public func resolveCountryGroupOffers(group: TaggedCountryGroup, offers: Array<VendorOffer>): ?Array<VendorOffer> {
    resolveArticles(distinctArticles(group.articles), offers)
}

public func isBrandRevealIntent(text: String): Bool {
    hits(BRAND_REVEAL, lower(text))
}

public func formatBrandReveal(offers: Array<VendorOffer>): String {
    String.join((0..offers.size) |> map { i: Int64 =>
        let label = if (offers[i].brand.trimAscii() != "") { offers[i].brand.trimAscii() } else { offers[i].name.trimAscii() }
        "${i + 1}) ${label}"
    } |> collectArray, delimiter: "\n")
}
