package carmax_server.services

import std.collection.*
import std.sort.*
import std.unicode.*

class SlangRow {
    SlangRow(let heard: String, let means: String, let form: String, let near!: String = "", let unlessNext!: String = "") {}
}

class PlaceWord {
    PlaceWord(let stem: String, let soft: Bool, let words: Array<String>, let prefixes: Array<String>) {}
}

let PART_SLANG: Array<SlangRow> = [SlangRow("граната", "ШРУС", "masc"), SlangRow("гранату", "ШРУС", "masc"),
    SlangRow("гранаты", "ШРУСы", "plural"), SlangRow("гранат", "ШРУСов", "plural"),
    SlangRow("зонт", "зонд", "masc", near: "лямбд"), SlangRow("аварейки", "аварийной сигнализации", "fem"),
    SlangRow("аварийки", "аварийной сигнализации", "fem"), SlangRow("аварейка", "аварийная сигнализация", "fem"),
    SlangRow("аварийка", "аварийная сигнализация", "fem"), SlangRow("броне провод", "высоковольтные провода", "plural"),
    SlangRow("броне провода", "высоковольтные провода", "plural"), SlangRow("бронепровод", "высоковольтные провода", "plural"),
    SlangRow("бронепровода", "высоковольтные провода", "plural"), SlangRow("бронепроводов", "высоковольтных проводов", "plural"),
    SlangRow("дворники", "щётки стеклоочистителя", "plural"), SlangRow("дворник", "щётка стеклоочистителя", "fem"),
    SlangRow("выжимной подшипник", "выжимной подшипник сцепления", "masc", unlessNext: "сцеплен"),
    SlangRow("выжимной", "выжимной подшипник сцепления", "masc", unlessNext: "подшипник"),
    SlangRow("выжимного", "выжимного подшипника сцепления", "masc", unlessNext: "подшипник"),
    SlangRow("стаба", "стабилизатора", "masc"), SlangRow("тормозуха", "тормозная жидкость", "fem"),
    SlangRow("тормозуху", "тормозная жидкость", "fem"), SlangRow("шаровая", "шаровая опора", "fem", unlessNext: "опор"),
    SlangRow("шаровую", "шаровая опора", "fem", unlessNext: "опор"), SlangRow("шаровые", "шаровые опоры", "plural", unlessNext: "опор")]
let SLANG_BY_LENGTH: Array<SlangRow> = {
    =>
    let sorted = PART_SLANG.clone()
    sort(sorted, by: { a: SlangRow, b: SlangRow => b.heard.toRuneArray().size.compare(a.heard.toRuneArray().size) }, stable: true)
    sorted
}()
let AGREEING_STEMS = ["лев", "прав", "передн", "задн", "верхн", "нижн", "внутренн", "наружн"]
let SOFT_STEMS = ["передн", "задн", "верхн", "нижн", "внутренн"]
let ADJECTIVE_ENDINGS = ["ый", "ой", "ий", "ая", "яя", "ое", "ее", "ые", "ие", "ую", "юю"]
let SIDE_ENDINGS = ["ая", "ый", "ое", "ые", "ую", "ой"]
let PLACE_WORDS = [PlaceWord("нижн", true, ["снизу", "внизу"], ["нижн"]), PlaceWord("верхн", true, ["сверху", "вверху"], ["верхн"]),
    PlaceWord("передн", true, ["спереди"], ["передн"]), PlaceWord("задн", true, ["сзади"], ["задн"]),
    PlaceWord("лев", false, ["слева"].concat(SIDE_ENDINGS |> map { e: String => "лев${e}" } |> collectArray), []),
    PlaceWord("прав", false, ["справа"].concat(SIDE_ENDINGS |> map { e: String => "прав${e}" } |> collectArray), []),
    PlaceWord("боков", false, ["сбоку"], ["боков"])]
let MARKER_WORDS = ["снизу", "сверху", "сбоку", "внизу", "вверху", "стоит", "стоят", "висит"]
let MARKER_PREFIXES = ["котор", "находит", "крепит", "расположен"]
let POINTER_WORDS = ["та", "тот", "те", "то"]
let FILLER_CLAUSE_WORDS = ["та", "тот", "те", "то", "что", "стоит", "стоят", "висит", "идет", "идёт", "там", "вот"]
let LEADING_CONNECTORS = ["и", "а", "потом", "ещё", "еще", "плюс", "также", "тоже", "затем"]
let PIECE_CONNECTORS = ["и", "потом", "ещё", "еще", "плюс"]

class TextWord {
    TextWord(let start: Int64, let end: Int64, let lower: String) {}
}

func textWords(runes: Array<Rune>): Array<TextWord> {
    let words = ArrayList<TextWord>()
    var i = 0
    while (i < runes.size) {
        if (!isWordRune(runes[i])) {
            i++
            continue
        }
        let start = i
        while (i < runes.size && isWordRune(runes[i])) {
            i++
        }
        words.add(TextWord(start, i, String(runes[start..i]).toLower()))
    }
    words.toArray()
}

func heardAt(lower: Array<Rune>, at: Int64, heard: Array<Rune>): Int64 {
    var i = at
    var k = 0
    while (k < heard.size) {
        if (heard[k] == r' ') {
            let gap = i
            while (i < lower.size && (lower[i].isWhiteSpace() || lower[i] == r'-')) {
                i++
            }
            if (i == gap) {
                return -1
            }
            k++
            continue
        }
        if (i >= lower.size || lower[i] != heard[k]) {
            return -1
        }
        i++
        k++
    }
    i
}

func followedBy(lower: Array<Rune>, at: Int64, prefix: String): Bool {
    var i = at
    while (i < lower.size && lower[i].isWhiteSpace()) {
        i++
    }
    i > at && runesAt(lower, i, prefix.toRuneArray())
}

func slangMatch(lower: Array<Rune>, row: SlangRow): ?(Int64, Int64) {
    let heard = row.heard.toLower().toRuneArray()
    for (start in 0..lower.size where wordStart(lower, start)) {
        let end = heardAt(lower, start, heard)
        if (end > start && wordEnd(lower, end) && (row.unlessNext == "" || !followedBy(lower, end, row.unlessNext))) {
            return (start, end)
        }
    }
    None
}

func hasWordPrefix(text: String, prefix: String): Bool {
    textWords(text.toRuneArray()) |> any { word: TextWord => word.lower.startsWith(prefix) }
}

func agreeAdjectives(text: String, form: String): String {
    let runes = text.toRuneArray()
    let out = StringBuilder()
    var cursor = 0
    for (word in textWords(runes)) {
        let stem = (AGREEING_STEMS |> filter { s: String => word.lower.startsWith(s) &&
            ADJECTIVE_ENDINGS.contains(word.lower[s.size..]) } |> first) ?? continue
        let soft = SOFT_STEMS.contains(stem)
        let ending = adjectiveEnding(soft, form, stem)
        out.append(String(runes[cursor..word.start]))
        let replaced = "${stem}${ending}"
        out.append(if (runes[word.start].isUpperCase()) { capitalize(replaced) } else { replaced })
        cursor = word.end
    }
    out.append(String(runes[cursor..]))
    out.toString()
}

func adjectiveEnding(soft: Bool, form: String, stem: String): String {
    match ((soft, form)) {
        case (true, "masc") => "ий"
        case (true, "fem") => "яя"
        case (true, "neut") => "ее"
        case (true, _) => "ие"
        case (false, "masc") => if (stem == "лев" || stem == "прав") { "ый" } else { "ой" }
        case (false, "fem") => "ая"
        case (false, "neut") => "ое"
        case (false, _) => "ые"
    }
}

func capitalize(word: String): String {
    let runes = word.toRuneArray()
    if (runes.isEmpty()) { word } else { runes[0].toUpperCase().toString() + String(runes[1..]) }
}

func normalizeTermLine(source: String): String {
    var out = source
    var hits = 0
    var form = ""
    for (row in SLANG_BY_LENGTH) {
        if (row.near != "" && !hasWordPrefix(out, row.near)) {
            continue
        }
        let runes = out.toRuneArray()
        let (start, end) = slangMatch(lowerRunes(out), row) ?? continue
        out = String(runes[..start]) + row.means + String(runes[end..])
        hits++
        if (form == "") {
            form = row.form
        }
    }
    if (hits == 1) {
        out = agreeAdjectives(out, form)
    }
    let described = describedPartQuery(out)
    if (described != out) {
        return described
    }
    if (hits > 0) { out } else { source }
}

public func normalizePartTerms(text: String): String {
    String.join(text.split("\n") |> map { line: String => normalizeTermLine(line) } |> collectArray, delimiter: "\n")
}

public func applyPartSlang(text: String): String {
    normalizePartTerms(text)
}

func isMarker(words: Array<TextWord>, i: Int64, runes: Array<Rune>): Bool {
    let word = words[i].lower
    if (MARKER_WORDS.contains(word) || (MARKER_PREFIXES |> any { p: String => word.startsWith(p) })) {
        return true
    }
    if (POINTER_WORDS.contains(word) && i + 1 < words.size && words[i + 1].lower == "что") {
        let between = String(runes[words[i].end..words[i + 1].start]).trimAscii()
        return between == "" || between == ","
    }
    false
}

func markerStart(text: String): ?Int64 {
    let runes = text.toRuneArray()
    let words = textWords(runes)
    for (i in 0..words.size where isMarker(words, i, runes)) {
        return words[i].start
    }
    None
}

public func isPartDescription(text: String): Bool {
    markerStart(text).isSome()
}

func placeWordIn(word: String, place: PlaceWord): Bool {
    place.words.contains(word) || (place.prefixes |> any { p: String => word.startsWith(p) })
}

func withoutWords(text: String, drop: (String) -> Bool): String {
    let runes = text.toRuneArray()
    let out = StringBuilder()
    var cursor = 0
    for (word in textWords(runes) where drop(word.lower)) {
        out.append(String(runes[cursor..word.start]))
        out.append(" ")
        cursor = word.end
    }
    out.append(String(runes[cursor..]))
    out.toString()
}

func squeezeClause(text: String): String {
    var cleaned = text
    for (mark in [",", ".", ";", ":", "!", "?"]) {
        cleaned = cleaned.replace(mark, " ")
    }
    String.join(cleaned.split(" ", removeEmpty: true) |> map { w: String => w.trimAscii() } |> filter { w: String => w != "" } |>
        collectArray, delimiter: " ")
}

func formOfWord(word: String): String {
    let w = word.toLower()
    if (w.endsWith("ы") || w.endsWith("и")) {
        "plural"
    } else if (w.endsWith("а") || w.endsWith("я")) {
        "fem"
    } else if (w.endsWith("о") || w.endsWith("е")) {
        "neut"
    } else {
        "masc"
    }
}

func rewriteDescription(text: String): String {
    let source = text.trimAscii()
    let marker = markerStart(source) ?? return text
    let runes = source.toRuneArray()
    let before = textWords(runes[..marker])
    let clauseStart = (before |> filter { w: TextWord => w.lower == "что" || w.lower.startsWith("котор") } |> first).map {
        w: TextWord => w.start } ?? marker
    let isPlace = { word: String => PLACE_WORDS |> any { place: PlaceWord => placeWordIn(word, place) } }
    var head = squeezeClause(withoutWords(String(runes[..clauseStart]), isPlace))
    while (head != "" && LEADING_CONNECTORS.contains(head.split(" ")[0].toLower())) {
        head = head[head.split(" ")[0].size..].trimAscii()
    }
    if (head == "") {
        return text
    }
    let rest = squeezeClause(withoutWords(String(runes[clauseStart..]), { word: String => isPlace(word) ||
        FILLER_CLAUSE_WORDS.contains(word) || (MARKER_PREFIXES |> any { p: String => word.startsWith(p) }) }))
    let restClause = " ${rest} ".replace(" у меня ", " ").trimAscii()
    let form = formOfWord(head.split(" ")[0])
    let sourceWords = textWords(runes) |> map { w: TextWord => w.lower } |> collectArray
    let adjectives = PLACE_WORDS |> filter { place: PlaceWord => sourceWords |> any { w: String => placeWordIn(w, place) } } |>
        map { place: PlaceWord => "${place.stem}${adjectiveEnding(place.soft, form, place.stem)}" } |> collectArray
    String.join([head].concat(adjectives).concat([restClause]) |> filter { part: String => part != "" } |> collectArray, delimiter: " ")
}

func describedPieces(source: String): Array<(String, String)> {
    let runes = source.toRuneArray()
    let lower = lowerRunes(source)
    let pieces = ArrayList<(String, String)>()
    var start = 0
    var i = 0
    while (i < runes.size) {
        var sepEnd = -1
        if (runes[i] == r'\n') {
            sepEnd = i + 1
        } else if (runes[i] == r',' || runes[i] == r';') {
            var after = i + 1
            while (after < runes.size && runes[after].isWhiteSpace()) {
                after++
            }
            if (!runesAt(lower, after, "котор".toRuneArray()) && !runesAt(lower, after, "что".toRuneArray())) {
                sepEnd = after
            }
        } else if (runes[i].isWhiteSpace() && i > start) {
            var wordAt = i
            while (wordAt < runes.size && runes[wordAt].isWhiteSpace()) {
                wordAt++
            }
            for (connector in PIECE_CONNECTORS where sepEnd < 0 && runesAt(lower, wordAt, connector.toRuneArray())) {
                let after = wordAt + connector.toRuneArray().size
                if (after < runes.size && runes[after].isWhiteSpace()) {
                    var next = after
                    while (next < runes.size && runes[next].isWhiteSpace()) {
                        next++
                    }
                    sepEnd = next
                }
            }
        }
        if (sepEnd < 0) {
            i++
            continue
        }
        var pieceEnd = i
        while (pieceEnd > start && runes[pieceEnd - 1].isWhiteSpace() && (runes[i] == r',' || runes[i] == r';')) {
            pieceEnd--
        }
        pieces.add((String(runes[start..pieceEnd]), String(runes[pieceEnd..sepEnd])))
        start = sepEnd
        i = sepEnd
    }
    pieces.add((String(runes[start..]), ""))
    pieces.toArray()
}

public func describedPartQuery(text: String): String {
    let source = text.trimAscii()
    if (!isPartDescription(source)) {
        return source
    }
    let pieces = describedPieces(source)
    if (pieces.size == 1) {
        return rewriteDescription(source)
    }
    String.join(pieces |> map { piece: (String, String) => rewriteDescription(piece[0]) + piece[1] } |> collectArray, delimiter: "")
}
