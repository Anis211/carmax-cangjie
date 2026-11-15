package carmax_server.parts

import std.collection.*
import std.convert.*
import std.env.*
import std.sync.*
import std.time.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.storage.*
import carmax_server.util.*

const DEFAULT_PART_LOOKUP_MILLIS = 60_000
const DEFAULT_LOOKUP_RETRY_MILLIS = 4_000
const MAX_SET = 16
const MAX_SET_NOTE_LENGTH = 300
const MAX_COMPANIONS_PER_PART = 4
const MAX_COMPANION_NAME_LENGTH = 80
const MAX_COMPANION_REASON_LENGTH = 120
let DEFAULT_LOOKUP_WAIT = Duration.second * 6
let AXLE_PAIR_NOTE = "Такие детали меняют парой на одной оси — слева и справа сразу, иначе машина ведёт себя неравномерно."
let NOT_SHOCK_ABSORBER_WORDS = ["капот", "багаж", "крышк", "двер", "рулев"]
let SPRING_PLACE_WORDS = ["подвеск", "передн", "задн"]
let SINGLE_PURCHASE_WORDS = ["фильтр", "ремен", "ремн", "колодк", "термостат", "помп", "радиатор", "аккумулятор",
    "генератор", "стартер", "антифриз", "тосол", "жидкост"]
let FILTER_KINDS = ["масл", "воздуш", "салон", "топлив"]

public class PartSet {
    public PartSet(public let count: Int64, public let note: String) {}

    public func toJson(): JsonObject {
        let json = JsonObject()
        json.put("count", JsonInt(count))
        json.put("note", JsonString(note))
        json
    }

    public static func fromJson(value: JsonValue): ?PartSet {
        match (value) {
            case json: JsonObject => match (Int64.tryParse(jsonScalar(json.get("count")))) {
                case Some(count) where count >= 2 => PartSet(count, jsonText(json, "note"))
                case _ => None
            }
            case _ => None
        }
    }
}

public class Companion {
    public Companion(public let name: String, public let reason: String) {}

    public func toJson(): JsonObject {
        let json = JsonObject()
        json.put("name", JsonString(name))
        json.put("reason", JsonString(reason))
        json
    }
}

public class PerCarLookupCache {
    let lock = Mutex()
    let inFlight = HashMap<String, Future<JsonValue>>()

    public PerCarLookupCache(let prefix: String, let isUseful: (JsonValue) -> Bool) {}

    public func prefetch(db: Db, vin: String, oem: String, vehicle: String, run: () -> JsonValue): ?Future<JsonValue> {
        if (vin == "" || oem == "") {
            return None
        }
        let key = "${prefix}:${vin.toAsciiUpper()}:${normalizeArticle(oem)}"
        let sharedKey = if (isSpecificVehicle(vehicle)) { Some("${prefix}:vehicle:${vehicle}:${normalizeArticle(oem)}") } else { None<String> }
        synchronized(lock) {
            if (let Some(running) <- inFlight.get(key)) {
                return running
            }
            let job = spawn {
                try {
                    settle(db, key, sharedKey, run)
                } catch (_: Exception) {
                    JsonNull()
                } finally {
                    synchronized(lock) {
                        inFlight.remove(key)
                    }
                }
            }
            inFlight[key] = job
            job
        }
    }

    public func read(db: Db, vin: String, oem: String, wait!: Duration = DEFAULT_LOOKUP_WAIT): JsonValue {
        if (vin == "" || oem == "") {
            return JsonNull()
        }
        let key = "${prefix}:${vin.toAsciiUpper()}:${normalizeArticle(oem)}"
        let running = synchronized(lock) { inFlight.get(key) }
        let value = match (running) {
            case Some(job) => try { job.get(wait) } catch (_: TimeoutException) { JsonNull() }
            case None => cached(db, key) ?? JsonNull()
        }
        usefulOrNull(value)
    }

    func settle(db: Db, key: String, sharedKey: ?String, run: () -> JsonValue): JsonValue {
        if (let Some(hit) <- cached(db, key)) {
            return usefulOrNull(hit)
        }
        if (let Some(shared) <- sharedKey) {
            if (let Some(hit) <- cached(db, shared)) {
                store(db, key, hit)
                return usefulOrNull(hit)
            }
        }
        let value = try { run() } catch (_: Exception) {
            sleep(lookupRetryDelay())
            try { run() } catch (_: Exception) { return JsonNull() }
        }
        store(db, key, value)
        if (let Some(shared) <- sharedKey) {
            store(db, shared, value)
        }
        value
    }

    func usefulOrNull(value: JsonValue): JsonValue {
        if (isUseful(value)) { value } else { JsonNull() }
    }

    func cached(db: Db, key: String): ?JsonValue {
        readAiCache(db, key).flatMap { hit: JsonObject => hit.get("value") }
    }

    func store(db: Db, key: String, value: JsonValue): Unit {
        let wrapped = JsonObject()
        wrapped.put("value", value)
        writeAiCache(db, key, wrapped)
    }
}

let PART_SET_CACHE = PerCarLookupCache("part-set") { value: JsonValue => PartSet.fromJson(value).isSome() }
let PART_COMPANIONS_CACHE = PerCarLookupCache("part-companions-v2") { value: JsonValue => companionsFromJson(value).size > 0 }

public func partSetEnabled(): Bool {
    flagOn("GEMINI_PART_SET")
}

public func partCompanionsEnabled(): Bool {
    flagOn("GEMINI_PART_COMPANIONS")
}

public func fixedPartSet(partName: String): ?PartSet {
    let (first, second) = headWords(partName)
    let axlePair = (first.startsWith("амортизатор") && !startsWithAny(second, NOT_SHOCK_ABSORBER_WORDS)) ||
        (first.startsWith("пружин") && startsWithAny(second, SPRING_PLACE_WORDS)) ||
        (first.startsWith("тормозн") && second.startsWith("диск")) ||
        (first.startsWith("диск") && second.startsWith("тормозн"))
    if (axlePair) { PartSet(2, AXLE_PAIR_NOTE) } else { None }
}

public func singlePurchaseHead(partName: String): Bool {
    let lower = cleanText(partName).toLower()
    padsHead(partName) || (lower.startsWith("датчик") && !lower["датчик".size..].contains("шин"))
}

public func isSinglePurchasePart(partName: String): Bool {
    let lower = partName.toLower()
    SINGLE_PURCHASE_WORDS |> any { word: String => lower.contains(word) }
}

public func partNeedsNoCompanions(partName: String): Bool {
    let (first, second) = headWords(partName)
    padsHead(partName) ||
        (first.startsWith("свеч") && second.startsWith("зажиган")) ||
        first.startsWith("ламп") ||
        (startsWithAny(first, FILTER_KINDS) && second.startsWith("фильтр")) ||
        (first.startsWith("фильтр") && startsWithAny(second, FILTER_KINDS))
}

public func lookupPartSet(partName: String, context: ?CarContext, client: GenAI,
    deadline!: MonoTime = MonoTime.now() + partLookupTimeout()): ?PartSet {
    if (!partSetEnabled() || !geminiConfigured()) {
        return None
    }
    let name = cleanText(partName)
    let descriptor = context?.descriptor ?? ""
    if (name == "" || descriptor == "") {
        return None
    }
    if (let Some(fixed) <- fixedPartSet(name)) {
        return fixed
    }
    if (singlePurchaseHead(name)) {
        return None
    }
    let shadow = JevShadow("part-set")
    match (jevPartSetCount(name, context, shadow)) {
        case Some(1) => return None
        case Some(count) => return PartSet(count, AXLE_PAIR_NOTE)
        case None => ()
    }
    let (parsed, response) = askForLookup(buildPartSetPrompt(name, descriptor), "part_set", name, client, deadline)
    let count = Int64.tryParse(jsonScalar(parsed.get("count"))) ?? 0
    let note = cleanText(jsonText(parsed, "note"))
    let replacedAsSet = match (parsed.get("replacedAsSet")) {
        case Some(flag: JsonBool) => flag.getValue()
        case _ => false
    }
    let accepted = replacedAsSet &&
        count >= 2 && count <= MAX_SET && trustedConfidence(parsed, response) &&
        note.toRuneArray().size <= MAX_SET_NOTE_LENGTH && (note == "" || hasCyrillic(note))
    if (parsed.size() > 0) {
        shadow.settle(if (accepted) { "set-of-${count}" } else { "single" })
    }
    println("[GeminiPartSet] \"${name}\" on ${descriptor} -> ${if (accepted) { "set of ${count}" } else { "not a set" }} " +
        "(confidence=${jsonText(parsed, "confidence")}, grounded=${response.grounded})")
    if (accepted) { PartSet(count, note) } else { None }
}

public func lookupPartCompanions(partName: String, context: ?CarContext, client: GenAI,
    deadline!: MonoTime = MonoTime.now() + partLookupTimeout()): Array<Companion> {
    if (!partCompanionsEnabled() || !geminiConfigured()) {
        return []
    }
    let name = cleanText(partName)
    let descriptor = context?.descriptor ?? ""
    if (name == "" || descriptor == "" || partNeedsNoCompanions(name)) {
        return []
    }
    let shadow = JevShadow("companions")
    if (jevNoCompanionsNeeded(name, shadow)) {
        return []
    }
    let (parsed, response) = askForLookup(buildCompanionsPrompt(name, descriptor), "part_companions", name, client, deadline)
    if (!trustedConfidence(parsed, response)) {
        if (parsed.size() > 0) {
            shadow.settle("none")
        }
        return []
    }
    let companions = jsonObjects(parsed.get("companions")) |>
        map { item: JsonObject => Companion(cleanText(jsonText(item, "name")), cleanText(jsonText(item, "reason"))) } |>
        filter { item: Companion =>
            item.name != "" && item.name.toRuneArray().size <= MAX_COMPANION_NAME_LENGTH && hasCyrillic(item.name) &&
                companionKey(item.name) != companionKey(name) && item.reason.toRuneArray().size <= MAX_COMPANION_REASON_LENGTH
        } |> take(MAX_COMPANIONS_PER_PART) |> collectArray
    shadow.settle(if (companions.isEmpty()) { "none" } else { "some" })
    println("[GeminiPartCompanions] \"${name}\" on ${descriptor} -> ${companions.size} companion(s) " +
        "(confidence=${jsonText(parsed, "confidence")}, grounded=${response.grounded})")
    companions
}

public func prefetchPartSet(db: Db, vin: String, oem: String, partName: String, context: ?CarContext,
    client: GenAI): ?Future<JsonValue> {
    let car = context ?? return None
    if (partName == "" || !partSetEnabled() || isSinglePurchasePart(partName)) {
        return None
    }
    PART_SET_CACHE.prefetch(db, vin, oem, car.cacheKey()) { =>
        lookupPartSet(partName, car, client).map { set: PartSet => (set.toJson() as JsonValue).getOrThrow() } ?? JsonNull()
    }
}

public func readPartSet(db: Db, vin: String, oem: String, wait!: Duration = DEFAULT_LOOKUP_WAIT): ?PartSet {
    if (!partSetEnabled()) {
        return None
    }
    PartSet.fromJson(PART_SET_CACHE.read(db, vin, oem, wait: wait))
}

public func prefetchPartCompanions(db: Db, vin: String, oem: String, partName: String, context: ?CarContext,
    client: GenAI): ?Future<JsonValue> {
    let car = context ?? return None
    if (partName == "" || !partCompanionsEnabled()) {
        return None
    }
    PART_COMPANIONS_CACHE.prefetch(db, vin, oem, car.cacheKey()) { =>
        JsonArray(lookupPartCompanions(partName, car, client) |> map { item: Companion => (item.toJson() as JsonValue).getOrThrow() } |> collectArrayList)
    }
}

public func readPartCompanions(db: Db, vin: String, oem: String, wait!: Duration = DEFAULT_LOOKUP_WAIT): Array<Companion> {
    if (!partCompanionsEnabled()) {
        return []
    }
    companionsFromJson(PART_COMPANIONS_CACHE.read(db, vin, oem, wait: wait))
}

func companionsFromJson(value: JsonValue): Array<Companion> {
    jsonObjects(value) |> map { item: JsonObject => Companion(jsonText(item, "name"), jsonText(item, "reason")) } |>
        filter { item: Companion => item.name != "" } |> collectArray
}

func askForLookup(prompt: String, stage: String, name: String, client: GenAI, deadline: MonoTime): (JsonObject, GenResponse) {
    let request = GenRequest(prompt)
    request.temperature = 0.1
    request.googleSearch = true
    request.deadline = lookupDeadline(deadline, partLookupTimeout()) ?? throw AiError(0, "deadline_exceeded")
    request.meta.put("stage", JsonString(stage))
    request.meta.put("partName", JsonString(name))
    let response = client.generate(request)
    let parsed = try { extractJson(response.text) } catch (_: AiError) { JsonObject() }
    (parsed, response)
}

func padsHead(partName: String): Bool {
    let (first, second) = headWords(partName)
    first.startsWith("колодк") || (first.startsWith("тормозн") && second.startsWith("колодк"))
}

func headWords(partName: String): (String, String) {
    let words = cleanText(partName).toLower().split(" ")
    (words[0], if (words.size > 1) { words[1] } else { "" })
}

func startsWithAny(word: String, prefixes: Array<String>): Bool {
    prefixes |> any { prefix: String => word.startsWith(prefix) }
}

func companionKey(name: String): String {
    cleanText(name).toLower().replace("ё", "е")
}

func isSpecificVehicle(vehicle: String): Bool {
    let fields = vehicle.split("|")
    fields.size >= 3 && fields[0] != "" && fields[1] != "" && fields[2] != ""
}

func partLookupTimeout(): Duration {
    match (Int64.tryParse(getVariable("PART_LOOKUP_TIMEOUT_MS") ?? "")) {
        case Some(millis) where millis > 0 => Duration.millisecond * millis
        case _ => Duration.millisecond * DEFAULT_PART_LOOKUP_MILLIS
    }
}

func lookupRetryDelay(): Duration {
    match (Int64.tryParse(getVariable("PER_CAR_LOOKUP_RETRY_MS") ?? "")) {
        case Some(millis) where millis >= 0 => Duration.millisecond * millis
        case _ => Duration.millisecond * DEFAULT_LOOKUP_RETRY_MILLIS
    }
}

func buildPartSetPrompt(partName: String, descriptor: String): String {
    """
Ты — опытный мастер автосервиса. Клиент покупает деталь для своей машины.
АВТОМОБИЛЬ: ${descriptor}
ДЕТАЛЬ: "${partName}"
Проверь через поиск конструкцию ИМЕННО этого двигателя/автомобиля.
Вопрос: сколько ЕДИНИЦ ПОКУПКИ этой детали нужно, чтобы заменить её правильно, и меняют ли их обычно все сразу?
- Свечи зажигания: по одной на цилиндр, меняют все сразу — для 4-цилиндрового двигателя 4.
- Катушки зажигания (индивидуальные), форсунки: по числу цилиндров, часто меняют все.
- Амортизаторы, пружины, тормозные диски: парой на ось — 2.
- Если деталь уже продаётся комплектом на ось (тормозные колодки — один комплект на ось), то одна покупка уже покрывает замену — это НЕ комплект для вопроса, ответ 1.
- Если деталь одна на машину или меняется по одной (одна сторона, один датчик) — ответ 1.
Ответь СТРОГО одним JSON-объектом, без markdown:
{
  "replacedAsSet": true,
  "count": 4,
  "note": "",
  "confidence": "high"
}
"replacedAsSet" — true только если обычно покупают больше одной единицы этой детали сразу.
"count" — сколько единиц покупки нужно на эту машину (целое число).
"note" — одно предложение клиенту по-русски, на «вы»: почему меняют комплектом и сколько их на его двигателе. Без номеров деталей. Пусто, если replacedAsSet=false.
"confidence" — ровно "high", "medium" или "low".
"""
}

func buildCompanionsPrompt(partName: String, descriptor: String): String {
    """
Ты — опытный мастер автосервиса. Клиент покупает деталь, чтобы поставить её на свою машину.
АВТОМОБИЛЬ: ${descriptor}
ДЕТАЛЬ: "${partName}"
Проверь через поиск, что ещё обязательно нужно при установке этой детали на ЭТОТ автомобиль: ОДНОРАЗОВЫЕ детали, которые старые ставить повторно нельзя или не принято, и специальные расходники, без которых деталь не ставят.
Примеры: для ШРУС (гранаты) — смазка для ШРУС, хомуты пыльника ШРУС, стопорное кольцо, гайка ступицы (если не входят в комплект ШРУС); для амортизатора — опора амортизатора, отбойник с пыльником; для прокладки ГБЦ — болты ГБЦ.
Правила:
- Только то, что продаётся отдельно. Если оно входит в комплект почти у всех производителей — не указывай. Если входит только у некоторых (например смазка, хомуты, гайка ступицы или стопорное кольцо к ШРУС) — укажи, а в "reason" допиши «если нет в комплекте».
- Специальную смазку, без которой деталь не ставят (смазка для ШРУС), указывай. Не указывай инструменты, моторное и трансмиссионное масло, охлаждающую и тормозную жидкость, герметики и работы.
- Одинаковые мелкие детали — одной позицией с количеством в названии, например «Хомуты пыльника ШРУС (2 шт.)».
- Не указывай саму деталь и детали, которые меняют «заодно» по износу, а не из-за установки.
- Для простой детали (свеча зажигания, фильтр, лампа, колодки) ответ — пустой список.
- Максимум ${MAX_COMPANIONS_PER_PART} позиции.
Ответь СТРОГО одним JSON-объектом, без markdown:
{
  "companions": [ { "name": "", "reason": "" } ],
  "confidence": "high"
}
"name" — каталожное название детали по-русски, с указанием места установки (ось, сторона, к чему крепится) и, если есть, вторым названием в скобках. Например «Гайка ступицы передней (гайка приводного вала)», а не просто «Гайка ступицы» — по короткому названию каталог находит не ту деталь.
"reason" — несколько слов по-русски, почему её меняют (например «одноразовая, повторно не ставится»).
"confidence" — ровно "high", "medium" или "low".
"""
}
