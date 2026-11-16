package carmax_server.parts

import std.collection.*
import std.math.*
import std.sort.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.util.*

let BUSHING_STEMS = ["втулк", "сайлентблок"]
let LINK_STEMS = ["стойк", "тяг"]
let STRUT_STEMS = ["стойк", "амортизатор"]
let KIT_WORDS = ["комплект", "ремкомплект"]
const STABILIZER_STEM = "стабилизатор"
const CUSHION_STEM = "подушк"

public class PartQuery {
    public PartQuery(public let text: String, public let terms: Array<String>, public let componentText: String,
        public let axle!: ?String = None, public let side!: ?String = None) {}

    public static func of(raw: String): PartQuery {
        let text = normalizeSearchTerm(raw)
        PartQuery(text, [text], text)
    }

    public static func fromIntent(intent: SearchIntent): PartQuery {
        let text = normalizeSearchTerm(intent.originalQuery)
        let componentWords = ArrayList<String>()
        for (phrase in intent.phrases where phrase.scope != "assembly") {
            componentWords.add(phrase.text)
            componentWords.add(all: phrase.synonyms)
        }
        let componentText = normalizeSearchTerm(String.join(componentWords.toArray(), delimiter: " "))
        let axle = intent.constraints.vehicleAxle
        let side = intent.constraints.vehicleSide
        PartQuery(text, searchTerms(intent), if (componentText == "") { text } else { componentText },
            axle: if (axle == "") { None } else { axle }, side: if (side == "") { None } else { side })
    }
}

const COMPONENT_RULE_SCORE = 100
const STABILIZER_SCORE = 20
const AXLE_SCORE = 10
const SIDE_SCORE = 5
const BILATERAL_SCORE = 3
const MIN_OVERLAP_WORD_CHARS = 3
public const MAX_PART_CANDIDATES = 3

public func partDisplayName(part: JsonObject): String {
    match (part.get("goodsName")) {
        case Some(name: JsonString) => name.getValue()
        case _ => jsonText(part, "name")
    }
}

func partCompatibilityScore(query: PartQuery, part: JsonObject): ?Int64 {
    let name = partDisplayName(part)
    let features = part.get("features") ?? JsonNull()
    let candidate = normalizeSearchTerm(name)
    if (candidate == "" || !matchesPartQuery(query, name, features)) {
        return None
    }
    let wanted = queryDirections(query)
    let found = detectDirectionalSignals(name, features)
    var score = if (componentRule(normalizeSearchTerm(query.componentText)).isSome()) { COMPONENT_RULE_SCORE } else { 0 }
    if ((query.terms |> any { term: String => term.contains(STABILIZER_STEM) }) && candidate.contains(STABILIZER_STEM)) {
        score += STABILIZER_SCORE
    }
    for ((asked, present, points) in [(wanted.front, found.front, AXLE_SCORE), (wanted.rear, found.rear, AXLE_SCORE),
        (wanted.left, found.left, SIDE_SCORE), (wanted.right, found.right, SIDE_SCORE)] where asked && present) {
        score += points
    }
    if ((wanted.left || wanted.right) && !found.left && !found.right) {
        score += BILATERAL_SCORE
    }
    let candidateWords = overlapWords(candidate)
    var bestOverlap = 0
    for (term in query.terms) {
        let overlap = (overlapWords(term) |> filter { word: String =>
            candidateWords |> any { c: String => c.startsWith(word) || word.startsWith(c) }
        } |> collectArray).size
        bestOverlap = max(bestOverlap, overlap)
    }
    score + bestOverlap
}

func overlapWords(text: String): Array<String> {
    text.split(" ", removeEmpty: true) |> filter { w: String => w.toRuneArray().size >= MIN_OVERLAP_WORD_CHARS } |> collectArray
}

public func filterPartsForQuery(query: PartQuery, parts: Array<JsonObject>): Array<JsonObject> {
    parts |> filter { part: JsonObject =>
        normalizeSearchTerm(partDisplayName(part)) != "" && matchesPartQuery(query, partDisplayName(part), part.get("features") ?? JsonNull())
    } |> collectArray
}

public func rankPartsForQuery(query: PartQuery, parts: Array<JsonObject>, limit!: Int64 = MAX_PART_CANDIDATES): Array<JsonObject> {
    if (limit <= 0 || componentRule(normalizeSearchTerm(query.componentText)).isNone()) {
        return []
    }
    let scored = ArrayList<(JsonObject, Int64)>()
    for (part in parts) {
        if (let Some(score) <- partCompatibilityScore(query, part)) {
            scored.add((part, score))
        }
    }
    sort(scored, by: { a: (JsonObject, Int64), b: (JsonObject, Int64) => b[1].compare(a[1]) }, stable: true)
    scored.toArray()[..min(scored.size, limit)] |> map { e: (JsonObject, Int64) => e[0] } |> collectArray
}

public func partKey(part: JsonObject): String {
    "${jsonScalar(part.get("id")).trimAscii()}\u{0}${jsonScalar(part.get("partNumber")).trimAscii()}"
}

public func normalizePartCandidates(picked: Array<JsonObject>, originals: Array<JsonObject>, limit!: Int64 = MAX_PART_CANDIDATES):
    Array<JsonObject> {
    let byKey = HashMap<String, JsonObject>()
    let byNumber = HashMap<String, ?JsonObject>()
    for (part in originals) {
        let number = jsonScalar(part.get("partNumber")).trimAscii()
        if (jsonScalar(part.get("id")).trimAscii() == "" || number == "") {
            continue
        }
        byKey[partKey(part)] = part
        byNumber[number] = if (byNumber.contains(number)) { None } else { part }
    }
    let candidates = ArrayList<JsonObject>()
    let seen = HashSet<String>()
    for (candidate in picked where candidates.size < limit) {
        let number = jsonScalar(candidate.get("partNumber")).trimAscii()
        if (number == "") {
            continue
        }
        let original = if (jsonScalar(candidate.get("id")).trimAscii() != "") {
            byKey.get(partKey(candidate))
        } else {
            byNumber.get(number) ?? None
        }
        if (let Some(part) <- original) {
            if (seen.add(partKey(part))) {
                candidates.add(part)
            }
        }
    }
    candidates.toArray()
}

public func selectValidatedPartCandidates(query: PartQuery, picked: Array<JsonObject>, originals: Array<JsonObject>,
    limit!: Int64 = MAX_PART_CANDIDATES): Array<JsonObject> {
    if (limit <= 0) {
        return []
    }
    let fromModel = filterPartsForQuery(query, normalizePartCandidates(picked, originals, limit: limit))
    let candidates = ArrayList<JsonObject>()
    let seen = HashSet<String>()
    for (part in fromModel.concat(rankPartsForQuery(query, originals, limit: limit)) where candidates.size < limit) {
        if (seen.add(partKey(part))) {
            candidates.add(part)
        }
    }
    candidates.toArray()
}

public struct Directions {
    Directions(public let front: Bool, public let rear: Bool, public let left: Bool, public let right: Bool) {}
}

public func normalizeSearchTerm(value: String): String {
    let kept = StringBuilder()
    var pendingSpace = false
    for (r in value.toLower().replace("ё", "е").toRuneArray()) {
        if (r.isLetter() || r.isNumber()) {
            if (pendingSpace && kept.size > 0) {
                kept.append(r' ')
            }
            pendingSpace = false
            kept.append(r)
        } else {
            pendingSpace = true
        }
    }
    kept.toString()
}

public func detectDirectionalSignals(name: String, features: JsonValue): Directions {
    let words = normalizeSearchTerm(name).split(" ", removeEmpty: true)
    var front = words |> any { w: String => isFrontWord(w) }
    var rear = words |> any { w: String => isRearWord(w) }
    var left = words |> any { w: String => w.startsWith("лев") }
    var right = words |> any { w: String => w.startsWith("прав") }
    for (feature in jsonObjects(Some(features))) {
        let featureName = normalizeSearchTerm(jsonScalar(feature.get("name")))
        let valueText = normalizeSearchTerm(String.join(["value", "valueName", "description", "valueId", "code"] |>
            map { key: String => jsonScalar(feature.get(key)) } |> filter { part: String => part != "" } |> collectArray, delimiter: " "))
        let values = valueText.split(" ", removeEmpty: true)
        if (featureName.contains("ось установк")) {
            front = front || values.contains("668") || (values |> any { w: String => isFrontWord(w) })
            rear = rear || values.contains("669") || (values |> any { w: String => isRearWord(w) })
        }
        if (featureName.contains("сторона установк") || featureName.contains("стороны установк")) {
            left = left || values.contains("665") || (values |> any { w: String => w.startsWith("лев") })
            right = right || values.contains("666") || (values |> any { w: String => w.startsWith("прав") })
        }
    }
    Directions(front, rear, left, right)
}

public func rejectsOppositeSide(query: PartQuery, name: String, features: JsonValue): Bool {
    let wanted = queryDirections(query)
    let found = detectDirectionalSignals(name, features)
    (wanted.front && found.rear && !found.front) || (wanted.rear && found.front && !found.rear) ||
        (wanted.left && found.right && !found.left) || (wanted.right && found.left && !found.right)
}

public func matchesPartQuery(query: PartQuery, name: String, features: JsonValue): Bool {
    let candidate = normalizeSearchTerm(name)
    if (candidate == "") {
        return false
    }
    if (let Some(accepts) <- componentRule(normalizeSearchTerm(query.componentText))) {
        if (!accepts(normalizeSearchTerm(stripLeadingCrossReference(name)))) {
            return false
        }
    }
    !rejectsOppositeSide(query, name, features)
}

func queryDirections(query: PartQuery): Directions {
    let words = query.text.split(" ", removeEmpty: true)
    Directions(
        match (query.axle) { case Some(axle) => axle == "front"; case None => words |> any { w: String => isFrontWord(w) } },
        match (query.axle) { case Some(axle) => axle == "rear"; case None => words |> any { w: String => isRearWord(w) } },
        match (query.side) { case Some(side) => side == "left"; case None => words |> any { w: String => w.startsWith("лев") } },
        match (query.side) { case Some(side) => side == "right"; case None => words |> any { w: String => w.startsWith("прав") } })
}

func isFrontWord(word: String): Bool {
    word == "перед" || word.startsWith("передн") || word.startsWith("фронт")
}

func isRearWord(word: String): Bool {
    word == "зад" || word.startsWith("задн") || word.startsWith("тыл")
}

func mentionsAny(text: String, stems: Array<String>): Bool {
    stems |> any { stem: String => text.contains(stem) }
}

func leadsWith(text: String, stems: Array<String>): Bool {
    let words = text.split(" ", removeEmpty: true)
    if (words.isEmpty()) {
        return false
    }
    let head = if (KIT_WORDS.contains(words[0]) && words.size > 1) { words[1] } else { words[0] }
    stems |> any { stem: String => head.startsWith(stem) }
}

func componentRule(query: String): ?(String) -> Bool {
    let stabilizer = query.contains(STABILIZER_STEM)
    if (stabilizer && (mentionsAny(query, BUSHING_STEMS) || query.contains(CUSHION_STEM))) {
        return { candidate: String => leadsWith(candidate, ["втулк", "сайлентблок", CUSHION_STEM]) && candidate.contains(STABILIZER_STEM) }
    }
    if (stabilizer && mentionsAny(query, LINK_STEMS)) {
        return { candidate: String => leadsWith(candidate, LINK_STEMS) && candidate.contains(STABILIZER_STEM) }
    }
    if (mentionsAny(query, BUSHING_STEMS)) {
        return { candidate: String => leadsWith(candidate, BUSHING_STEMS) && !candidate.contains(STABILIZER_STEM) }
    }
    if (query.contains("пыльник")) {
        if (query.contains("шрус")) {
            return { candidate: String => candidate.contains("пыльник") && candidate.contains("шрус") }
        }
        if (mentionsAny(query, STRUT_STEMS)) {
            return { candidate: String => candidate.contains("пыльник") && mentionsAny(candidate, STRUT_STEMS) }
        }
        return { candidate: String => candidate.contains("пыльник") }
    }
    if (query.contains("рычаг")) {
        return { candidate: String => !leadsWith(candidate, BUSHING_STEMS) }
    }
    None
}

func stripLeadingCrossReference(name: String): String {
    if (!name.startsWith("/")) {
        return name
    }
    let runes = name.toRuneArray()
    var i = 1
    while (i < runes.size && runes[i].isWhiteSpace()) {
        i++
    }
    let codeStart = i
    while (i < runes.size && !runes[i].isWhiteSpace()) {
        i++
    }
    if (i == codeStart || i >= runes.size) {
        return name
    }
    while (i < runes.size && runes[i].isWhiteSpace()) {
        i++
    }
    String(runes[i..])
}
