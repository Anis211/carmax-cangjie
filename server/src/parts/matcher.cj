package carmax_server.parts

import std.collection.*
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
