package carmax_server.services

import std.collection.*
import std.convert.*
import std.regex.*
import std.time.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.http.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

public const RESERVATION_TOOL = "make_reservation"
public const REPAIR_BOX_CAPACITY = 4
const DEFAULT_BOOKING_HOURS = 1.0
const MAX_BOOKING_HOURS = 8.0
const MINUTES_IN_HOUR = 60
const MINUTES_IN_DAY = 1440
const UNBOOKED_ORDER_DAYS = 60
const MAX_SERVICE_TYPES = 6
const MIN_PLATE_CHARS = 5
const MAX_PLATE_CHARS = 10
const MAX_PLATE_FRAGMENT_CHARS = 4
const MAX_PLATE_FRAGMENT_WORDS = 3
const LATEST_PM_GUESS = 6
const HALF_DAY = 12
let STAGE_TAG = Regex("\\[SYSTEM_META:\\s*reservation_stage=\"(?:date|vehicle)\"\\]")
let ORDER_ID_TAG = Regex("\\[SYSTEM_META:\\s*order_id=\"[^\"]+\"\\]")
let PLATE_REQUEST = Regex("государственн${LETTER}*\\s+номер|гос\\.?\\s*номер|номер\\s+автомобиля|licen(?:c|s)e\\s*plate|" +
    "plate\\s*number|мемлекеттік\\s+н${LETTER}*мір")
let DATE_OR_TIME_REQUEST = Regex("(?:как${LETTER}*|желаем${LETTER}*|удобн${LETTER}*)\\s+дат${LETTER}*|как(?:ого|ое)\\s+числ${LETTER}*|" +
    "дат${LETTER}*\\s+(?:визита|записи|приема|приёма)|во\\s+сколько|как${LETTER}*\\s+время|начал${LETTER}*\\s+визита|" +
    "удобн${LETTER}*\\s+время|котор${LETTER}*\\s+час|when\\s+(?:would\\s+you\\s+like|can\\s+you|works?)|what\\s+(?:date|time)|" +
    "which\\s+(?:date|time)|start\\s+time|қай\\s+к(?:ү|у)ні|қандай\\s+к(?:ү|у)н|қай\\s+уақытта|сағат\\s+неше")
let DATE_ISH_REPLY = Regex("сегодня|завтра|послезавтра|понедельник|вторник|сред(?:а|у)|четверг|пятниц(?:а|у)|суббот(?:а|у)|" +
    "воскресенье|today|tomorrow|monday|tuesday|wednesday|thursday|friday|saturday|sunday|бүгін|ертең|\\d{4}-\\d{2}-\\d{2}|" +
    "(?:^|[^0-9])\\d{1,2}(?:\\.|/)\\d{1,2}(?:$|[^0-9])|\\d{1,2}\\s*(?:январ|феврал|март|апрел|ма(?:й|я)|июн|июл|август|" +
    "сентябр|октябр|ноябр|декабр)")
let EXPLICIT_TIME = Regex("\\d{1,2}(?::|\\.)\\d{2}")
let BARE_HOUR = Regex("(?:^|\\s|,)(?:в|к|at)\\s*\\d{1,2}\\s*(?:ч(?:ас(?:ов|а)?)?\\.?)?(?:$|\\s|,|\\.|!|\\?)")
let PERIOD_WORD = Regex("утра|дня|вечера|ночи|a\\.?m\\.?|p\\.?m\\.?")
let PLATE_STOP_FRAGMENTS = ["бокс", "бокc", "бокса", "боксе", "боксу", "box", "no", "№"]
let PLATE_CONFUSABLES = HashMap<Rune, Rune>([(r'А', r'A'), (r'В', r'B'), (r'Е', r'E'), (r'К', r'K'), (r'М', r'M'),
    (r'Н', r'H'), (r'О', r'O'), (r'Р', r'P'), (r'С', r'C'), (r'Т', r'T'), (r'У', r'Y'), (r'Х', r'X')])
let WORK_RULES: Array<(String, String, String)> = [
    ("(?:колодк)", "Замена тормозных колодок", "Brake Systems"),
    ("(?:тормозн${LETTER}*\\s+диск|диск${LETTER}*\\s+тормозн)", "Замена тормозных дисков", "Brake Systems"),
    ("(?:тормоз|суппорт|барабан)", "Ремонт тормозной системы", "Brake Systems"),
    ("(?:масл${LETTER}*\\s+фильтр|фильтр${LETTER}*\\s+масл|моторн${LETTER}*\\s+масл)", "Замена масла и масляного фильтра",
        "General Maintenance"),
    ("(?:воздушн${LETTER}*\\s+фильтр|фильтр${LETTER}*\\s+воздушн)", "Замена воздушного фильтра", "General Maintenance"),
    ("(?:салонн${LETTER}*\\s+фильтр|фильтр${LETTER}*\\s+салон)", "Замена салонного фильтра", "General Maintenance"),
    ("(?:топливн${LETTER}*\\s+фильтр|фильтр${LETTER}*\\s+топливн)", "Замена топливного фильтра", "General Maintenance"),
    ("(?:свеч)", "Замена свечей зажигания", "Engine Diagnostics"),
    ("(?:катушк${LETTER}*\\s+зажиган|модул${LETTER}*\\s+зажиган)", "Замена катушки зажигания", "Engine Diagnostics"),
    ("(?:ремен|ремн|ролик|натяжител|цеп${LETTER}*\\s+грм|грм)", "Замена ремня привода и роликов", "General Maintenance"),
    ("(?:сцеплен|корзин${LETTER}*\\s+сцеплен|выжимн)", "Замена сцепления", "General Maintenance"),
    ("(?:амортизатор|стойк${LETTER}*\\s+амортизатор|пружин|отбойник)", "Замена амортизаторов", "General Maintenance"),
    ("(?:рычаг|шаров${LETTER}*\\s+опор|сайлентблок|стабилизатор|втулк${LETTER}*\\s+стабилизатор|подвеск)", "Ремонт ходовой части",
        "General Maintenance"),
    ("(?:рулев|рейк|наконечник${LETTER}*\\s+рулев|тяг${LETTER}*\\s+рулев|гур)", "Ремонт рулевого управления", "General Maintenance"),
    ("(?:ступиц|подшипник${LETTER}*\\s+ступиц)", "Замена ступичного подшипника", "General Maintenance"),
    ("(?:шрус|пыльник|привод${LETTER}*\\s+вал|полуос)", "Ремонт приводов", "General Maintenance"),
    ("(?:подушк${LETTER}*\\s+двигател|опор${LETTER}*\\s+двигател|подушк${LETTER}*\\s+кпп)", "Замена опор двигателя",
        "General Maintenance"),
    ("(?:радиатор|помп|термостат|антифриз|патрубок|охлажден)", "Ремонт системы охлаждения", "General Maintenance"),
    ("(?:аккумулятор|акб)", "Замена аккумулятора", "General Maintenance"),
    ("(?:генератор|стартер|реле|предохранител)", "Ремонт электрооборудования", "Engine Diagnostics"),
    ("(?:датчик|лямбд)", "Диагностика и замена датчика", "Engine Diagnostics"),
    ("(?:глушител|катализатор|выхлоп|резонатор|гофр)", "Ремонт выхлопной системы", "General Maintenance"),
    ("(?:фар|фонар|лампа|лампочк|птф)", "Замена элементов освещения", "General Maintenance"),
    ("(?:щетк${LETTER}*\\s+стеклоочистител|дворник|стеклоочистител)", "Замена щёток стеклоочистителя", "General Maintenance"),
    ("(?:прокладк|сальник|маслосъемн)", "Замена прокладок и сальников", "General Maintenance"),
    ("(?:фильтр)", "Замена фильтра", "General Maintenance")]
let WORK_PATTERNS = WORK_RULES |> map { rule: (String, String, String) => Regex("(?:^|\\s|\\(|«|\"|,)${rule[0]}") } |>
    collectArray

public func isAwaitingReservationSlot(lastAssistant: String): Bool {
    let text = lower(lastAssistant)
    PLATE_REQUEST.find(text).isSome() || DATE_OR_TIME_REQUEST.find(text).isSome()
}

public func looksLikeDateReply(text: String): Bool {
    DATE_ISH_REPLY.find(lower(text)).isSome()
}

public func readReservationStage(lastAssistant: String): String {
    let found = STAGE_TAG.find(lastAssistant) ?? return ""
    let whole = lastAssistant[found.matchPosition().start..found.matchPosition().end]
    if (whole.contains("\"date\"")) { "date" } else { "vehicle" }
}

public func reservationStageTag(stage: String): String {
    "[SYSTEM_META: reservation_stage=\"${stage}\"]"
}

func twoDigits(value: Int64): String {
    if (value < 10) { "0${value}" } else { "${value}" }
}

func numberAt(text: String, start: Int64): (Int64, Int64) {
    let runes = text.toRuneArray()
    var index = start
    while (index < runes.size && !runes[index].isAsciiNumber()) {
        index++
    }
    var value = 0
    while (index < runes.size && runes[index].isAsciiNumber()) {
        value = value * 10 + Int64(UInt32(runes[index]) - UInt32(r'0'))
        index++
    }
    (value, index)
}

public func resolveSpokenTime(raw: String): ?String {
    let text = lower(raw.trimAscii())
    if (text == "") {
        return None
    }
    if (let Some(found) <- EXPLICIT_TIME.find(text)) {
        let piece = text[found.matchPosition().start..found.matchPosition().end]
        let (hour, after) = numberAt(piece, 0)
        let (minute, _) = numberAt(piece, after + 1)
        if (hour <= 23 && minute <= 59) {
            return "${twoDigits(hour)}:${twoDigits(minute)}"
        }
    }
    let bare = BARE_HOUR.find(text) ?? return None
    let piece = text[bare.matchPosition().start..bare.matchPosition().end]
    var (hour, _) = numberAt(piece, 0)
    if (hour > 23) {
        return None
    }
    if (let Some(period) <- PERIOD_WORD.find(text[bare.matchPosition().end..])) {
        let word = period.matchString()
        let base = hour % HALF_DAY
        hour = if (word.startsWith("веч") || word.startsWith("дня") || word.startsWith("p")) { base + HALF_DAY } else { base }
    } else if (hour >= 1 && hour <= LATEST_PM_GUESS && hour + HALF_DAY >= OPEN_HOUR && hour + HALF_DAY <= CLOSE_HOUR) {
        hour += HALF_DAY
    }
    "${twoDigits(hour)}:00"
}

public func normalizeLicencePlate(value: String): (String, Bool) {
    let canonical = StringBuilder()
    var valid = false
    var bad = false
    for (r in value.toUpper().toRuneArray()) {
        if (r.isWhiteSpace() || r == r'.' || r == r'-' || r == r'/') {
            continue
        }
        let mapped = PLATE_CONFUSABLES.get(r) ?? r
        if (mapped.isAsciiUpperCase() || mapped.isAsciiNumber()) {
            canonical.append(mapped)
            valid = true
        } else {
            bad = true
        }
    }
    let plate = canonical.toString()
    let runes = plate.toRuneArray()
    let shaped = (runes |> any { r: Rune => r.isAsciiUpperCase() }) && (runes |> any { r: Rune => r.isAsciiNumber() }) &&
        plate.size >= MIN_PLATE_CHARS && plate.size <= MAX_PLATE_CHARS
    (plate, valid && !bad && shaped)
}

func isPlateFragment(word: String): Bool {
    let runes = word.toRuneArray()
    runes.size >= 1 && runes.size <= MAX_PLATE_FRAGMENT_CHARS && (runes |> all { r: Rune => r.isLetter() || r.isAsciiNumber() }) &&
        !PLATE_STOP_FRAGMENTS.contains(lower(word))
}

func fragmentKind(word: String): String {
    let runes = word.toRuneArray()
    if (runes |> all { r: Rune => r.isAsciiNumber() }) {
        "digit"
    } else if (runes |> all { r: Rune => r.isLetter() }) {
        "letter"
    } else {
        "mixed"
    }
}

func betterPlate(candidate: String, best: String): Bool {
    let runes = candidate.toRuneArray()
    (runes |> any { r: Rune => r.isAsciiNumber() }) && (runes |> any { r: Rune => r.isLetter() }) &&
        runes.size > best.toRuneArray().size
}

public func extractPlateToken(text: String): String {
    let words = text.trimAscii().split(" ", removeEmpty: true) |> map { word: String => trimChars(word, "", ".,;:!?") } |>
        collectArray
    var best = ""
    for (word in words where betterPlate(word, best)) {
        best = word
    }
    for (start in 0..words.size) {
        if (!isPlateFragment(words[start]) || fragmentKind(words[start]) == "mixed") {
            continue
        }
        var previous = fragmentKind(words[start])
        var joined = words[start]
        var end = start + 1
        while (end < words.size && end - start < MAX_PLATE_FRAGMENT_WORDS && isPlateFragment(words[end])) {
            let current = fragmentKind(words[end])
            if (current == "mixed" || current == previous) {
                break
            }
            joined += words[end]
            previous = current
            if (betterPlate(joined, best)) {
                best = joined
            }
            end++
        }
    }
    best
}

public func resolveBookingHours(value: ?JsonValue): Float64 {
    let hours = numeric(value ?? JsonNull())
    if (hours.isNaN() || hours <= 0.0) { DEFAULT_BOOKING_HOURS } else { min(MAX_BOOKING_HOURS, max(DEFAULT_BOOKING_HOURS, hours)) }
}

public func bookingMinutes(value: String): ?Int64 {
    let parts = value.trimAscii().split(":")
    if (parts.size < 2 || parts.size > 3 || parts[0].size < 1 || parts[0].size > 2 || parts[1].size != 2) {
        return None
    }
    let hours = Int64.tryParse(parts[0]) ?? return None
    let minutes = Int64.tryParse(parts[1]) ?? return None
    if (hours > 23 || minutes > 59) { None } else { hours * MINUTES_IN_HOUR + minutes }
}

func clockText(minutes: Int64): String {
    "${twoDigits(minutes / MINUTES_IN_HOUR)}:${twoDigits(minutes % MINUTES_IN_HOUR)}"
}

public func addHoursToTime(time: String, hours: Float64): String {
    let start = bookingMinutes(time) ?? 0
    let total = ((start + Int64(hours * Float64(MINUTES_IN_HOUR) + 0.5)) % MINUTES_IN_DAY + MINUTES_IN_DAY) % MINUTES_IN_DAY
    clockText(total)
}

public func isCalendarDate(value: String): Bool {
    if (value.size != 10) {
        return false
    }
    try {
        DateTime.parse(value, "yyyy-MM-dd")
        true
    } catch (_: Exception) {
        false
    }
}

public class SlotCheck {
    public SlotCheck(public let ok: Bool, public let code: String, public let reason: String, public let suggestedDate: String,
        public let suggestedTime: String) {}
}

public func checkBookingSlot(date: String, time: String, clock: BusinessClock): SlotCheck {
    let suggestedDate = if (clock.earliestToday.isSome()) { clock.date } else { clock.tomorrow }
    let suggestedTime = clock.earliestToday ?? clock.openTime
    let fail = { code: String, reason: String => SlotCheck(false, code, reason, suggestedDate, suggestedTime) }
    if (!isCalendarDate(date)) {
        return fail("invalid_date", "\"${date}\" is not a real calendar day. Ask the customer which day they want, and pass it as " +
            "YYYY-MM-DD in ${clock.timeZone}.")
    }
    if (date < clock.date) {
        return fail("past_date", "${date} has already been and gone -- today is ${clock.date} (${clock.time} ${clock.offset}). A " +
            "booking can never be placed in the past.")
    }
    let isToday = date == clock.date
    match (bookingMinutes(time)) {
        case None where isToday && clock.earliestToday.isNone() => fail("day_over", "Nothing can start today any more -- it is " +
            "${clock.time} ${clock.offset} and the last slot of the day starts at ${twoDigits(CLOSE_HOUR - 1)}:00. Offer the next " +
            "day instead.")
        case None => SlotCheck(true, "needs_time", "", suggestedDate, suggestedTime)
        case Some(minutes) where isToday && minutes < clock.minutes => fail("past_time", "${time} today has already passed -- it " +
            "is ${clock.time} ${clock.offset} right now. A booking can never be placed in the past.")
        case Some(_) => SlotCheck(true, "bookable", "", suggestedDate, suggestedTime)
    }
}

public func validateBookingWindow(start: String, end: String): ?String {
    let from = bookingMinutes(start) ?? return "Invalid time format. Please use HH:mm (e.g., 14:30)."
    let to = bookingMinutes(end) ?? return "Invalid time format. Please use HH:mm (e.g., 14:30)."
    if (to <= from) {
        return "End time must be after start time."
    }
    if (from < OPEN_HOUR * MINUTES_IN_HOUR) {
        return "We open at 9:00. Please select a time from 9:00 onwards."
    }
    if (to > CLOSE_HOUR * MINUTES_IN_HOUR) { "We close at 20:00. Please finish your appointment by 20:00." } else { None }
}

func dayBookingWindows(db: Db, date: String): Array<(Int64, Int64)> {
    jsonObjects(db.json("select coalesce(jsonb_agg(jsonb_build_object('start', start_time, 'end', end_time)), '[]')::text " +
        "from reservations where status <> 'cancelled' and (date at time zone $2)::date = $1::date", [date, businessTimeZone()]))
        .toArray() |> filterMap { row: JsonObject =>
            bookingMinutes(jsonText(row, "start")).map { start: Int64 =>
                (start, bookingMinutes(jsonText(row, "end")) ?? start + MINUTES_IN_HOUR)
            }
        } |> collectArray
}

public func countOverlappingBookings(db: Db, date: String, start: String, end: String): Int64 {
    let from = bookingMinutes(start) ?? 0
    let to = bookingMinutes(end) ?? 0
    (dayBookingWindows(db, date) |> filter { window: (Int64, Int64) => from < window[1] && to > window[0] } |> collectArray).size
}

public func summarizeDayCapacity(db: Db, date: String, clock: BusinessClock): JsonObject {
    let booked = dayBookingWindows(db, date)
    let isToday = clock.date == date
    let notBefore = if (isToday) { clock.minutes } else { -1 }
    let slots = JsonArray()
    let free = JsonArray()
    var allPassed = true
    for (hour in OPEN_HOUR..CLOSE_HOUR) {
        let start = hour * MINUTES_IN_HOUR
        let end = start + MINUTES_IN_HOUR
        let taken = (booked |> filter { window: (Int64, Int64) => start < window[1] && end > window[0] } |> collectArray).size
        let passed = start < notBefore
        allPassed = allPassed && passed
        slots.add(jsonOf([("start", JsonString(clockText(start))), ("end", JsonString(clockText(end))), ("booked", JsonInt(taken)),
            ("free", JsonInt(max(0, REPAIR_BOX_CAPACITY - taken))), ("passed", JsonBool(passed))]))
        if (taken < REPAIR_BOX_CAPACITY && !passed) {
            free.add(JsonString(clockText(start)))
        }
    }
    jsonOf([("capacity", JsonInt(REPAIR_BOX_CAPACITY)), ("slots", slots), ("freeSlots", free), ("isToday", JsonBool(isToday)),
        ("dayOver", JsonBool(isToday && allPassed))])
}

func classifyPartName(partName: String): ?(String, String) {
    let text = " " + collapseSpaces(lower(partName).replace("ё", "е").replace("_", " ").replace("/", " ").replace("-", " "))
    for (i in 0..WORK_RULES.size) {
        if (WORK_PATTERNS[i].find(text).isSome()) {
            return (WORK_RULES[i][1], WORK_RULES[i][2])
        }
    }
    None
}

func installationServiceFor(partName: String): String {
    let trimmed = collapseSpaces(partName.trimAscii())
    let runes = trimmed.toRuneArray()
    if (runes.isEmpty()) {
        return ""
    }
    "Установка: ${String(runes[0]).toUpper()}${String(runes[1..])}"
}

func topSpeciality(tally: HashMap<String, Int64>): ?String {
    var best: ?String = None
    var count = 0
    for ((name, seen) in tally where seen > count) {
        best = name
        count = seen
    }
    best
}

public class PlannedWork {
    public PlannedWork(public var serviceType: String, public let partName: String) {}
}

public func derivePerPartWorks(partNames: Array<String>): (Array<PlannedWork>, ?String) {
    let works = ArrayList<PlannedWork>()
    let counts = HashMap<String, Int64>()
    let tally = HashMap<String, Int64>()
    for (raw in partNames) {
        let partName = raw.trimAscii()
        let classified = classifyPartName(partName)
        let label = classified.map { c: (String, String) => c[0] } ?? installationServiceFor(partName)
        if (label == "") {
            continue
        }
        if (let Some((_, speciality)) <- classified) {
            tally[speciality] = (tally.get(speciality) ?? 0) + 1
        }
        let key = lower(label)
        let seen = counts.get(key) ?? 0
        counts[key] = seen + 1
        works.add(PlannedWork(if (seen == 0) { label } else { "${label} — ${partName}" }, partName))
    }
    for (work in works where (counts.get(lower(work.serviceType)) ?? 0) > 1) {
        work.serviceType = "${work.serviceType} — ${work.partName}"
    }
    (works.toArray(), topSpeciality(tally))
}

public func deriveServiceTypes(partNames: Array<String>): (Array<String>, ?String) {
    let types = ArrayList<String>()
    let tally = HashMap<String, Int64>()
    for (raw in partNames) {
        let partName = raw.trimAscii()
        if (partName == "") {
            continue
        }
        let classified = classifyPartName(partName)
        if (let Some((_, speciality)) <- classified) {
            tally[speciality] = (tally.get(speciality) ?? 0) + 1
        }
        let label = classified.map { c: (String, String) => c[0] } ?? installationServiceFor(partName)
        if (!(types |> any { known: String => lower(known) == lower(label) })) {
            types.add(label)
        }
    }
    (types.toArray()[..min(types.size, MAX_SERVICE_TYPES)], topSpeciality(tally))
}

public func extractOrderIdsFromHistory(stored: ArrayList<JsonObject>): Array<String> {
    let ids = ArrayList<String>()
    for (message in stored) {
        let text = jsonText(message, "text")
        for (found in ORDER_ID_TAG.findAll(text)) {
            let tag = found.matchString()
            let id = tag[(tag.indexOf("\"") ?? 0) + 1..(tag.lastIndexOf("\"") ?? tag.size)].trimAscii()
            if (id != "" && !ids.contains(id)) {
                ids.add(id)
            }
        }
    }
    ids.toArray()
}

public func parseServicePlan(content: String): ?Array<(String, String)> {
    let parsed = try { extractJson(content) } catch (_: Exception) { return None }
    let list = parsed.get("services").flatMap { value: JsonValue => value as JsonArray } ?? return None
    let services = ArrayList<(String, String)>()
    for (item in list.getItems()) {
        let service = item as JsonObject ?? return None
        let serviceType = jsonText(service, "serviceType").trimAscii()
        if (serviceType == "") {
            return None
        }
        services.add((serviceType, jsonText(service, "description").trimAscii()))
    }
    services.toArray()
}

public func formatRepairArrivalAddresses(): String {
    "🔧 Автосервис (сюда пригонять машину): ${REPAIR_SHOP_ADDRESS}\n📍 Магазин запчастей: ${PARTS_SHOP_ADDRESS}\n" +
        SHOPS_ARE_ACROSS_THE_ROAD
}

public func reservationTool(): JsonObject {
    JsonValue.fromStr("""
{"type": "function", "function": {"name": "make_reservation",
 "description": "Book a repair visit. The backend works out what work the visit is for from the parts this conversation ordered or searched, so do NOT interrogate the customer about the service type -- only pass one if they explicitly asked for work the parts do not imply. Never tell the client which mechanic will do the work, and never ask them to choose one -- the shop assigns the mechanic when the car arrives, not when the booking is made.",
 "parameters": {"type": "object", "properties": {
   "serviceTypes": {"type": "array", "items": {"type": "string", "description": "OPTIONAL extra work the customer asked for in words that the ordered parts would not already imply (e.g. 'проверить подвеску', 'диагностика'). Leave this out entirely for the ordinary case of installing what they just bought -- the backend derives that from the real part names and will add it itself. Never invent a service type, and never ask the customer to name one."}},
   "repairPartsIds": {"type": "array", "items": {"type": "string", "description": "Order ids from [SYSTEM_META: order_id=\\"...\\"] lines in the chat history. Optional -- the backend reads the same tags itself and merges them in, so a missed one is not fatal. Never guess an id that is not in the history."}},
   "speciality": {"type": "string", "description": "Which kind of work this is, among ['General Maintenance', 'Brake Systems', 'Engine Diagnostics']. This classifies the job only -- it does NOT select or reserve a mechanic. Optional; omit it if the client's request does not clearly fall into one of these."},
   "date": {"type": "string", "description": "It is the specified by the client date when he has free time to visit the shop, if there is not date return 'nothing', else the date should look like this 'year-month-day' for example '2024-05-12'"},
   "time": {"type": "string", "description": "It is the time period when the user is comfortable to make reservation, it should look like this '16:00' which is the start time for the repair service. If the time is not defined return 'nothing'"},
   "duration": {"type": "number", "description": "OPTIONAL. How many hours to hold a repair box for, e.g. 1 or 1.5. Omit it unless the customer themselves said how long they need — how long a job takes is the shop's call, and the backend picks a sensible length when this is absent. Never ask the customer for it."},
   "vin": {"type": "string", "description": "The VIN of the car being booked, matching a VIN already established earlier in this conversation (e.g. from a previous part search). If the client only has one car on file, return the string 'nothing' (lowercase) and the backend will resolve it automatically."},
   "licensePlate": {"type": "string", "description": "The licence plate (гос. номер) of the car being serviced, exactly as the client wrote it in this conversation, e.g. '123ABC01'. If the client has not written it, pass an empty string -- never 'nothing', never a guess. The backend uses the plate already on file for this car, or asks the client for it itself; do not ask for it yourself before calling."}},
  "required": ["date", "time", "vin", "licensePlate"]}}}
""").asObject()
}
