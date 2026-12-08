package carmax_server.services

import std.collection.*
import std.convert.*
import std.env.*
import std.regex.*
import stdx.encoding.json.*
import carmax_server.parts.*
import carmax_server.util.*

const MAX_SHORT_CAR_ANSWER = 40
const MAX_CAR_QUESTION_PART = 120
let CAR_QUESTION_TAG = Regex("\\[SYSTEM_META:\\s*car_question=\"[0-9a-f]*\"\\]")
let ENGINE_UNKNOWN_REPLY = Regex("^(?:не\\s+знаю|без\\s+понятия|не\\s+помню|хз|нет|неизвестно|не\\s+уверен${LETTER}*)(?:$|[\\s,.!?)])")
let ENGINE_ASKED = Regex("объ(?:е|ё)м${LETTER}*\\s+двигател")
let VIN_IS_BETTER = "Если под рукой есть VIN (17 символов) — пришлите его: по VIN подбор точнее, чем по марке, модели и году."

public class RememberedCar {
    public var make = ""
    public var model = ""
    public var year: ?Int64 = None
    public var engine = ""
    public var engineUnknown = false

    public init() {}

    public init(make: String, model: String, year: ?Int64, engine: String) {
        this.make = make
        this.model = model
        this.year = year
        this.engine = engine
    }

    public prop empty: Bool {
        get() { make == "" && model == "" && year.isNone() && engine == "" && !engineUnknown }
    }

    public prop descriptor: String {
        get() { buildCarDescriptor(make, model, year, engine, []) }
    }

    public func copy(): RememberedCar {
        let car = RememberedCar(make, model, year, engine)
        car.engineUnknown = engineUnknown
        car
    }

    public func context(): CarContext {
        CarContext("customer_said", make, model, year, engine, if (engine == "") { [] } else { ["engine: ${engine}"] })
    }

    public func toJson(): JsonObject {
        jsonObjectOf([("make", JsonString(make)), ("model", JsonString(model)), ("engine", JsonString(engine)),
            ("year", match (year) {
                case Some(value) => JsonInt(value)
                case None => JsonNull()
            })])
    }

    public static func fromJson(json: JsonObject): ?RememberedCar {
        let car = RememberedCar(jsonText(json, "make").trimAscii(), jsonText(json, "model").trimAscii(), match (json.get("year")) {
            case Some(value: JsonInt) => value.getValue()
            case Some(value: JsonString) => Int64.tryParse(value.getValue())
            case _ => None
        }, jsonText(json, "engine").trimAscii())
        if (car.make == "" || car.model == "") { None } else { car }
    }
}

public func askedAboutEngine(lastAssistant: String): Bool {
    ENGINE_ASKED.find(lower(lastAssistant)).isSome()
}

public func askedAboutYear(lastAssistant: String): Bool {
    lastAssistant.contains("Какого года")
}

public func readCarFacts(text: String, lastAssistant!: String = ""): ?RememberedCar {
    let value = text.trimAscii()
    if (value == "" || readVin(value).isSome()) {
        return None
    }
    let facts = RememberedCar()
    let mention = parseVehicleMention(value)
    if (let Some(named) <- mention) {
        facts.make = named.make
        facts.model = named.model
        facts.year = named.year
        facts.engine = named.engine
    } else if (value.toRuneArray().size <= MAX_SHORT_CAR_ANSWER) {
        if (askedAboutEngine(lastAssistant)) {
            match (readDisplacement(value)) {
                case Some(volume) => facts.engine = volume
                case None =>
                    if (ENGINE_UNKNOWN_REPLY.find(lower(value)).isSome()) {
                        facts.engineUnknown = true
                    }
            }
        }
        if (askedAboutYear(lastAssistant)) {
            facts.year = readYear(value) ?? facts.year
        }
    }
    if (facts.empty) { None } else { facts }
}

func carKey(value: String): String {
    String.join(letterRuns(lower(value), digits: true), delimiter: "")
}

public func mergeCar(base: ?RememberedCar, update: ?RememberedCar): ?RememberedCar {
    let incoming = (update ?? return base).copy()
    if (let Some(current) <- base) {
        if (current.make != "" && incoming.make != "" && incoming.model == "" && lower(incoming.make) != lower(current.make)) {
            incoming.make = ""
            if (incoming.empty) {
                return base
            }
        }
    }
    let sameCar = match (base) {
        case None => true
        case Some(current) => (incoming.make == "" || current.make == "" || carKey(incoming.make) == carKey(current.make)) &&
            (incoming.model == "" || current.model == "" || carKey(incoming.model) == carKey(current.model))
    }
    let merged = if (sameCar) { base.map { current: RememberedCar => current.copy() } ?? RememberedCar() } else { RememberedCar() }
    if (incoming.make != "") { merged.make = incoming.make }
    if (incoming.model != "") { merged.model = incoming.model }
    if (incoming.year.isSome()) { merged.year = incoming.year }
    if (incoming.engine != "") { merged.engine = incoming.engine }
    if (incoming.engineUnknown) { merged.engineUnknown = true }
    if (merged.engine != "") {
        merged.engineUnknown = false
    }
    merged
}

public func carFromConversation(stored: ArrayList<JsonObject>, currentText: String, lastAssistant!: String = ""): ?RememberedCar {
    var car: ?RememberedCar = None
    var previousAssistant = ""
    for (message in stored) {
        let role = jsonText(message, "role")
        let text = jsonText(message, "text")
        if (role == "assistant") {
            previousAssistant = text
        } else if (role == "user") {
            car = mergeCar(car, readCarFacts(text, lastAssistant: previousAssistant))
        }
    }
    car = mergeCar(car, readCarFacts(currentText, lastAssistant: if (lastAssistant != "") { lastAssistant } else { previousAssistant }))
    match (car) {
        case Some(found) where !found.empty => found
        case _ => None
    }
}

public func describedCarFor(remembered: ?RememberedCar, fallback: () -> ?CarContext): ?RememberedCar {
    let known = remembered.flatMap { car: RememberedCar => if (car.make == "" || car.model == "") { None } else { car } }
    if (let Some(car) <- known) {
        if (car.year.isSome() && (car.engine != "" || car.engineUnknown)) {
            return car
        }
    }
    let extra = try { fallback() } catch (_: Exception) { None<CarContext> }
    match ((known, extra)) {
        case (None, Some(model)) where model.make != "" => RememberedCar(model.make, model.model, model.year, "")
        case (None, _) => None
        case (Some(car), Some(model)) where lower(model.make) == lower(car.make) =>
            let filled = car.copy()
            filled.year = filled.year ?? model.year
            filled
        case (Some(car), _) => car
    }
}

public func carDetailsGap(car: ?RememberedCar, engineAsked!: Bool = false): String {
    let found = car ?? return "car"
    if (found.make == "" || found.model == "") {
        "car"
    } else if (found.year.isNone()) {
        "year"
    } else if (found.engine == "" && !found.engineUnknown && !engineAsked) {
        "engine"
    } else {
        ""
    }
}

public func describedCarComplete(car: ?RememberedCar, engineAsked!: Bool = false): Bool {
    let found = car ?? return false
    found.make != "" && found.model != "" && found.year.isSome() && (found.engine != "" || found.engineUnknown || engineAsked)
}

public func buildCarDetailsQuestion(gap: String, car!: ?RememberedCar = None, partName!: String = ""): String {
    let part = partName.trimAscii()
    let forPart = if (part == "") { "" } else { " «${part}»" }
    let known = car ?? RememberedCar()
    if (gap == "engine") {
        let vehicle = String.join([known.make, known.model, known.year.map { y: Int64 => y.toString() } ?? ""] |>
            filter { piece: String => piece != "" } |> collectArray, delimiter: " ")
        return "Какой объём двигателя у вашего ${vehicle}? Если не знаете — напишите «не знаю», подберу без него. ${VIN_IS_BETTER}"
    }
    if (gap == "year") {
        let vehicle = String.join([known.make, known.model] |> filter { piece: String => piece != "" } |> collectArray, delimiter: " ")
        return "Какого года ваш ${vehicle}? Тогда подберу${forPart} по похожему автомобилю из нашей базы. ${VIN_IS_BETTER}"
    }
    "Чтобы подобрать${forPart}, напишите одним сообщением марку, модель, год выпуска и объём двигателя вашего автомобиля. ${VIN_IS_BETTER}"
}

public func buildCarQuestionTag(partName: String): String {
    metaTag("car_question", JsonString(clipRunes(partName, MAX_CAR_QUESTION_PART)))
}

public func readCarQuestionTag(message: String): ?String {
    match (tagJson(message, CAR_QUESTION_TAG)) {
        case Some(value: JsonString) where value.getValue().trimAscii() != "" => value.getValue().trimAscii()
        case _ => None
    }
}

public func returnPolicyText(): String {
    (getVariable("MAXI_RETURN_POLICY_TEXT") ?? "").trimAscii()
}

public func cautionedCartItems(cart: Cart, cautionedOems: HashSet<String>): Array<CartItem> {
    if (cautionedOems.isEmpty()) {
        return []
    }
    cart.items |> filter { item: CartItem => cautionedOems.contains(normalizeArticle(item.oemNumber)) } |> collectArray
}

public func buildCompatibilityNotice(items: Array<CartItem>, policy!: String = returnPolicyText()): String {
    if (items.isEmpty()) {
        return ""
    }
    let names = ArrayList<String>()
    for (item in items) {
        let name = item.partName.trimAscii()
        if (name != "" && !names.contains(name)) {
            names.add(name)
        }
    }
    let which = if (names.isEmpty()) { "" } else { ": ${String.join(names.toArray() |> map { n: String => "«${n}»" } |> collectArray, delimiter: ", ")}" }
    "⚠️ Обратите внимание${which}. Оригинальный номер ${if (items.size == 1) { "этой детали" } else { "этих деталей" }} " +
        "подобран по данным вашего автомобиля и VIN через поиск в интернете, а не по каталогу " +
        "производителя, поэтому деталь может подойти не на 100%. Перед установкой сверьте её со старой." +
        (if (policy == "") { "" } else { "\n\n${policy}" })
}
