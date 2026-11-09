package carmax_server.parts

import std.collection.*
import std.math.*
import std.regex.*
import std.time.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.storage.*
import carmax_server.util.*

const MAX_DIFFERENCE_CANDIDATES = 4
const REDACTION_MAX_TOKENS = 400
let DIFFERENCE_TIMEOUT = Duration.second * 25
let CITATION_MARKS = Regex("\\[\\d+(?:\\s*,\\s*\\d+)*\\]")

public class AnalogDifference {
    public AnalogDifference(public let ok: Bool, public let text: String, public let reason: String) {}

    static func failed(reason: String): AnalogDifference {
        AnalogDifference(false, "", reason)
    }
}

public func buildDifferencePrompt(candidates: Array<VendorOffer>, oemCode: String, partName: String, carLabel: String): String {
    let lines = ArrayList<String>()
    for (i in 0..candidates.size) {
        let offer = candidates[i]
        let named = if (offer.name == "") { "" } else { " — ${offer.name}" }
        lines.add("${i + 1}) бренд ${offer.brand |> orDefault("?")}, артикул ${offer.article |> orDefault("?")}${named}")
    }
    let partLine = if (partName == "") { "" } else { "Название детали: ${partName}\n" }
    let carLine = if (carLabel == "") { "" } else { "Автомобиль: ${carLabel}\n" }
    let lineWord = if (candidates.size == 1) { "строка" } else { "строк" }
    """
Найди в интернете и объясни, чем отличаются эти аналоги друг от друга.
ОРИГИНАЛЬНАЯ ДЕТАЛЬ (OEM): ${oemCode |> orDefault("неизвестен")}
${partLine}${carLine}
ВАРИАНТЫ:
${String.join(lines.toArray(), delimiter: "\n")}
Ответь обычным текстом на русском. Ровно ${candidates.size} ${lineWord},
по одной на каждый вариант, в том же порядке и с той же нумерацией:
1) <чем этот вариант отличается — 1-2 коротких предложения>
2) <то же самое для второго>
Пиши о том, что важно покупателю: материал, усиленная или обычная конструкция,
ресурс, тип крепления, комплектность, страна производства, для какой модификации.
Если разницы по сути нет — так и напиши.
Если по варианту нет достоверных данных — напиши "подробных отличий не найдено".
Не выдумывай характеристики.
После списка можешь добавить одну строку о том, что общего у всех вариантов.
Без markdown, без заголовков, без таблиц.
"""
}

public func buildRedactionPrompt(rawExplanation: String): String {
    """
Перепиши текст ниже для клиента автомагазина.
ЖЕЛЕЗНОЕ ПРАВИЛО: УДАЛИ ВСЕ АРТИКУЛЫ И НОМЕРА ДЕТАЛЕЙ.
Никаких кодов вида "SL-3640", "12305-0T050", "0112-NZE121RH" — ни одного.
Также убери названия поставщиков и магазинов.
Не заменяй номер на "артикул скрыт" — просто пиши без него, ссылайся на варианты
по номеру в списке: "первый вариант", "второй вариант".
Сохрани: смысл отличий, порядок и нумерацию вариантов, цены если они есть.
Пиши по-русски, коротко и по-деловому, без markdown и без заголовков.
ТЕКСТ:
\"\"\"
${rawExplanation}
\"\"\"
"""
}

public func tidyExplanation(text: String, candidateCount: Int64): String {
    let uncited = if (text == "") { text } else { CITATION_MARKS.replaceAll(text, "") }
    let lines = uncited.replace("**", "").split("\n") |> map { line: String => stripListMarker(stripHeading(line)).trimAscii() } |>
        filter { line: String => line != "" } |> collectArray
    let numbered = lines |> filter { line: String => startsNumbered(line) } |> count
    if (numbered >= min(2, candidateCount)) { String.join(lines, delimiter: "\n") } else { "" }
}

func stripHeading(line: String): String {
    let runes = line.toRuneArray()
    var hashes = 0
    while (hashes < runes.size && runes[hashes] == r'#') {
        hashes++
    }
    if (hashes == 0 || hashes > 6) { line } else { String(runes[hashes..]).trimAsciiStart() }
}

func stripListMarker(line: String): String {
    let trimmed = line.trimAsciiStart()
    if ((trimmed.startsWith("-") || trimmed.startsWith("*")) && trimmed.size > 1 && trimmed[1] == b' ') {
        trimmed[1..].trimAsciiStart()
    } else {
        line
    }
}

func startsNumbered(line: String): Bool {
    let runes = line.toRuneArray()
    var p = 0
    while (p < runes.size && runes[p].isAsciiNumber()) {
        p++
    }
    if (p == 0) {
        return false
    }
    while (p < runes.size && runes[p].isAsciiWhiteSpace()) {
        p++
    }
    p < runes.size && (runes[p] == r')' || runes[p] == r'.')
}

public func explainAnalogDifferences(db: Db, candidates: Array<VendorOffer>, oemCode: String, client: GenAI,
    partName!: String = "", carLabel!: String = "", redactor!: ?GenAI = None,
    deadline!: MonoTime = MonoTime.now() + DIFFERENCE_TIMEOUT, cache!: Bool = true): AnalogDifference {
    let list = candidates[..min(MAX_DIFFERENCE_CANDIDATES, candidates.size)]
    if (list.size < 2) {
        return AnalogDifference.failed("not_enough_candidates")
    }
    if (!geminiConfigured()) {
        return AnalogDifference.failed("gemini_not_configured")
    }
    let identity = list |> map { offer: VendorOffer => freeText("${offer.brand}|${offer.article}|${offer.name}") } |> collectArray
    let key = "gemini:analog-difference:${freeText(oemCode)}:${freeText(partName)}:${freeText(carLabel)}:${String.join(identity, delimiter: ":")}"
    if (cache) {
        if (let Some(hit) <- readAiCache(db, key)) {
            if (jsonText(hit, "text") != "") {
                return AnalogDifference(true, jsonText(hit, "text"), "cached")
            }
        }
    }
    if (MonoTime.now() >= deadline) {
        return AnalogDifference.failed("deadline_exceeded")
    }
    let request = GenRequest(buildDifferencePrompt(list, oemCode, partName, carLabel))
    request.temperature = 0.1
    request.googleSearch = true
    request.deadline = deadline
    request.meta.put("stage", JsonString("analog_difference"))
    let raw = try { tidyExplanation(client.generate(request).text, list.size) } catch (e: Exception) {
        println("[GeminiDiff] lookup failed (${e.message})")
        return AnalogDifference.failed("lookup_failed")
    }
    if (raw == "") {
        return AnalogDifference.failed("empty_explanation")
    }
    let rewritten = redactor.flatMap { model: GenAI => redact(model, raw) }
    let text = sanitizeClientText(rewritten ?? raw)
    if (text == "") {
        return AnalogDifference.failed("empty_after_redaction")
    }
    if (cache && rewritten.isSome()) {
        let stored = JsonObject()
        stored.put("text", JsonString(text))
        writeAiCache(db, key, stored)
    }
    AnalogDifference(true, text, "ok")
}

func redact(model: GenAI, raw: String): ?String {
    let request = GenRequest(buildRedactionPrompt(raw))
    request.temperature = 0.0
    request.maxOutputTokens = REDACTION_MAX_TOKENS
    let content = try { model.generate(request).text.trimAscii() } catch (e: Exception) {
        println("[GeminiDiff] redaction failed (${e.message})")
        return None
    }
    if (content == "") { None } else { content }
}
