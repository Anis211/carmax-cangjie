package carmax_server.parts

import std.collection.*
import std.convert.*
import std.env.*
import std.time.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.storage.*
import carmax_server.util.*

const MAX_SUBSTITUTE_NAME_LENGTH = 120
const MAX_SUBSTITUTE_NOTE_LENGTH = 400
const DEFAULT_PART_NAME_BUDGET_MILLIS = 12_000
const MIN_LOOKUP_MILLIS = 1_000
let SUBSTITUTE_TIMEOUT = Duration.second * 25
let CONFIDENCE_LEVELS = ["high", "medium", "low"]

public class PartSubstitute {
    public PartSubstitute(public let from: String, public let to: String, public let note: String) {}
}

public class PartNameVerdict {
    public var verdict = "unknown"
    public var applied = false
    public var skipped = ""
    public var confidence = ""
    public var canonicalName = ""
    public var reason = ""
    public var grounded = false
    public var source = ""
    public var cached = false

    public static func unknown(skipped: String): PartNameVerdict {
        let result = PartNameVerdict()
        result.skipped = skipped
        result
    }

    public func toJson(): JsonObject {
        let json = JsonObject()
        for ((key, value) in [("verdict", verdict), ("confidence", confidence), ("canonicalName", canonicalName),
            ("reason", reason), ("source", source)]) {
            json.put(key, JsonString(value))
        }
        json.put("grounded", JsonBool(grounded))
        json
    }

    public static func fromJson(json: JsonObject): PartNameVerdict {
        let result = PartNameVerdict()
        result.verdict = jsonText(json, "verdict")
        result.applied = true
        result.confidence = jsonText(json, "confidence")
        result.canonicalName = jsonText(json, "canonicalName")
        result.reason = jsonText(json, "reason")
        result.source = jsonText(json, "source")
        result.grounded = jsonTruthy(json.get("grounded"))
        result.cached = true
        result
    }
}

public func hasCyrillic(text: String): Bool {
    text.toRuneArray() |> any { r: Rune => (r >= r'а' && r <= r'я') || (r >= r'А' && r <= r'Я') || r == r'ё' || r == r'Ё' }
}

public func sameName(left: String, right: String): Bool {
    cleanText(left).toLower() == cleanText(right).toLower()
}

func trustedConfidence(parsed: JsonObject, response: GenResponse): Bool {
    let confidence = jsonText(parsed, "confidence")
    confidence == "high" || (response.grounded && confidence == "medium")
}

func lookupDeadline(deadline: MonoTime, cap: Duration): ?MonoTime {
    let end = min(deadline, MonoTime.now() + cap)
    if (end - MonoTime.now() <= Duration.millisecond * MIN_LOOKUP_MILLIS) { None } else { end }
}

public func resolvePartSubstitute(db: Db, partName: String, context: ?CarContext, client: GenAI, vin!: String = "",
    reason!: String = "", deadline!: MonoTime = MonoTime.now() + SUBSTITUTE_TIMEOUT, cache!: Bool = true): ?PartSubstitute {
    if (!flagOn("GEMINI_PART_SUBSTITUTE") || !geminiConfigured()) {
        return None
    }
    let from = cleanText(partName)
    let car = context ?? return None
    let descriptor = car.descriptor
    if (from == "" || descriptor == "") {
        return None
    }
    let identity = if (cleanText(vin) != "") { cleanText(vin) } else { car.cacheKey() }
    let key = "gemini:part-substitute:${freeText(identity)}:${freeText(from)}:${freeText(reason)}"
    if (cache) {
        if (let Some(hit) <- readAiCache(db, key)) {
            if (jsonText(hit, "to") != "") {
                return PartSubstitute(from, jsonText(hit, "to"), jsonText(hit, "note"))
            }
        }
    }
    let request = GenRequest(buildSubstitutePrompt(from, descriptor, cleanText(vin), cleanText(reason)))
    request.temperature = 0.1
    request.googleSearch = true
    request.deadline = lookupDeadline(deadline, SUBSTITUTE_TIMEOUT) ?? return None
    request.meta.put("stage", JsonString("part_substitute"))
    request.meta.put("partName", JsonString(from))
    let response = try { client.generate(request) } catch (e: Exception) {
        println("[GeminiPartSubstitute] failed (${e.message})")
        return None
    }
    let parsed = try { extractJson(response.text) } catch (_: AiError) { JsonObject() }
    let to = cleanText(jsonText(parsed, "substitute"))
    let note = cleanText(jsonText(parsed, "note"))
    let installedFalse = match (parsed.get("installed")) {
        case Some(flag: JsonBool) => !flag.getValue()
        case _ => false
    }
    let accepted = installedFalse && trustedConfidence(parsed, response) &&
        to != "" && to.toRuneArray().size <= MAX_SUBSTITUTE_NAME_LENGTH && hasCyrillic(to) && !sameName(to, from) &&
        note != "" && note.toRuneArray().size <= MAX_SUBSTITUTE_NOTE_LENGTH && hasCyrillic(note)
    println("[GeminiPartSubstitute] \"${from}\" -> ${if (accepted) { "\"${to}\"" } else { "no substitute (proposed \"${to}\")" }} " +
        "(confidence=${jsonText(parsed, "confidence")}, grounded=${response.grounded})")
    if (!accepted) {
        return None
    }
    if (cache) {
        let stored = JsonObject()
        stored.put("to", JsonString(to))
        stored.put("note", JsonString(note))
        writeAiCache(db, key, stored)
    }
    PartSubstitute(from, to, note)
}

public func partNameCheckBudget(): Duration {
    match (Int64.tryParse(getVariable("GEMINI_PART_NAME_BUDGET_MS") ?? "")) {
        case Some(millis) where millis > 0 => Duration.millisecond * millis
        case _ => Duration.millisecond * DEFAULT_PART_NAME_BUDGET_MILLIS
    }
}

public func verifyPartNameOnWeb(db: Db, partName: String, client: GenAI, carDescriptor!: String = "",
    deadline!: MonoTime = MonoTime.now() + partNameCheckBudget(), cache!: Bool = true): PartNameVerdict {
    if (!flagOn("GEMINI_PART_NAME_CHECK")) {
        return PartNameVerdict.unknown("disabled")
    }
    if (!geminiConfigured()) {
        return PartNameVerdict.unknown("not_configured")
    }
    let candidate = partName.trimAscii()
    if (candidate == "") {
        return PartNameVerdict.unknown("no_part_name")
    }
    if (namesKnownPart(candidate)) {
        let known = PartNameVerdict()
        known.verdict = "part"
        known.applied = true
        known.source = "lexicon"
        return known
    }
    let key = "gemini:part-name:${freeText(candidate)}"
    if (cache) {
        if (let Some(hit) <- readAiCache(db, key)) {
            return PartNameVerdict.fromJson(hit)
        }
    }
    if (jevObviousPartName(candidate)) {
        println("[GeminiPartName] jev screened \"${candidate}\" as an obvious part — skipping the web check")
        let obvious = PartNameVerdict()
        obvious.verdict = "part"
        obvious.applied = true
        obvious.source = "jev"
        return obvious
    }
    let request = GenRequest(buildPartNamePrompt(candidate, carDescriptor.trimAscii()))
    request.temperature = 0.1
    request.googleSearch = true
    request.deadline = deadline
    println("[GeminiPartName] asking the web: is \"${candidate}\" an automotive part?")
    let response = try { client.generate(request) } catch (e: Exception) {
        println("[GeminiPartName] call failed (${e.message}) — verdict=unknown")
        return PartNameVerdict.unknown("call_failed")
    }
    let parsed = try { extractJson(response.text) } catch (_: AiError) {
        return PartNameVerdict.unknown("unparseable")
    }
    let result = PartNameVerdict()
    result.verdict = match (parsed.get("isPart")) {
        case Some(flag: JsonBool) => if (flag.getValue()) { "part" } else { "not_part" }
        case _ => "unknown"
    }
    result.applied = result.verdict != "unknown"
    let confidence = jsonText(parsed, "confidence").toAsciiLower()
    result.confidence = if (CONFIDENCE_LEVELS.contains(confidence)) { confidence } else { "" }
    result.canonicalName = if (result.verdict == "part") { jsonText(parsed, "canonicalName").trimAscii() } else { "" }
    result.reason = jsonText(parsed, "reason").trimAscii()
    result.grounded = response.grounded
    println("[GeminiPartName] verdict=${result.verdict}, grounded=${response.grounded}")
    if (cache && result.applied) {
        writeAiCache(db, key, result.toJson())
    }
    result
}

func buildSubstitutePrompt(partName: String, descriptor: String, vin: String, reason: String): String {
    let vinLine = if (vin == "") { "" } else { "\nVIN: ${vin}" }
    let reasonLine = if (reason == "") { "" } else { "\nПОЧЕМУ НЕ НАШЛИ: ${reason}" }
    """
Ты — опытный приёмщик в магазине автозапчастей. Клиент попросил деталь, но каталог по VIN её для этой машины не нашёл.
АВТОМОБИЛЬ: ${descriptor}${vinLine}
КЛИЕНТ ПОПРОСИЛ: "${partName}"${reasonLine}
Проверь через поиск конструкцию ИМЕННО этого автомобиля (модель, год, двигатель, комплектация).
1. Установлена ли на этом автомобиле запрошенная деталь в том виде, как её назвал клиент?
2. Если НЕТ — какая деталь на этом автомобиле выполняет ту же функцию в том же месте? Пример: клиент просит «задние дисковые колодки», а сзади барабанные тормоза — нужны «колодки тормозные барабанные задние». Клиент просит «тягу рулевой трапеции», а стоит рулевая рейка — нужна «тяга рулевая».
Ответь СТРОГО одним JSON-объектом, без markdown:
{
  "installed": false,
  "substitute": "",
  "note": "",
  "confidence": "high"
}
"installed" — true, если запрошенная деталь на этой машине есть; false, если её нет; null, если не уверен.
"substitute" — только при installed=false: каталожное название детали, которую надо искать, по-русски, как в каталоге запчастей (с указанием оси/стороны, если они были в запросе). Одна деталь, без пояснений. Иначе "".
"note" — только при installed=false: одно-два предложения клиенту по-русски, на «вы»: что стоит на его машине и какая деталь ему на самом деле нужна. Без номеров деталей. Иначе "".
"confidence" — ровно "high", "medium" или "low".
"""
}

func buildPartNamePrompt(partName: String, carDescriptor: String): String {
    let carLine = if (carDescriptor == "") { "" } else { "\nАВТОМОБИЛЬ КЛИЕНТА: ${carDescriptor}" }
    """
Ты — приёмщик в магазине автозапчастей. Тебе дали строку, которая ПРЕДПОЛОЖИТЕЛЬНО является названием автозапчасти. Реши, действительно ли это запчасть или узел автомобиля.
СТРОКА: "${partName}"${carLine}
Проверь через поиск, что такой термин действительно используется в каталогах автозапчастей.
Ответь "isPart": true, если строка называет физическую деталь, узел или расходник автомобиля — включая разговорные названия («граната», «телевизор», «сайлентблок»), номер артикула (например «4882002030») и названия на русском, казахском или английском.
Ответь "isPart": false, если строка:
- обращение к клиенту или инструкция («укажите название детали», «пришлите фото»)
- команда бота («/start»), приветствие или благодарность
- отказ модели («не удалось определить», «unknown»)
- услуга, а не деталь («замена масла», «диагностика», «ремонт»)
- предмет, не относящийся к автомобилю («красная коробка», «телефон», «кошка»)
- бессмысленный набор слов
Ответь СТРОГО одним JSON-объектом, без markdown:
{
  "isPart": true,
  "confidence": "high",
  "canonicalName": "",
  "reason": ""
}
"isPart" — строго true или false. Если решить невозможно — null.
"confidence" — ровно "high", "medium" или "low".
"canonicalName" — если строка разговорная, впиши общепринятое каталожное название (например «граната» -> «ШРУС»). Иначе оставь пустым.
"reason" — одно короткое предложение по-русски.
"""
}
