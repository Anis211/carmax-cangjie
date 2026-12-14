package carmax_server.services

import std.collection.*
import std.unicode.*
import carmax_server.util.*

public class PreparedRequest {
    public PreparedRequest(public let text: String, public let priceRequested: Bool) {}
}

let VIN_LABEL = phrases(["vin", "вин"] |> flatMap { word: String =>
    [word, "${word}~код", "${word}~-~код"] |> flatMap { label: String =>
        ["${label} автомобиля", "${label} машины", "${label} авто", label]
    } |> collectArray
} |> collectArray)
let BOILERPLATE_SENTENCES: HashSet<String> = {
    =>
    let sentences = HashSet<String>(["здравствуйте", "здраствуйте", "здравствуй", "добрый день", "добрый вечер", "добрый утро",
        "доброе утро", "доброго времени суток", "привет", "салам", "салам алейкум", "ассалаумағалейкум", "спасибо", "благодарю",
        "нашл вас в 2гис", "нашла вас в 2гис", "нашли вас в 2гис"])
    for (lead in ["пишу", "пишу вам"]) {
        for (via in ["из", "с", "через"]) {
            for (app in ["", "приложения "]) {
                sentences.add("${lead} ${via} ${app}2гис")
            }
        }
    }
    sentences
}()
let PRICE_HEADS = ["цен", "цена", "цену", "цены", "почем", "прайс"]
let PRICE_TAILS = ["пожалуйста", "пж", "подскажите", "скажите", "тоже", "сразу", "какая", "какие"]
let MODIFIER_WORDS = phrases(["верхн*", "нижн*", "передн*", "задн*", "лев*", "правая", "правый", "правое", "правые", "правую",
    "правой", "правого", "правых", "внутренн*", "наружн*", "оба", "обе", "пара", "пару", "пары", "пар", "комплект",
    "до катализатора", "после катализатора", "с двух сторон"])
let LINE_ATTRIBUTE_WORDS = [phrases(["бензин*", "дизел*", "газ", "гибрид*", "турбо"]),
    phrases(["коробка передач механика", "коробка передач механическ*", "коробка передач автомат*", "коробка передач вариатор",
        "коробка передач робот", "коробка механика", "коробка механическ*", "коробка автомат*", "коробка вариатор", "коробка робот",
        "кпп механика", "кпп механическ*", "кпп автомат*", "кпп вариатор", "кпп робот", "механика", "автомат", "мкпп", "акпп",
        "вариатор", "робот"]),
    phrases(["полный привод", "передний привод", "задний привод", "4wd", "awd", "2wd", "4x4", "4х4"]),
    phrases(["седан", "хэтчбек", "хетчбек", "универсал", "пикап", "кроссовер", "минивэн", "купе", "кузов*"]),
    phrases(["дорест*", "рестайл*", "рест"]), phrases(["двигател*", "мотор", "объем*"]), VIN_LABEL]
let LINE_ATTRIBUTE_FILLER = phrases(["на", "для", "и", "авто", "машина", "машины", "автомобиль", "автомобиля", "г.", "г", "года",
    "год"])
let CONTINUATION_WORDS = phrases(["а также", "потом", "затем", "ещё", "также", "плюс"])
let LINE_PUNCTUATION = ".,!?;:«»\"()"

func linePartNamed(text: String): Bool {
    namesPart(text) || namesPart(applyPartSlang(text))
}

func bareLine(text: String): String {
    squeezeSpaces(String(text.toRuneArray() |> map { rune: Rune =>
        if (LINE_PUNCTUATION.contains(String(rune))) { r' ' } else { rune }
    } |> collectArray))
}

func lineWords(text: String): Array<String> {
    ruLower(bareLine(text)).split(" ", removeEmpty: true)
}

func isBoilerplateLine(line: String): Bool {
    let sentences = line.split(".") |> flatMap { piece: String => piece.split("!") } |> flatMap { piece: String => piece.split("?") } |>
        map { piece: String => ruLower(bareLine(piece)).replace("2 гис", "2гис") } |> filter { piece: String => piece != "" } |>
        collectArray
    !sentences.isEmpty() && (sentences |> all { sentence: String => BOILERPLATE_SENTENCES.contains(sentence) })
}

func isPriceRequest(text: String): Bool {
    let words = lineWords(text)
    var at = if (!words.isEmpty() && (words[0] == "и" || words[0] == "а")) { 1 } else { 0 }
    if (at >= words.size) {
        return false
    }
    if (PRICE_HEADS.contains(words[at]) || words[at].startsWith("стоимост")) {
        at++
    } else if (words[at] == "сколько" && at + 1 < words.size && words[at + 1] == "стоит") {
        at += 2
    } else {
        return false
    }
    words[at..] |> all { word: String => PRICE_TAILS.contains(word) }
}

func isModifierLine(text: String): Bool {
    let runes = lowerRunes(text)
    var at = 0
    var count = 0
    while (true) {
        while (at < runes.size && (runes[at].isWhiteSpace() || runes[at] == r',')) {
            at++
        }
        if (at < runes.size && runes[at] == r'и' && wordEnd(runes, at + 1) && count > 0) {
            at++
            continue
        }
        if (at >= runes.size) {
            return count > 0
        }
        if (let Some((start, end)) <- findPhrase(runes, MODIFIER_WORDS, from: at, anchored: true)) {
            at = end
        } else if (let Some((start, end, _)) <- quantitySpan(runes, at)) {
            if (start != at) {
                return false
            }
            at = end
        } else {
            return false
        }
        count++
    }
    false
}

func withoutLineAttributes(line: String): (String, Int64) {
    let steps = ArrayList<(String) -> String>()
    if (let Some(mention) <- parseVehicleMention(line)) {
        if (mention.span != "" && !namesPart(mention.span)) {
            for (word in HashSet<String>(mention.span.split(" ", removeEmpty: true))) {
                steps.add({ text: String => removePhrases(text, [[PhraseWord(lowerRunes(word), false, false, true)]]) })
            }
        }
    }
    for (span in [yearSpan, shortYearSpan, displacementSpan, litresSpan]) {
        steps.add({ text: String => removeSpans(text, span) })
    }
    for (words in LINE_ATTRIBUTE_WORDS) {
        steps.add({ text: String => removePhrases(text, words) })
    }
    var rest = line
    var removed = 0
    for (step in steps) {
        let next = step(rest)
        if (next != rest) {
            removed++
        }
        rest = next
    }
    (bareLine(removePhrases(rest, LINE_ATTRIBUTE_FILLER)), removed)
}

public func classifyLine(line: String): String {
    let text = squeezeSpaces(line)
    if (text == "") {
        return "empty"
    }
    let withoutVinText = stripVinTokens(text)
    let hadVin = withoutVinText != text
    let withoutVin = bareLine(withoutVinText)
    if (withoutVin == "" || bareLine(removePhrases(withoutVin, VIN_LABEL)) == "") {
        return if (hadVin || withoutVin != "") { "vin" } else { "empty" }
    }
    if (isBoilerplateLine(withoutVinText)) {
        return "boilerplate"
    }
    if (isPriceRequest(withoutVin)) {
        return "price_request"
    }
    if (isModifierLine(withoutVin)) {
        return "modifier"
    }
    let (rest, removed) = withoutLineAttributes(withoutVin)
    if (removed > 0 && rest == "") {
        return "vehicle"
    }
    if (linePartNamed(withoutVin)) {
        return "part"
    }
    if (removed > 0 && rest.split(" ", removeEmpty: true).size <= 2 && !linePartNamed(rest)) {
        return "vehicle"
    }
    "part"
}

func withoutContinuation(line: String): String {
    let trimmed = line.trimAscii()
    if (trimmed.startsWith("+")) {
        return trimmed[1..].trimAscii()
    }
    let runes = lowerRunes(trimmed)
    var at = 0
    if (runes.size > 2 && (runes[0] == r'и' || runes[0] == r'а') && runes[1].isWhiteSpace()) {
        at = skipSpaces(runes, 1)
    }
    for (words in CONTINUATION_WORDS) {
        let end = matchPhrase(runes, at, words)
        if (end > at && end < runes.size && (runes[end].isWhiteSpace() || ",:-".contains(String(runes[end])))) {
            var next = end
            while (next < runes.size && (runes[next].isWhiteSpace() || ",:-".contains(String(runes[next])))) {
                next++
            }
            return String(trimmed.toRuneArray()[next..])
        }
    }
    trimmed
}

public func prepareRequestText(text: String): PreparedRequest {
    let lines = text.split("\n") |> map { line: String => squeezeSpaces(line) } |> filter { line: String => line != "" } |>
        collectArray
    if (lines.size < 2) {
        return PreparedRequest(text, lines.size == 1 && classifyLine(lines[0]) == "price_request")
    }
    let parts = ArrayList<String>()
    var priceRequested = false
    for (line in lines) {
        match (classifyLine(line)) {
            case "price_request" => priceRequested = true
            case "modifier" =>
                if (parts.isEmpty()) {
                    parts.add(line)
                } else {
                    parts[parts.size - 1] = "${parts[parts.size - 1]} ${ruLower(line)}"
                }
            case "part" => parts.add(squeezeSpaces(withoutContinuation(stripVinTokens(line))))
            case _ => ()
        }
    }
    PreparedRequest(String.join(parts.toArray(), delimiter: "\n"), priceRequested)
}
