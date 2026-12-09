package carmax_server.parts

import std.collection.*
import std.convert.*
import std.sync.*
import std.time.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.storage.*
import carmax_server.util.*

const VIN_PROFILE_CACHE = "vin-profile:v1"
const MAX_FACT_CHARS = 80
const MIN_FACT_YEAR = 1950
const MAX_FACT_YEAR = 2100
let VIN_DECODE_BUDGET = Duration.second * 18
let VIN_FIELDS = ["make", "model", "generation", "year", "body", "fuelType", "engineType", "engineVolume", "engineCode", "valves",
    "power", "transmission", "drive", "trim", "market"]
let VIN_DECODE_LOCK = Mutex()
let VIN_DECODES = HashMap<String, Future<?HashMap<String, String>>>()

public type CarFacts = HashMap<String, String>

func cleanFact(field: String, value: String): String {
    let runes = cleanText(value).toRuneArray()
    let text = String(if (runes.size > MAX_FACT_CHARS) { runes[..MAX_FACT_CHARS] } else { runes }).trimAscii()
    if (field != "year") {
        return text
    }
    match (Int64.tryParse(text)) {
        case Some(year) where year >= MIN_FACT_YEAR && year <= MAX_FACT_YEAR => year.toString()
        case _ => ""
    }
}

func factsFromJson(json: JsonObject): CarFacts {
    let facts = CarFacts()
    for (field in VIN_FIELDS) {
        let value = cleanFact(field, jsonScalar(json.get(field)))
        if (value != "") {
            facts[field] = value
        }
    }
    facts
}

func factsJson(facts: CarFacts): JsonObject {
    let json = JsonObject()
    for (field in VIN_FIELDS where facts.contains(field)) {
        json.put(field, JsonString(facts[field]))
    }
    json
}

public func mergeCarFacts(sources: Array<(String, ?CarFacts)>): (CarFacts, HashMap<String, String>) {
    let merged = CarFacts()
    let origin = HashMap<String, String>()
    for ((name, found) in sources) {
        let facts = found ?? continue
        for (field in VIN_FIELDS where !merged.contains(field)) {
            let value = cleanFact(field, facts.get(field) ?? "")
            if (value != "") {
                merged[field] = value
                origin[field] = name
            }
        }
    }
    (merged, origin)
}

func fact(facts: CarFacts, field: String): String {
    facts.get(field) ?? ""
}

func nonEmptyJoined(parts: Array<String>, delimiter: String): String {
    String.join(parts |> filter { part: String => part.trimAscii() != "" } |> collectArray, delimiter: delimiter)
}

func withoutTrailing(value: String, words: Array<String>): String {
    var text = value.trimAscii()
    for (word in words where text.toLower().endsWith(word)) {
        text = text[..text.size - word.size].trimAscii()
    }
    text
}

public func describeCarFacts(facts: CarFacts): String {
    let head = nonEmptyJoined([fact(facts, "make"), fact(facts, "model"), fact(facts, "generation"), fact(facts, "year")], " ")
    let volume = withoutTrailing(fact(facts, "engineVolume"), ["л.", "л"])
    let valves = withoutTrailing(fact(facts, "valves"), ["клапанов", "клапана", "клапан"])
    let engine = nonEmptyJoined([if (fact(facts, "engineType") != "") { fact(facts, "engineType") } else { fact(facts, "fuelType") },
        if (volume == "") { "" } else { "${volume} л" }, if (fact(facts, "engineCode") == "") { "" } else { "код ${fact(facts, "engineCode")}" },
        if (valves == "") { "" } else { "${valves} клапанов" }, fact(facts, "power")], ", ")
    let labelled = { label: String, field: String => if (fact(facts, field) == "") { "" } else { "${label}: ${fact(facts, field)}" } }
    nonEmptyJoined([head, labelled("кузов", "body"), if (engine == "") { "" } else { "двигатель: ${engine}" },
        labelled("КПП", "transmission"), labelled("привод", "drive"), labelled("комплектация", "trim"), labelled("рынок", "market")], ", ")
}

public func carContextFromFacts(facts: CarFacts): ?CarContext {
    if (fact(facts, "make") == "" || fact(facts, "model") == "") {
        return None
    }
    let engine = nonEmptyJoined([fact(facts, "engineVolume"), fact(facts, "engineCode"), fact(facts, "engineType")], " ")
    let labelled = { label: String, field: String => if (fact(facts, field) == "") { "" } else { "${label}: ${fact(facts, field)}" } }
    let specs = [labelled("клапанов", "valves"), labelled("КПП", "transmission"), labelled("привод", "drive"),
        labelled("комплектация", "trim"), labelled("кузов", "body")] |> filter { spec: String => spec != "" } |> collectArray
    let context = CarContext("vin_profile", fact(facts, "make"), fact(facts, "model"), Int64.tryParse(fact(facts, "year")), engine,
        specs)
    context.description = describeCarFacts(facts)
    context
}

public func buildVinDecodePrompt(vin: String, known: CarFacts): String {
    let lines = VIN_FIELDS |> filter { field: String => fact(known, field) != "" } |>
        map { field: String => "- ${field}: ${fact(known, field)}" } |> collectArray
    let knownBlock = if (lines.isEmpty()) { "" } else {
        "\nУЖЕ ИЗВЕСТНО ОТ КЛИЕНТА (это правда, не спорь с этим):\n${String.join(lines, delimiter: "\n")}\n"
    }
    """
Ты — эксперт по расшифровке VIN и подбору автозапчастей.

VIN: ${vin}
${knownBlock}
Найди через Google максимально полные данные об этом автомобиле по VIN: расшифровки VIN, каталоги, сайты производителя и дилеров. Нужны: марка, модель, поколение (кузов), год выпуска, тип кузова, тип топлива, тип двигателя (атмосферный/турбо/гибрид), объём двигателя в литрах, код двигателя, количество клапанов, мощность, тип КПП, привод, комплектация, рынок.

Правила:
- Не выдумывай. Если поле не удалось установить — оставь пустую строку.
- Год — одно число.
- Объём — число в литрах, например "2.5".
- Количество клапанов — число, например "16".

Верни СТРОГО один JSON-объект без markdown:
{"make":"","model":"","generation":"","year":"","body":"","fuelType":"","engineType":"","engineVolume":"","engineCode":"","valves":"","power":"","transmission":"","drive":"","trim":"","market":"","confidence":"low"}
"""
}

func askVinDecode(vin: String, known: CarFacts, client: GenAI): ?CarFacts {
    let request = GenRequest(buildVinDecodePrompt(vin, known))
    request.temperature = 0.0
    request.googleSearch = true
    request.deadline = MonoTime.now() + VIN_DECODE_BUDGET
    request.meta.put("stage", JsonString("vin_profile"))
    let facts = try { factsFromJson(extractJson(client.generate(request).text)) } catch (e: Exception) {
        println("[VinCarProfile] decode failed (${e.message})")
        return None
    }
    if (fact(facts, "make") == "" || fact(facts, "model") == "") { None } else { facts }
}

public func decodeVinWithSearch(vin: String, known: CarFacts, client: GenAI, db!: ?Db = None): ?CarFacts {
    let normalized = normalizeVin(vin) ?? return None
    let cacheKey = "${VIN_PROFILE_CACHE}:${normalized}"
    if (let Some(store) <- db) {
        if (let Some(hit) <- readAiCache(store, cacheKey)) {
            return factsFromJson(hit)
        }
    }
    let running = synchronized(VIN_DECODE_LOCK) {
        match (VIN_DECODES.get(normalized)) {
            case Some(found) => found
            case None =>
                let started = spawn { askVinDecode(normalized, known, client) }
                VIN_DECODES[normalized] = started
                started
        }
    }
    let facts = running.get()
    synchronized(VIN_DECODE_LOCK) {
        VIN_DECODES.remove(normalized)
    }
    if (let Some(found) <- facts) {
        if (let Some(store) <- db) {
            writeAiCache(store, cacheKey, factsJson(found))
        }
        println("[VinCarProfile] decoded fields=${found.size}")
    }
    facts
}

func engineVolumeIn(text: String): String {
    let runes = text.toRuneArray()
    for (i in 0..runes.size - 2 where runes[i].isAsciiNumber() && (runes[i + 1] == r'.' || runes[i + 1] == r',') &&
        runes[i + 2].isAsciiNumber()) {
        return "${runes[i]}.${runes[i + 2]}"
    }
    ""
}

public func factsFromSavedCar(car: JsonObject): CarFacts {
    let engine = jsonText(car, "engine")
    let volume = engineVolumeIn(engine)
    CarFacts([("make", jsonText(car, "make")), ("model", jsonText(car, "model")), ("year", jsonScalar(car.get("year"))),
        ("engineVolume", volume), ("engineType", if (volume == "") { engine } else { "" }),
        ("transmission", jsonText(car, "transmission")), ("drive", jsonText(car, "driveType")), ("fuelType", jsonText(car, "fuelType"))])
}

public func factsFromReference(record: JsonObject): CarFacts {
    let engine = jsonText(record, "engine")
    let yearFrom = jsonScalar(record.get("year_from"))
    CarFacts([("make", jsonText(record, "make")), ("model", jsonText(record, "model")),
        ("year", if (yearFrom != "" && yearFrom == jsonScalar(record.get("year_to"))) { yearFrom } else { "" }),
        ("engineVolume", engineVolumeIn(engine)), ("engineType", if (engine.toLower().contains("турбо") || engine.toLower().contains("turbo")) {
            "турбо" } else { "" }), ("transmission", jsonText(record, "transmission")), ("drive", jsonText(record, "drive")),
        ("body", jsonText(record, "body"))])
}

public func factsFromConversation(context: CarContext): CarFacts {
    let volume = engineVolumeIn(context.engine)
    CarFacts([("make", context.make), ("model", context.model), ("year", context.year.map { y: Int64 => y.toString() } ?? ""),
        ("engineVolume", volume), ("engineType", if (volume == "") { context.engine } else { "" })])
}

public func findReferenceVehicleByVin(db: Db, vin: String): ?JsonObject {
    let normalized = normalizeVin(vin) ?? return None
    db.json("select to_jsonb(r)::text from reference_vehicles r where r.identifier = $1 and r.archived_at is null limit 1",
        [normalized]) as JsonObject
}

public func buildVinCarProfile(vin: String, savedCars: Array<JsonObject>, reference: ?JsonObject, conversation: () -> ?CarContext,
    decode: (String, CarFacts) -> ?CarFacts): ?CarContext {
    let normalized = vin.trimAscii().toAsciiUpper()
    let saved = savedCars |> filter { car: JsonObject => jsonText(car, "vin").trimAscii().toAsciiUpper() == normalized } |> first
    let spoken = try { conversation() } catch (_: Exception) { None<CarContext> }
    let (stated, _) = mergeCarFacts([("garage", saved.map { car: JsonObject => factsFromSavedCar(car) }),
        ("vin_base", reference.map { record: JsonObject => factsFromReference(record) }),
        ("conversation", spoken.map { context: CarContext => factsFromConversation(context) })])
    let decoded = decode(normalized, stated)
    let (facts, _) = mergeCarFacts([("stated", stated), ("web", decoded)])
    let context = carContextFromFacts(facts)
    println("[VinCarProfile] profile known=${context.isSome()} fields=${facts.size} stated=${stated.size}")
    context
}
