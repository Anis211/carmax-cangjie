package carmax_server.parts

import std.collection.*
import std.convert.*
import std.math.*
import std.regex.*
import std.sort.*
import std.time.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.storage.*
import carmax_server.util.*

const MAX_PLAUSIBLE_KM = 500_000.0
const MAX_PLAUSIBLE_MONTHS = 360.0
const MAX_SYMPTOMS = 4
const MAX_SOUNDS = 3
const BAND_FACTOR = 3.0
const EXTRACTION_MAX_TOKENS = 700
const KM_QUANTUM = 1_000
const MONTHS_QUANTUM = 6
const APPROACHING_URGENCY = 0.8
const STEADY_URGENCY = 0.4
const MONTHS_PER_YEAR = 12
let LIFESPAN_TIMEOUT = Duration.second * 30
let SEVERITIES = ["watch", "soon", "stop"]
let LIFESPAN_CONFIDENCES = ["high", "medium", "low"]
let TIERS = ["oe", "premium", "mid", "budget", "unknown"]
let AXES = ["distance", "time"]
let JSON_FENCE = Regex("```json", [IgnoreCase])
let TIER_MULTIPLIERS = [("oe", 1.2), ("premium", 1.2), ("mid", 1.0), ("budget", 0.75), ("unknown", 1.0)]
let PREMIUM_BRANDS = ["bosch", "brembo", "sachs", "bilstein", "ate", "lemforder"]
let OE_BRANDS = ["toyota", "toyota genuine", "hyundai", "hyundai genuine", "vag genuine", "volkswagen genuine"]
let STOP_CAPABLE_FAMILIES = ["front_brake_pads", "rear_brake_pads", "brake_discs", "shock_absorbers", "ball_joints",
    "tie_rod_ends", "control_arm_bushings", "stabilizer_links", "wheel_bearings", "cv_joints_and_boots", "timing_belt",
    "drive_belt", "water_pump", "clutch_kit", "engine_mounts"]
let PAD_STEMS = ["колодк", "kolodk"]
let REAR_STEMS = ["задн", "zadn", "rear"]
let FRONT_STEMS = ["перед", "pered", "front"]
let STATE_LABELS = [("fresh", "По сроку замена не требуется"), ("steady", "По сроку замена не требуется"),
    ("approaching", "Скоро стоит проверить"), ("due", "Пора показать мастеру"), ("overdue", "Расчётный срок вышел")]
let STATE_TONES = [("approaching", "warning"), ("due", "warning"), ("overdue", "danger")]

public class PartFamily {
    PartFamily(public let slug: String, public let labelRu: String, public let kmMin: Int64, public let kmMax: Int64,
        public let monthsMin: Int64, public let monthsMax: Int64, public let ageBound: Bool, public let keywords: Array<String>) {}
}

public let PART_FAMILIES = [
    PartFamily("front_brake_pads", "Передняя тормозная колодка", 30_000, 60_000, 24, 60, false,
        ["тормозн колодк", "колодк", "front brake pad", "perednie kolodki"]),
    PartFamily("rear_brake_pads", "Задняя тормозная колодка", 40_000, 80_000, 36, 72, false,
        ["задн колодк", "rear brake pad", "zadnie kolodki"]),
    PartFamily("brake_discs", "Тормозной диск", 60_000, 120_000, 48, 96, false, ["тормозн диск", "brake disc", "brake rotor"]),
    PartFamily("shock_absorbers", "Амортизатор или стойка", 80_000, 160_000, 60, 120, false,
        ["амортиз", "стойка макферсон", "shock absorber", "strut"]),
    PartFamily("ball_joints", "Шаровая опора", 70_000, 150_000, 60, 120, false, ["шаров", "ball joint", "sharov"]),
    PartFamily("tie_rod_ends", "Рулевой наконечник", 60_000, 120_000, 48, 96, false, ["рулев наконечник", "tie rod end"]),
    PartFamily("control_arm_bushings", "Сайлентблок рычага", 60_000, 120_000, 60, 120, true,
        ["сайлентблок", "втулк рычаг", "control arm bushing"]),
    PartFamily("stabilizer_links", "Стойка стабилизатора", 40_000, 100_000, 36, 84, false,
        ["стойк стабилиз", "линк стабилиз", "stabilizer link", "sway bar link"]),
    PartFamily("wheel_bearings", "Ступичный подшипник", 100_000, 200_000, 72, 144, false,
        ["ступичн подшипник", "подшипник ступиц", "wheel bearing"]),
    PartFamily("cv_joints_and_boots", "ШРУС или его пыльник", 80_000, 160_000, 60, 120, true,
        ["пыльник шрус", "шрус", "гранат", "cv joint", "cv boot"]),
    PartFamily("timing_belt", "Ремень ГРМ", 60_000, 150_000, 48, 84, true, ["ремень грм", "грм", "timing belt"]),
    PartFamily("drive_belt", "Приводной ремень", 50_000, 100_000, 36, 72, true,
        ["ремень генератор", "поликлинов ремень", "приводн ремень", "serpentine belt", "drive belt"]),
    PartFamily("water_pump", "Водяной насос", 80_000, 160_000, 60, 120, true, ["водян насос", "помп", "water pump"]),
    PartFamily("spark_plugs", "Свеча зажигания", 30_000, 100_000, 24, 72, false, ["свеч зажиган", "spark plug"]),
    PartFamily("oil_filter", "Масляный фильтр", 8_000, 15_000, 6, 12, true, ["масл фильтр", "oil filter"]),
    PartFamily("air_filter", "Воздушный фильтр", 15_000, 30_000, 12, 24, true, ["возду фильтр", "air filter"]),
    PartFamily("cabin_filter", "Салонный фильтр", 10_000, 20_000, 6, 18, true, ["салон фильтр", "cabin filter", "pollen filter"]),
    PartFamily("fuel_filter", "Топливный фильтр", 30_000, 60_000, 24, 48, true, ["топлив фильтр", "fuel filter"]),
    PartFamily("battery", "Аккумулятор", 50_000, 100_000, 36, 60, true, ["аккумулятор", "акб", "battery"]),
    PartFamily("clutch_kit", "Комплект сцепления", 100_000, 200_000, 72, 144, false, ["комплект сцеплен", "сцеплен", "clutch kit"]),
    PartFamily("radiator", "Радиатор двигателя", 120_000, 240_000, 96, 180, true,
        ["радиатор охлажден", "радиатор двигател", "радиатор", "radiator"]),
    PartFamily("thermostat", "Термостат", 80_000, 160_000, 60, 120, true, ["термостат", "thermostat"]),
    PartFamily("alternator", "Генератор", 150_000, 250_000, 96, 180, false, ["генератор", "alternator"]),
    PartFamily("starter", "Стартер", 150_000, 250_000, 96, 180, false, ["стартер", "starter"]),
    PartFamily("engine_mounts", "Опора двигателя", 80_000, 160_000, 60, 120, true,
        ["опор двигател", "подушк двигател", "engine mount"]),
    PartFamily("ignition_coils", "Катушка зажигания", 100_000, 200_000, 72, 144, false, ["катушк зажиган", "ignition coil"]),
    PartFamily("oxygen_sensor", "Датчик кислорода", 100_000, 160_000, 84, 144, false,
        ["датчик кислород", "лямбда", "oxygen sensor", "o2 sensor"])
]

class FamilyMatcher {
    FamilyMatcher(let slug: String, let stems: Array<String>, let weight: Int64) {}
}

let FAMILY_MATCHERS: Array<FamilyMatcher> = buildFamilyMatchers()

public class WearNote {
    public WearNote(public let text: String, public let severity: String) {}
}

public class Lifespan {
    public var ok = true
    public var reason = ""
    public var source = ""
    public var family = ""
    public var familyLabel = ""
    public var partName = ""
    public var brand = ""
    public var tier = "unknown"
    public var confidence = "low"
    public var kmMin: ?Int64 = None
    public var kmMax: ?Int64 = None
    public var monthsMin = 0
    public var monthsMax = 0
    public var ageBound = false
    public var axis = "distance"
    public var overview = ""
    public var sounds = ArrayList<WearNote>()
    public var symptoms = ArrayList<WearNote>()
    public var cached = false

    public static func failed(reason: String): Lifespan {
        let result = Lifespan()
        result.ok = false
        result.reason = reason
        result
    }

    public func toJson(): JsonObject {
        let json = JsonObject()
        json.put("ok", JsonBool(ok))
        if (!ok) {
            json.put("reason", JsonString(reason))
            return json
        }
        for ((key, value) in [("source", source), ("family", family), ("family_label", familyLabel), ("part_name", partName),
            ("tier", tier), ("confidence", confidence), ("axis", axis), ("overview", overview)]) {
            json.put(key, JsonString(value))
        }
        json.put("brand", if (brand == "") { JsonNull() } else { JsonString(brand) })
        json.put("min_km", optionalInt(kmMin))
        json.put("max_km", optionalInt(kmMax))
        json.put("months_min", JsonInt(monthsMin))
        json.put("months_max", JsonInt(monthsMax))
        json.put("age_bound", JsonBool(ageBound))
        json.put("sounds", notesJson(sounds))
        json.put("symptoms", notesJson(symptoms))
        json
    }

    public static func fromJson(json: JsonObject): Lifespan {
        let result = Lifespan()
        result.source = jsonText(json, "source")
        result.family = jsonText(json, "family")
        result.familyLabel = jsonText(json, "family_label")
        result.partName = jsonText(json, "part_name")
        result.brand = jsonText(json, "brand")
        result.tier = jsonText(json, "tier")
        result.confidence = jsonText(json, "confidence")
        result.axis = jsonText(json, "axis")
        result.overview = jsonText(json, "overview")
        result.kmMin = Int64.tryParse(jsonScalar(json.get("min_km")))
        result.kmMax = Int64.tryParse(jsonScalar(json.get("max_km")))
        result.monthsMin = Int64.tryParse(jsonScalar(json.get("months_min"))) ?? 0
        result.monthsMax = Int64.tryParse(jsonScalar(json.get("months_max"))) ?? 0
        result.ageBound = jsonTruthy(json.get("age_bound"))
        for ((key, notes) in [("sounds", result.sounds), ("symptoms", result.symptoms)]) {
            for (note in jsonObjects(json.get(key))) {
                notes.add(WearNote(jsonText(note, "text"), jsonText(note, "severity")))
            }
        }
        result.cached = true
        result
    }
}

public class LifespanProgress {
    LifespanProgress(public let elapsedMonths: Float64, public let position: Float64, public let windowStart: Float64,
        public let urgency: Float64, public let state: String, public let remainingMonths: ?Float64,
        public let overrunMonths: ?Float64, public let assumesMileage: Bool) {}

    public prop label: String {
        get() { lifespanLabel(state) }
    }

    public prop tone: String {
        get() { lifespanTone(state) }
    }
}

func optionalInt(value: ?Int64): JsonValue {
    match (value) {
        case Some(number) => JsonInt(number)
        case None => JsonNull()
    }
}

func notesJson(notes: ArrayList<WearNote>): JsonArray {
    JsonArray(notes |> map { note: WearNote =>
        let json = JsonObject()
        json.put("text", JsonString(note.text))
        json.put("severity", JsonString(note.severity))
        (json as JsonValue).getOrThrow()
    } |> collectArrayList)
}

func lifespanTokens(value: String): Array<String> {
    let words = ArrayList<String>()
    let current = StringBuilder()
    for (r in value.toLower().toRuneArray()) {
        if (r.isLetter() || r.isNumber()) {
            current.append(if (r == r'ё') { r'е' } else { r })
        } else if (current.size > 0) {
            words.add(current.toString())
            current.reset()
        }
    }
    if (current.size > 0) {
        words.add(current.toString())
    }
    words.toArray()
}

func buildFamilyMatchers(): Array<FamilyMatcher> {
    let matchers = ArrayList<FamilyMatcher>()
    for (family in PART_FAMILIES) {
        for (keyword in family.keywords) {
            let stems = lifespanTokens(keyword)
            sort(stems, by: { a: String, b: String => b.toRuneArray().size.compare(a.toRuneArray().size) }, stable: true)
            let weight = stems |> map { stem: String => stem.toRuneArray().size } |> fold(0) { total: Int64, size: Int64 => total + size }
            matchers.add(FamilyMatcher(family.slug, stems, weight))
        }
    }
    let ordered = matchers.toArray()
    sort(ordered, by: { a: FamilyMatcher, b: FamilyMatcher =>
        if (a.weight != b.weight) {
            b.weight.compare(a.weight)
        } else if (a.slug != b.slug) {
            a.slug.compare(b.slug)
        } else {
            String.join(a.stems, delimiter: " ").compare(String.join(b.stems, delimiter: " "))
        }
    }, stable: true)
    ordered
}

func keywordMatches(stems: Array<String>, tokens: Array<String>): Bool {
    let claimed = Array<Bool>(tokens.size, repeat: false)
    for (stem in stems) {
        var found = false
        for (i in 0..tokens.size where !found && !claimed[i] && tokens[i].startsWith(stem)) {
            claimed[i] = true
            found = true
        }
        if (!found) {
            return false
        }
    }
    true
}

func hasStem(tokens: Array<String>, stems: Array<String>): Bool {
    tokens |> any { token: String => stems |> any { stem: String => token.startsWith(stem) } }
}

public func classifyPartFamily(partName: String): ?PartFamily {
    let tokens = lifespanTokens(partName)
    if (tokens.size == 0) {
        return None
    }
    let mentionsPads = hasStem(tokens, PAD_STEMS) || (tokens.contains("brake") && hasStem(tokens, ["pad"]))
    let slug = if (mentionsPads) {
        if (hasStem(tokens, REAR_STEMS)) { "rear_brake_pads" } else { "front_brake_pads" }
    } else {
        (FAMILY_MATCHERS |> filter { m: FamilyMatcher => keywordMatches(m.stems, tokens) } |> first)?.slug ?? return None
    }
    PART_FAMILIES |> filter { family: PartFamily => family.slug == slug } |> first
}

public func resolveBrandTier(brandName: String): String {
    let folded = StringBuilder()
    var pendingSpace = false
    for (r in brandName.toLower().toRuneArray()) {
        let plain = match (r) {
            case 'ä' | 'á' | 'à' | 'â' => r'a'
            case 'ö' | 'ó' | 'ò' | 'ô' => r'o'
            case 'ü' | 'ú' | 'ù' | 'û' => r'u'
            case 'é' | 'è' | 'ê' | 'ë' => r'e'
            case _ => r
        }
        if (plain.isLetter() || plain.isNumber()) {
            if (pendingSpace && folded.size > 0) {
                folded.append(r' ')
            }
            folded.append(plain)
            pendingSpace = false
        } else {
            pendingSpace = true
        }
    }
    let normalized = folded.toString()
    if (OE_BRANDS.contains(normalized)) {
        "oe"
    } else if (PREMIUM_BRANDS.contains(normalized)) {
        "premium"
    } else {
        "unknown"
    }
}

func roundRange(minimum: Int64, maximum: Int64, multiplier: Float64, quantum: Int64): (Int64, Int64) {
    let scaled = { value: Int64 => max(quantum, Int64(floor(Float64(value) * multiplier / Float64(quantum) + 0.5)) * quantum) }
    let low = scaled(minimum)
    let high = scaled(maximum)
    if (high > low) { (low, high) } else { (low, low + quantum) }
}

public func baselinePartLifespan(partName: String, brandTier!: String = "unknown"): ?Lifespan {
    let family = classifyPartFamily(partName) ?? return None
    let (tier, multiplier) = (TIER_MULTIPLIERS |> filter { entry: (String, Float64) => entry[0] == brandTier } |> first) ??
        ("unknown", 1.0)
    let (kmMin, kmMax) = roundRange(family.kmMin, family.kmMax, multiplier, KM_QUANTUM)
    let (monthsMin, monthsMax) = roundRange(family.monthsMin, family.monthsMax, multiplier, MONTHS_QUANTUM)
    let result = Lifespan()
    result.source = "baseline"
    result.family = family.slug
    result.familyLabel = family.labelRu
    result.tier = tier
    result.kmMin = kmMin
    result.kmMax = kmMax
    result.monthsMin = monthsMin
    result.monthsMax = monthsMax
    result.ageBound = family.ageBound
    result.axis = if (family.ageBound) { "time" } else { "distance" }
    result.overview = "Обычно ресурс детали типа «${family.labelRu}» укладывается в " +
        "${groupThousands(kmMin)}-${groupThousands(kmMax)} км или ${monthsMin}-${monthsMax} мес. " +
        "Это типичный ориентир по категории, а не оценка для конкретного бренда."
    result
}

public func buildLifespanPrompt(partName: String, brand: String, carLabel: String, mileage: ?Int64, familyLabel: String): String {
    let familyLine = if (familyLabel == "") { "" } else { "ТИП ДЕТАЛИ: ${familyLabel}\n" }
    let carLine = if (carLabel == "") { "" } else { "АВТОМОБИЛЬ: ${carLabel}\n" }
    let mileageLine = match (mileage) {
        case Some(km) where km > 0 => "ПРОБЕГ АВТОМОБИЛЯ: ${km} км\n"
        case _ => ""
    }
    """
Найди в интернете данные о ресурсе этой автозапчасти и о признаках её износа.
ДЕТАЛЬ: ${partName}
${familyLine}БРЕНД: ${brand |> orDefault("неизвестен")}
${carLine}${mileageLine}
Отвечай строго про этот тип детали. Если название можно понять двумя способами,
опирайся на указанный тип, а не на своё предположение.
Ответь обычным текстом на русском, по пунктам:
1) РЕСУРС: типичный ресурс такой детали в километрах пробега (диапазон "от-до")
   и в месяцах эксплуатации (диапазон "от-до").
2) КЛАСС БРЕНДА: к какому классу относится этот бренд: оригинал (oe),
   премиум (premium), средний (mid), бюджетный (budget). Если бренд незнаком,
   напиши "unknown".
3) ПОПРАВКА: как класс бренда сдвигает ресурс относительно среднего по типу
   детали.
4) ЗВУКИ: какие звуки издаёт машина, когда эта деталь изношена или близка к
   выходу из строя. Опиши каждый звук так, как его слышит водитель, и укажи,
   когда он появляется (при торможении, на кочках, при повороте, на скорости).
5) ПОВЕДЕНИЕ: как меняется поведение автомобиля при износе этой детали:
   вибрация, увод, увеличенный тормозной путь, раскачка, течь, запах.
6) СРОЧНОСТЬ: для каждого звука и каждого признака укажи одно слово:
   "watch" (можно наблюдать), "soon" (заменить в ближайшее время),
   "stop" (эксплуатация опасна).
7) ГЛАВНЫЙ ФАКТОР: что в первую очередь изнашивает эту деталь — пробег
   ("distance") или время и старение материала ("time").
8) УВЕРЕННОСТЬ: high, medium или low, в зависимости от того, насколько
   согласованы найденные источники.
Правила. Не выдумывай цифры: если по этому бренду достоверных данных нет,
опирайся на тип детали и честно понизь уверенность до low. Не указывай
артикулы, каталожные номера и названия магазинов. Не используй markdown.
"""
}

public func buildExtractionPrompt(groundedText: String): String {
    """
Преобразуй текст ниже в JSON. Используй ТОЛЬКО то, что есть в тексте.
Если какого-то значения в тексте нет, поставь null. Ничего не додумывай.
Схема:
{
  "kmMin": число или null,
  "kmMax": число или null,
  "monthsMin": число или null,
  "monthsMax": число или null,
  "tier": "oe" | "premium" | "mid" | "budget" | "unknown",
  "axis": "distance" | "time",
  "confidence": "high" | "medium" | "low",
  "overview": "1-2 предложения о ресурсе этой детали, простым языком",
  "sounds": [{ "text": "описание звука", "severity": "watch" | "soon" | "stop" }],
  "symptoms": [{ "text": "описание поведения машины", "severity": "watch" | "soon" | "stop" }]
}
Ответь только JSON, без пояснений и без markdown-ограждений.
Убери из всех строк артикулы, каталожные номера и названия магазинов.
ТЕКСТ:
\"\"\"
${groundedText}
\"\"\"
"""
}

public func parseLifespanJson(raw: String): ?JsonObject {
    if (raw.trimAscii() == "") {
        return None
    }
    let text = JSON_FENCE.replaceAll(CITATION_MARKS.replaceAll(raw, ""), "").replace("```", "").trimAscii()
    let start = text.indexOf("{") ?? return None
    let end = text.lastIndexOf("}") ?? return None
    if (end <= start) {
        return None
    }
    try {
        match (JsonValue.fromStr(text[start..end + 1])) {
            case object: JsonObject => object
            case _ => None
        }
    } catch (_: Exception) {
        None
    }
}

func jsonNumber(value: ?JsonValue): ?Float64 {
    match (value) {
        case Some(number: JsonInt) => Float64(number.getValue())
        case Some(number: JsonFloat) => number.getValue()
        case Some(text: JsonString) => Float64.tryParse(text.getValue().trimAscii())
        case _ => None
    }
}

func finiteRange(low: ?Float64, high: ?Float64, ceiling: Float64): ?(Int64, Int64) {
    let from = low ?? return None
    let to = high ?? return None
    if (from <= 0.0 || to <= 0.0 || from > to || to > ceiling) {
        return None
    }
    (Int64(floor(from + 0.5)), Int64(floor(to + 0.5)))
}

func oneOf(value: ?JsonValue, allowed: Array<String>, fallback: String): String {
    let normalized = jsonScalar(value).toLower()
    if (allowed.contains(normalized)) { normalized } else { fallback }
}

public func cappedSeverity(severity: String, family: String): String {
    let value = if (SEVERITIES.contains(severity.trimAscii().toAsciiLower())) { severity.trimAscii().toAsciiLower() } else { "watch" }
    if (value != "stop" || STOP_CAPABLE_FAMILIES.contains(family)) { value } else { "soon" }
}

func safeNotes(list: ?JsonValue, limit: Int64, family: String): ArrayList<WearNote> {
    let notes = ArrayList<WearNote>()
    if (let Some(items: JsonArray) <- list) {
        for (item in items.getItems()) {
            let (raw, severity) = match (item) {
                case entry: JsonObject => (jsonScalar(entry.get("text")), jsonScalar(entry.get("severity")))
                case text: JsonString => (text.getValue(), "")
                case _ => ("", "")
            }
            let text = sanitizeClientText(raw.trimAscii())
            if (text != "" && notes.size < limit) {
                notes.add(WearNote(text, cappedSeverity(severity, family)))
            }
        }
    }
    notes
}

public func normalizeLifespanResult(parsed: JsonObject, partName: String, brand: String, familyAxis!: ?String = None,
    family!: String = ""): ?Lifespan {
    let months = finiteRange(jsonNumber(parsed.get("monthsMin")), jsonNumber(parsed.get("monthsMax")), MAX_PLAUSIBLE_MONTHS) ??
        return None
    let overview = sanitizeClientText(jsonScalar(parsed.get("overview")))
    if (overview == "") {
        return None
    }
    let km = finiteRange(jsonNumber(parsed.get("kmMin")), jsonNumber(parsed.get("kmMax")), MAX_PLAUSIBLE_KM)
    let result = Lifespan()
    result.source = "ai"
    result.partName = partName
    result.brand = brand
    result.tier = oneOf(parsed.get("tier"), TIERS, "unknown")
    result.confidence = oneOf(parsed.get("confidence"), LIFESPAN_CONFIDENCES, "low")
    result.kmMin = km.map { range: (Int64, Int64) => range[0] }
    result.kmMax = km.map { range: (Int64, Int64) => range[1] }
    result.monthsMin = months[0]
    result.monthsMax = months[1]
    result.axis = familyAxis ?? oneOf(parsed.get("axis"), AXES, "distance")
    result.ageBound = result.axis == "time"
    result.overview = overview
    result.sounds = safeNotes(parsed.get("sounds"), MAX_SOUNDS, family)
    result.symptoms = safeNotes(parsed.get("symptoms"), MAX_SYMPTOMS, family)
    result
}

public func withinBaselineBand(candidate: Lifespan, baseline: ?Lifespan): Bool {
    let base = baseline ?? return true
    let toFloat = { value: ?Int64 => Float64(value ?? 0) }
    midpointRatioInBand(Float64(candidate.monthsMin), Float64(candidate.monthsMax), Float64(base.monthsMin),
        Float64(base.monthsMax)) &&
        midpointRatioInBand(toFloat(candidate.kmMin), toFloat(candidate.kmMax), toFloat(base.kmMin), toFloat(base.kmMax))
}

func midpointRatioInBand(low: Float64, high: Float64, baseLow: Float64, baseHigh: Float64): Bool {
    let mid = (low + high) / 2.0
    let baseMid = (baseLow + baseHigh) / 2.0
    if (mid <= 0.0 || baseMid <= 0.0) {
        return true
    }
    let ratio = mid / baseMid
    ratio >= 1.0 / BAND_FACTOR && ratio <= BAND_FACTOR
}

public func estimatePartLifespan(partName: String, client: GenAI, extractor: ?GenAI, brand!: String = "",
    carLabel!: String = "", mileage!: ?Int64 = None, deadline!: MonoTime = MonoTime.now() + LIFESPAN_TIMEOUT): Lifespan {
    let name = partName.trimAscii()
    if (name == "") {
        return Lifespan.failed("no_part_name")
    }
    let tier = resolveBrandTier(brand)
    let baseline = baselinePartLifespan(name, brandTier: tier)
    let fallback = match (baseline) {
        case Some(found) =>
            found.partName = name
            found.brand = brand
            found
        case None => Lifespan.failed("unknown_part")
    }
    let chat = extractor ?? return fallback
    if (!geminiConfigured() || MonoTime.now() >= deadline) {
        return fallback
    }
    let request = GenRequest(buildLifespanPrompt(name, brand, carLabel, mileage, baseline.map { b: Lifespan => b.familyLabel } ?? ""))
    request.temperature = 0.1
    request.googleSearch = true
    request.deadline = deadline
    request.meta.put("stage", JsonString("part_lifespan"))
    let grounded = try { client.generate(request).text.trimAscii() } catch (e: Exception) {
        println("[GeminiLifespan] grounded lookup failed for ${name} (${e.message})")
        return fallback
    }
    if (grounded == "") {
        return fallback
    }
    let extraction = GenRequest(buildExtractionPrompt(grounded))
    extraction.maxOutputTokens = EXTRACTION_MAX_TOKENS
    let extracted = try { chat.generate(extraction).text } catch (e: Exception) {
        println("[GeminiLifespan] extraction pass failed for ${name} (${e.message})")
        return fallback
    }
    let normalized = parseLifespanJson(extracted).flatMap { parsed: JsonObject =>
        normalizeLifespanResult(parsed, name, brand, familyAxis: baseline.map { b: Lifespan => b.axis },
            family: baseline.map { b: Lifespan => b.family } ?? "")
    }
    let estimate = match (normalized) {
        case Some(found) => found
        case None =>
            println("[GeminiLifespan] unusable extraction for ${name}")
            return fallback
    }
    if (!withinBaselineBand(estimate, baseline)) {
        println("[GeminiLifespan] rejected out-of-band estimate for ${name}: ${estimate.monthsMin}-${estimate.monthsMax} mo")
        return fallback
    }
    if (tier != "unknown") {
        estimate.tier = tier
    }
    if (baseline.isNone()) {
        estimate.confidence = "low"
    }
    estimate
}

func lifespanCacheKey(context: CarContext, partName: String, brand: String): String {
    "part:lifespan:${context.cacheKey()}:${freeText(brand) |> orDefault("-")}:${freeText(partName)}"
}

public func readLifespanCache(db: Db, context: CarContext, partName: String, brand: String): ?Lifespan {
    if (freeText(partName) == "") {
        return None
    }
    readAiCache(db, lifespanCacheKey(context, partName, brand)).map { hit: JsonObject => Lifespan.fromJson(hit) }
}

public func writeLifespanCache(db: Db, context: CarContext, partName: String, brand: String, result: Lifespan): Unit {
    if (result.ok && result.source == "ai" && freeText(partName) != "") {
        writeAiCache(db, lifespanCacheKey(context, partName, brand), result.toJson(), ttlVariable: "PART_LIFESPAN_CACHE_TTL_SECONDS")
    }
}

public func lifespanProgress(estimate: Lifespan, elapsedMonths: ?Float64): ?LifespanProgress {
    if (!estimate.ok || estimate.monthsMin <= 0 || estimate.monthsMax < estimate.monthsMin) {
        return None
    }
    let elapsed = max(0.0, elapsedMonths ?? return None)
    let low = Float64(estimate.monthsMin)
    let high = Float64(estimate.monthsMax)
    let urgency = elapsed / low
    let state = if (elapsed > high) {
        "overdue"
    } else if (urgency >= 1.0) {
        "due"
    } else if (urgency >= APPROACHING_URGENCY) {
        "approaching"
    } else if (urgency >= STEADY_URGENCY) {
        "steady"
    } else {
        "fresh"
    }
    LifespanProgress(elapsed, min(1.0, max(0.0, elapsed / high)), min(1.0, low / high), urgency, state,
        if (elapsed >= low) { None } else { low - elapsed }, if (elapsed > high) { elapsed - high } else { None },
        estimate.axis != "time")
}

public func lifespanLabel(state: String): String {
    (STATE_LABELS |> filter { entry: (String, String) => entry[0] == state } |> first)?[1] ?? "Оценка недоступна"
}

public func lifespanTone(state: String): String {
    (STATE_TONES |> filter { entry: (String, String) => entry[0] == state } |> first)?[1] ?? "neutral"
}

public func formatMonthsRu(value: Float64): String {
    let months = max(0, Int64(floor(value + 0.5)))
    if (months < 1) {
        return "меньше месяца"
    }
    let years = months / MONTHS_PER_YEAR
    let rest = months % MONTHS_PER_YEAR
    let parts = ArrayList<String>()
    if (years > 0) {
        parts.add("${years} ${ruPlural(years, "год", "года", "лет")}")
    }
    if (rest > 0) {
        parts.add("${rest} ${ruPlural(rest, "месяц", "месяца", "месяцев")}")
    }
    String.join(parts.toArray(), delimiter: " ")
}
