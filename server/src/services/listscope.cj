package carmax_server.services

import std.collection.*
import std.unicode.*

public class ListScope {
    public ListScope(public let position: String, public let side: String) {}
}

class ScopeAxis {
    ScopeAxis(let value: String, let alternatives: Array<Array<PhraseWord>>) {}
}

let SCOPE_QUANTIFIERS = ["все", "всех", "оба", "обе"]

func scopeAxis(value: String, stem: String, adverbs: Array<String>): ScopeAxis {
    let specs = ArrayList<String>()
    for (quantifier in SCOPE_QUANTIFIERS) {
        specs.add("${quantifier} ${stem}*")
        specs.add("${stem}* ${quantifier}")
    }
    specs.add(all: adverbs)
    ScopeAxis(value, phrases(specs.toArray()))
}

let SCOPE_POSITIONS = [scopeAxis("front", "передн", ["спереди", "на перед", "наперед"]),
    scopeAxis("rear", "задн", ["сзади", "на зад"])]
let SCOPE_SIDES = [scopeAxis("left", "лев", ["слева"]), scopeAxis("right", "прав", ["справа"])]
let SCOPE_QUANTIFIER_WORDS = phrases(SCOPE_QUANTIFIERS)
let SCOPE_DESCRIPTION = phrases(["котор*", "снизу", "сверху", "сбоку", "стоит", "стоят", "находит*", "расположен*", "висит"])
let NAME_HAS_POSITION = phrases(["передн*", "задн*"])
let NAME_HAS_SIDE = phrases((["лев", "прав"] |> flatMap { stem: String =>
    ["ая", "ый", "ое", "ые", "ой", "ую", "ого", "ых"] |> map { ending: String => "${stem}${ending}" } } |> collectArray).concat(
    ["обе стороны"]))

func singleAxis(axes: Array<ScopeAxis>, text: String): String {
    let matched = axes |> filter { axis: ScopeAxis => findPhrase(lowerRunes(text), axis.alternatives).isSome() } |> collectArray
    if (matched.size == 1) { matched[0].value } else { "" }
}

public func readListScope(text: String): ?ListScope {
    var value = text
    let lines = text.split("\n") |> map { line: String => line.trimAscii() } |> filter { line: String => line != "" } |> collectArray
    if (lines.size >= 2) {
        value = lines[lines.size - 1]
        var rest = value
        for (axis in SCOPE_POSITIONS.concat(SCOPE_SIDES)) {
            rest = removePhrases(rest, axis.alternatives)
        }
        if (rest.toRuneArray() |> any { rune: Rune => !rune.isWhiteSpace() && rune != r'.' && rune != r',' && rune != r'!' }) {
            return None
        }
    }
    if (findPhrase(lowerRunes(value), SCOPE_DESCRIPTION).isSome()) {
        return None
    }
    let position = singleAxis(SCOPE_POSITIONS, value)
    let side = singleAxis(SCOPE_SIDES, value)
    if (position == "" && side == "") { None } else { ListScope(position, side) }
}

func scopeForm(partName: String): String {
    let first = ruLower(partName.trimAscii().split(" ", removeEmpty: true).get(0) ?? "")
    let endsIn = { endings: Array<String> => endings |> any { ending: String => first.endsWith(ending) } }
    if (endsIn(["ые", "ие", "ы", "и"])) {
        "plural"
    } else if (endsIn(["ая", "яя", "а", "я"])) {
        "fem"
    } else if (endsIn(["ое", "ее", "о", "е"])) {
        "neut"
    } else if (endsIn(["ый", "ий", "ой"]) || endsIn(["б", "в", "г", "д", "ж", "з", "к", "л", "м", "н", "п", "р", "с", "т", "ф",
        "х", "ц", "ч", "ш", "щ"])) {
        "masc"
    } else {
        "plural"
    }
}

public func scopeAdjective(axis: String, partName: String): String {
    let words = match (axis) {
        case "front" => ["передние", "передняя", "передний", "переднее"]
        case "rear" => ["задние", "задняя", "задний", "заднее"]
        case "left" => ["левые", "левая", "левый", "левое"]
        case "right" => ["правые", "правая", "правый", "правое"]
        case _ => return ""
    }
    match (scopeForm(partName)) {
        case "fem" => words[1]
        case "masc" => words[2]
        case "neut" => words[3]
        case _ => words[0]
    }
}

public func stripScopeQuantifier(partName: String): String {
    squeezeSpaces(removePhrases(partName, SCOPE_QUANTIFIER_WORDS))
}

public func applyScopeToName(partName: String, scope: ListScope): String {
    var name = stripScopeQuantifier(partName)
    let lowered = lowerRunes(name)
    if (scope.side != "" && findPhrase(lowered, NAME_HAS_SIDE).isNone() && !name.contains("слева") && !name.contains("справа")) {
        name = "${scopeAdjective(scope.side, name)} ${name}"
    }
    if (scope.position != "" && findPhrase(lowered, NAME_HAS_POSITION, boundaryAfter: false).isNone() &&
        !name.contains("спереди") && !name.contains("сзади")) {
        name = "${scopeAdjective(scope.position, name)} ${name}"
    }
    name
}

public func applyListScope(rawText: String, items: Array<ExtractedPart>): Array<ExtractedPart> {
    let scope = readListScope(rawText) ?? return items
    if (items.size < 2) {
        return items
    }
    items |> map { item: ExtractedPart =>
        let partName = applyScopeToName(item.partName, scope)
        let question = ruLower(item.question)
        let askedAboutScope = item.confidence == "low" &&
            ((scope.position != "" && (question.contains("передн") || question.contains("задн"))) ||
            (scope.side != "" && (question.contains("лев") || question.contains("прав"))))
        let scoped = if (askedAboutScope) {
            ExtractedPart(partName, item.raw, "high", "", [])
        } else {
            ExtractedPart(partName, item.raw, item.confidence, item.question, item.options)
        }
        scoped.colloquial = item.colloquial
        scoped.restored = item.restored
        scoped
    } |> collectArray
}
