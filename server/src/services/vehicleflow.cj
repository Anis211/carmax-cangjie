package carmax_server.services

import std.collection.*
import std.convert.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.util.*

public const OPTION_ENTER_VIN = "enter_vin"
public const OPTION_SEND_PHOTO = "send_photo"
public const OPTION_NO_VIN = "no_vin"
public const OPTION_ENGINE_UNKNOWN = "engine_unknown"
public const OPTION_CONSENT_YES = "consent_yes"
public const OPTION_CONSENT_NO = "consent_no"
public const OPTION_REAL_VIN = "real_vin"
public const OPTION_GARAGE_ADD = "garage_add"
public const OPTION_GARAGE_REF_ADD = "garage_ref_add"
public const OPTION_GARAGE_SKIP = "garage_skip"
public const OPTION_USE_VIN_VEHICLE = "use_vin_vehicle"
public const OPTION_USE_DESCRIBED = "use_described"
public const OPTION_PHOTO_OK = "photo_ok"
public const OPTION_NO_CANDIDATE = "ref_none"
public const OPTION_SELECTION_NEW = "selection_new"
public const OPTION_SELECTION_KEEP = "selection_keep"
const REFERENCE_OPTION_PREFIX = "ref:"

public let REFERENCE_CAUTION = "Подбор будет выполнен по VIN похожего автомобиля из нашей базы. Комплектация может отличаться, " +
    "поэтому совместимость деталей не гарантирована. VIN вашего автомобиля точнее, чем марка, модель и год: если нужна " +
    "максимальная точность — пришлите свой VIN или фото техпаспорта."

let SPEC_QUESTIONS = ["make_model", "model", "year", "engine"]
let PHOTO_QUESTIONS = ["identify", "enter_vin", "send_photo", "photo_confirm", "make_model", "model", "year", "engine", "consent"]
let DETAIL_QUESTIONS = ["make_model", "model", "year", "engine", "lookup"]

func optInt(json: JsonObject, key: String): ?Int64 {
    match (json.get(key)) {
        case Some(value: JsonInt) => value.getValue()
        case _ => None
    }
}

func intJson(value: ?Int64): JsonValue {
    match (value) {
        case Some(number) => JsonInt(number)
        case None => JsonNull()
    }
}

func objectAt(json: JsonObject, key: String): ?JsonObject {
    match (json.get(key)) {
        case Some(value: JsonObject) => value
        case _ => None
    }
}

func optionalJson<T>(value: ?T, write: (T) -> JsonObject): JsonValue {
    match (value) {
        case Some(found) => write(found)
        case None => JsonNull()
    }
}

public class VehicleSpec {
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

    public func describe(): String {
        describeVehicle(make, model, year, engine)
    }

    public func toJson(): JsonObject {
        jsonObjectOf([("make", JsonString(make)), ("model", JsonString(model)), ("year", intJson(year)),
            ("engine", JsonString(engine)), ("engineUnknown", JsonBool(engineUnknown))])
    }

    public static func fromJson(json: JsonObject): VehicleSpec {
        let spec = VehicleSpec(jsonText(json, "make"), jsonText(json, "model"), optInt(json, "year"), jsonText(json, "engine"))
        spec.engineUnknown = jsonTruthy(json.get("engineUnknown"))
        spec
    }
}

public class ReferenceCar {
    public var id: Int64 = 0
    public var make = ""
    public var model = ""
    public var title = ""
    public var yearText = ""
    public var engine = ""
    public var transmission = ""
    public var drive = ""
    public var body = ""
    public var market = ""
    public var matchedYear = "not_asked"
    public var matchedEngine = "not_asked"

    public func line(): String {
        let details = [if (engine != "") { "двигатель ${engine}" } else { "объём двигателя в базе не указан" }, transmission, drive,
            body, market] |> filter { piece: String => piece != "" } |> collectArray
        let year = if (yearText != "") { ", ${yearText}" } else { "" }
        let extra = if (details.isEmpty()) { "" } else { ", ${String.join(details, delimiter: ", ")}" }
        "${title}${year}${extra}"
    }

    public func toJson(): JsonObject {
        jsonObjectOf([("id", JsonInt(id)), ("make", JsonString(make)), ("model", JsonString(model)), ("title", JsonString(title)),
            ("yearText", JsonString(yearText)), ("engine", JsonString(engine)), ("transmission", JsonString(transmission)),
            ("drive", JsonString(drive)), ("body", JsonString(body)), ("market", JsonString(market)),
            ("matched", jsonObjectOf([("year", JsonString(matchedYear)), ("engine", JsonString(matchedEngine))]))])
    }

    public static func fromJson(json: JsonObject): ReferenceCar {
        let car = ReferenceCar()
        car.id = optInt(json, "id") ?? 0
        car.make = jsonText(json, "make")
        car.model = jsonText(json, "model")
        car.title = jsonText(json, "title")
        car.yearText = jsonText(json, "yearText")
        car.engine = jsonText(json, "engine")
        car.transmission = jsonText(json, "transmission")
        car.drive = jsonText(json, "drive")
        car.body = jsonText(json, "body")
        car.market = jsonText(json, "market")
        let matched = objectAt(json, "matched") ?? JsonObject()
        car.matchedYear = if (jsonText(matched, "year") == "") { "not_asked" } else { jsonText(matched, "year") }
        car.matchedEngine = if (jsonText(matched, "engine") == "") { "not_asked" } else { jsonText(matched, "engine") }
        car
    }
}

public class VehicleSelection {
    public var kind = "none"
    public var key = "none"
    public var carId: ?Int64 = None
    public var vin = ""
    public var make = ""
    public var model = ""
    public var year: ?Int64 = None
    public var label = ""
    public var referenceGarageId: ?Int64 = None
    public var described: ?VehicleSpec = None
    public var reference: ?ReferenceCar = None

    public static func none(): VehicleSelection {
        VehicleSelection()
    }

    public func spec(): VehicleSpec {
        VehicleSpec(make, model, year, "")
    }

    public func displayLabel(): String {
        if (label == "") { "выбранный автомобиль" } else { label }
    }

    public func toJson(): JsonObject {
        jsonObjectOf([("kind", JsonString(kind)), ("key", JsonString(key)), ("carId", intJson(carId)), ("vin", JsonString(vin)),
            ("make", JsonString(make)), ("model", JsonString(model)), ("year", intJson(year)), ("label", JsonString(label)),
            ("referenceGarageId", intJson(referenceGarageId)),
            ("described", optionalJson(described, { spec: VehicleSpec => spec.toJson() })),
            ("reference", optionalJson(reference, { car: ReferenceCar => car.toJson() }))])
    }

    public static func fromJson(json: JsonObject): VehicleSelection {
        let selection = VehicleSelection()
        selection.kind = if (jsonText(json, "kind") == "") { "none" } else { jsonText(json, "kind") }
        selection.key = if (jsonText(json, "key") == "") { "none" } else { jsonText(json, "key") }
        selection.carId = optInt(json, "carId")
        selection.vin = jsonText(json, "vin")
        selection.make = jsonText(json, "make")
        selection.model = jsonText(json, "model")
        selection.year = optInt(json, "year")
        selection.label = jsonText(json, "label")
        selection.referenceGarageId = optInt(json, "referenceGarageId")
        selection.described = objectAt(json, "described").map { spec: JsonObject => VehicleSpec.fromJson(spec) }
        selection.reference = objectAt(json, "reference").map { car: JsonObject => ReferenceCar.fromJson(car) }
        selection
    }
}

public class ActualVin {
    public var vin = ""
    public var vehicle = VehicleSpec()
    public var source = "customer_vin"
    public var carId: ?Int64 = None

    public func toJson(): JsonObject {
        jsonObjectOf([("vin", JsonString(vin)), ("vehicle", vehicle.toJson()), ("source", JsonString(source)),
            ("carId", intJson(carId))])
    }

    public static func fromJson(json: JsonObject): ActualVin {
        let actual = ActualVin()
        actual.vin = jsonText(json, "vin")
        actual.vehicle = VehicleSpec.fromJson(objectAt(json, "vehicle") ?? JsonObject())
        actual.source = jsonText(json, "source")
        actual.carId = optInt(json, "carId")
        actual
    }
}

public class PendingQuestion {
    public var question = ""
    public var source = ""
    public var referenceId: ?Int64 = None
    public var consentKey = ""
    public var thenIdentify = false
    public var previous: ?PendingQuestion = None
    public var selection: ?VehicleSelection = None

    public init(question: String) {
        this.question = question
    }

    public func toJson(): JsonObject {
        jsonObjectOf([("question", JsonString(question)), ("source", JsonString(source)), ("referenceId", intJson(referenceId)),
            ("consentKey", JsonString(consentKey)), ("thenIdentify", JsonBool(thenIdentify)),
            ("previous", optionalJson(previous, { pending: PendingQuestion => pending.toJson() })),
            ("selection", optionalJson(selection, { chosen: VehicleSelection => chosen.toJson() }))])
    }

    public static func fromJson(json: JsonObject): PendingQuestion {
        let pending = PendingQuestion(jsonText(json, "question"))
        pending.source = jsonText(json, "source")
        pending.referenceId = optInt(json, "referenceId")
        pending.consentKey = jsonText(json, "consentKey")
        pending.thenIdentify = jsonTruthy(json.get("thenIdentify"))
        pending.previous = objectAt(json, "previous").map { previous: JsonObject => PendingQuestion.fromJson(previous) }
        pending.selection = objectAt(json, "selection").map { chosen: JsonObject => VehicleSelection.fromJson(chosen) }
        pending
    }
}

public class PhotoReading {
    public var vin = ""
    public var make = ""
    public var model = ""
    public var year: ?Int64 = None

    public func toJson(): JsonObject {
        jsonObjectOf([("vin", JsonString(vin)), ("make", JsonString(make)), ("model", JsonString(model)), ("year", intJson(year))])
    }

    public static func fromJson(json: JsonObject): PhotoReading {
        let photo = PhotoReading()
        photo.vin = jsonText(json, "vin")
        photo.make = jsonText(json, "make")
        photo.model = jsonText(json, "model")
        photo.year = optInt(json, "year")
        photo
    }
}

public class VehicleState {
    public var parts = ArrayList<VehiclePart>()
    public var described: ?VehicleSpec = None
    public var selection: ?VehicleSelection = None
    public var actualVin: ?ActualVin = None
    public var reference: ?ReferenceCar = None
    public var candidates = ArrayList<ReferenceCar>()
    public var identificationSource = ""
    public var pending: ?PendingQuestion = None
    public var consentReferenceId: ?Int64 = None
    public var consentKey = ""
    public var garageDecision = ""
    public var garageCarId: ?Int64 = None
    public var garageReferenceId: ?Int64 = None
    public var garageSaved = false
    public var photo: ?PhotoReading = None
    public var vinConflict: ?ActualVin = None
    public var referenceMissFor = ""

    public prop question: String {
        get() { pending.map { p: PendingQuestion => p.question } ?? "" }
    }

    public prop consented: Bool {
        get() { consentReferenceId.isSome() }
    }

    public func copy(): VehicleState {
        VehicleState.fromJson(toJson())
    }

    public func toJson(): JsonObject {
        let consent: JsonValue = match (consentReferenceId) {
            case Some(id) => jsonObjectOf([("referenceId", JsonInt(id)), ("key", JsonString(consentKey))])
            case None => JsonNull()
        }
        let garage: JsonValue = if (garageSaved) {
            jsonObjectOf([("carId", intJson(garageCarId)), ("referenceGarageId", intJson(garageReferenceId))])
        } else {
            JsonNull()
        }
        jsonObjectOf([("parts", JsonArray(parts |> map { part: VehiclePart => (part.toJson() as JsonValue).getOrThrow() } |>
            collectArrayList)), ("described", optionalJson(described, { spec: VehicleSpec => spec.toJson() })),
            ("selection", optionalJson(selection, { chosen: VehicleSelection => chosen.toJson() })),
            ("actualVin", optionalJson(actualVin, { actual: ActualVin => actual.toJson() })),
            ("reference", optionalJson(reference, { car: ReferenceCar => car.toJson() })),
            ("candidates", JsonArray(candidates |> map { car: ReferenceCar => (car.toJson() as JsonValue).getOrThrow() } |>
                collectArrayList)),
            ("identificationSource", if (identificationSource == "") { JsonNull() } else { JsonString(identificationSource) }),
            ("pending", optionalJson(pending, { question: PendingQuestion => question.toJson() })), ("consent", consent),
            ("garageDecision", JsonString(garageDecision)), ("garage", garage),
            ("photo", optionalJson(photo, { reading: PhotoReading => reading.toJson() })),
            ("vinConflict", optionalJson(vinConflict, { actual: ActualVin => actual.toJson() })),
            ("referenceMissFor", if (referenceMissFor == "") { JsonNull() } else { JsonString(referenceMissFor) })])
    }

    public static func fromJson(json: JsonObject): VehicleState {
        let state = VehicleState()
        state.parts = jsonObjects(json.get("parts")) |> map { part: JsonObject => VehiclePart.fromJson(part) } |> collectArrayList
        state.described = objectAt(json, "described").map { spec: JsonObject => VehicleSpec.fromJson(spec) }
        state.selection = objectAt(json, "selection").map { chosen: JsonObject => VehicleSelection.fromJson(chosen) }
        state.actualVin = objectAt(json, "actualVin").map { actual: JsonObject => ActualVin.fromJson(actual) }
        state.reference = objectAt(json, "reference").map { car: JsonObject => ReferenceCar.fromJson(car) }
        state.candidates = jsonObjects(json.get("candidates")) |> map { car: JsonObject => ReferenceCar.fromJson(car) } |>
            collectArrayList
        state.identificationSource = jsonText(json, "identificationSource")
        state.pending = objectAt(json, "pending").map { question: JsonObject => PendingQuestion.fromJson(question) }
        if (let Some(consent) <- objectAt(json, "consent")) {
            state.consentReferenceId = optInt(consent, "referenceId")
            state.consentKey = jsonText(consent, "key")
        }
        state.garageDecision = jsonText(json, "garageDecision")
        state.referenceMissFor = jsonText(json, "referenceMissFor")
        if (let Some(garage) <- objectAt(json, "garage")) {
            state.garageSaved = true
            state.garageCarId = optInt(garage, "carId")
            state.garageReferenceId = optInt(garage, "referenceGarageId")
        }
        state.photo = objectAt(json, "photo").map { reading: JsonObject => PhotoReading.fromJson(reading) }
        state.vinConflict = objectAt(json, "vinConflict").map { actual: JsonObject => ActualVin.fromJson(actual) }
        state
    }
}

public class FlowOption {
    FlowOption(public let id: String, public let label: String, public let secondary!: Bool = false) {}
}

public class FlowReply {
    FlowReply(public let text: String, public let options: Array<FlowOption>) {}
}

public class FlowEffect {
    public var kind = ""
    public var vin = ""
    public var source = ""
    public var images: Array<String> = []
    public var vehicle = VehicleSpec()
    public var modelKeys: Array<String> = []
    public var identificationSource = ""
    public var persistVin = false
    public var carId: ?Int64 = None
    public var selection: ?VehicleSelection = None

    public init(kind: String) {
        this.kind = kind
    }
}

public class FlowOutcome {
    public var reply: ?FlowReply = None
    public var effect: ?FlowEffect = None
    public var note = ""

    public FlowOutcome(public var status: String, public var state: VehicleState) {}
}

public class VinResolution {
    public var recognized = false
    public var vin = ""
    public var make = ""
    public var model = ""
    public var year: ?Int64 = None
    public var reason = ""
}

public class DocumentReading {
    public var readable = false
    public var vin = ""
    public var vinCertain = false
    public var make = ""
    public var model = ""
    public var year: ?Int64 = None
    public var engine = ""
}

public class GarageSave {
    public var ok = false
    public var carId: ?Int64 = None
    public var referenceGarageId: ?Int64 = None
    public var message = ""
}

public enum FlowEvent {
    | Message(String, Array<String>)
    | Choice(String)
    | VinResolved(VinResolution)
    | PhotoExtracted(DocumentReading)
    | ReferenceCandidates(Array<ReferenceCar>)
    | GarageSaved(GarageSave)
}

public class FlowContext {
    public FlowContext(public let authenticated: Bool, public let ownedVins!: HashMap<String, Int64> = HashMap<String, Int64>()) {}
}

let IDENTIFY_OPTIONS = [FlowOption(OPTION_ENTER_VIN, "Ввести VIN"), FlowOption(OPTION_SEND_PHOTO, "Отправить фото"),
    FlowOption(OPTION_NO_VIN, "VIN нет")]

func partsArray(state: VehicleState): Array<VehiclePart> {
    state.parts.toArray()
}

public func consentKeyOf(state: VehicleState): String {
    state.reference.map { car: ReferenceCar => car.id.toString() } ?? ""
}

func describedText(state: VehicleState): String {
    match (state.described) {
        case Some(spec) => spec.describe()
        case None => "автомобиль"
    }
}

func namedTitle(spec: VehicleSpec): String {
    String.join([spec.make, spec.model] |> filter { piece: String => piece != "" } |> collectArray, delimiter: " ")
}

func ask(state: VehicleState, pending: PendingQuestion, text: String, options: Array<FlowOption>): FlowOutcome {
    state.pending = pending
    let outcome = FlowOutcome("pending", state)
    outcome.reply = FlowReply(text, options)
    outcome
}

func identifyQuestion(state: VehicleState, mismatch!: String = "", lead!: String = ""): FlowOutcome {
    let vehicle = describedText(state)
    let named = state.described.map { spec: VehicleSpec => spec.make != "" || spec.model != "" } ?? false
    let text = if (mismatch != "") {
        let title = namedTitle(state.described ?? VehicleSpec())
        "Вы ищете детали для ${title}, а в гараже выбран ${mismatch}. Пришлите VIN ${title} или фото техпаспорта для точного подбора."
    } else if (named) {
        "Чтобы точно подобрать ${partsSummary(partsArray(state))} для ${vehicle}, пришлите VIN или фото техпаспорта."
    } else {
        "Для какого автомобиля подобрать ${partsSummary(partsArray(state))}? Выберите машину внизу, пришлите VIN или фото техпаспорта."
    }
    ask(state, PendingQuestion("identify"), "${lead}${text}", IDENTIFY_OPTIONS)
}

func missingSpec(described: ?VehicleSpec): String {
    let spec = described ?? VehicleSpec()
    if (spec.make == "" && spec.model == "") {
        "make_model"
    } else if (spec.model == "") {
        "model"
    } else if (spec.year.isNone()) {
        "year"
    } else if (spec.engine == "" && !spec.engineUnknown) {
        "engine"
    } else {
        ""
    }
}

func askSpec(state: VehicleState, lead!: String = ""): ?FlowOutcome {
    let gap = missingSpec(state.described)
    let vehicle = describedText(state)
    let enterVin = FlowOption(OPTION_ENTER_VIN, "Ввести VIN")
    match (gap) {
        case "make_model" => ask(state, PendingQuestion("make_model"),
            "${lead}Напишите марку и модель автомобиля, например «Ford Focus».", [enterVin])
        case "model" => ask(state, PendingQuestion("model"),
            "${lead}Какая модель ${(state.described ?? VehicleSpec()).make}?", [enterVin])
        case "year" => ask(state, PendingQuestion("year"), "${lead}Какого года ${vehicle}?", [enterVin])
        case "engine" => ask(state, PendingQuestion("engine"),
            "${lead}Какой объём двигателя у ${vehicle}? Например, 2.0. Подберу по похожему автомобилю из нашей базы. Если под " +
            "рукой есть VIN — пришлите его: VIN точнее, чем марка, модель и год.",
            [FlowOption(OPTION_ENGINE_UNKNOWN, "Не знаю объём"), enterVin])
        case _ => None
    }
}

func startNoVinPath(state: VehicleState, lead!: String = ""): FlowOutcome {
    state.identificationSource = ""
    if (let Some(question) <- askSpec(state, lead: lead)) {
        return question
    }
    if (state.described.isSome() && state.referenceMissFor == describedText(state)) {
        return ask(state, PendingQuestion("identify"), "${lead}Я уже проверил: ${describedText(state)} в нашей базе нет, а без VIN " +
            "точно подобрать деталь не получится. Пришлите VIN или фото техпаспорта — или напишите, что ещё известно о машине " +
            "(двигатель, коробка), и я проверю снова.", [FlowOption(OPTION_ENTER_VIN, "Ввести VIN"),
            FlowOption(OPTION_SEND_PHOTO, "Отправить фото")])
    }
    lookupReference(state)
}

func lookupReference(state: VehicleState): FlowOutcome {
    let described = state.described ?? VehicleSpec()
    state.pending = PendingQuestion("lookup")
    let outcome = FlowOutcome("pending", state)
    let effect = FlowEffect("lookup_reference")
    effect.vehicle = VehicleSpec(described.make, described.model, described.year, described.engine)
    effect.modelKeys = modelKeysFor(described.make, described.model)
    outcome.effect = effect
    outcome
}

public func consentCard(state: VehicleState): FlowOutcome {
    let candidate = state.reference ?? ReferenceCar()
    let unknown = ArrayList<String>()
    if (candidate.matchedEngine == "unknown") {
        unknown.add("объём двигателя в базе не указан — совпадение по двигателю не подтверждено")
    }
    if (candidate.matchedYear == "unknown") {
        unknown.add("год в базе не указан — совпадение по году не подтверждено")
    }
    let lines = ArrayList<String>(["Найден справочный автомобиль:", candidate.line()])
    if (!unknown.isEmpty()) {
        lines.add("Внимание: ${String.join(unknown.toArray(), delimiter: "; ")}.")
    }
    lines.add(all: ["", REFERENCE_CAUTION, "", "Продолжить?"])
    let pending = PendingQuestion("consent")
    pending.referenceId = candidate.id
    pending.consentKey = consentKeyOf(state)
    ask(state, pending, String.join(lines.toArray(), delimiter: "\n"), [FlowOption(OPTION_CONSENT_YES, "ОК, продолжить"),
        FlowOption(OPTION_CONSENT_NO, "Нет"), FlowOption(OPTION_REAL_VIN, "Отправить VIN / фото", secondary: true)])
}

func searchOutcome(state: VehicleState, identificationSource: String, vin!: String = "", persistVin!: Bool = false,
    carId!: ?Int64 = None): FlowOutcome {
    state.pending = None
    if (identificationSource != "") {
        state.identificationSource = identificationSource
    }
    let outcome = FlowOutcome("active", state)
    let effect = FlowEffect("search")
    effect.identificationSource = state.identificationSource
    effect.vin = vin
    effect.persistVin = persistVin
    effect.carId = carId
    outcome.effect = effect
    outcome
}

func selectionIsReference(state: VehicleState): Bool {
    state.selection.map { chosen: VehicleSelection => chosen.kind == "reference" } ?? false
}

func afterConsent(state: VehicleState, context: FlowContext): FlowOutcome {
    if (context.authenticated && state.garageReferenceId.isNone() && !selectionIsReference(state)) {
        return ask(state, PendingQuestion("garage_reference"),
            "Сохранить ${describedText(state)} в гараже со справочным VIN для подбора? Это не VIN вашего автомобиля.",
            [FlowOption(OPTION_GARAGE_REF_ADD, "Добавить со справочным VIN"), FlowOption(OPTION_GARAGE_SKIP, "Не добавлять")])
    }
    searchOutcome(state, if (selectionIsReference(state)) { "reference_garage" } else { "reference" })
}

func afterActualVin(state: VehicleState, context: FlowContext): FlowOutcome {
    let actual = state.actualVin ?? ActualVin()
    if (let Some(carId) <- actual.carId) {
        return searchOutcome(state, "garage_vin", vin: actual.vin, carId: carId)
    }
    if (context.authenticated) {
        return ask(state, PendingQuestion("garage_vin"), "Добавить ${actual.vehicle.describe()} в ваш гараж?",
            [FlowOption(OPTION_GARAGE_ADD, "Добавить"), FlowOption(OPTION_GARAGE_SKIP, "Не добавлять")])
    }
    searchOutcome(state, actual.source, vin: actual.vin)
}

func applyModifiers(parts: ArrayList<VehiclePart>, modifiers: PartModifiers): ?ArrayList<VehiclePart> {
    if ((modifiers.position == "" && modifiers.side == "" && modifiers.quantity == 0) || parts.isEmpty()) {
        return None
    }
    let unpositioned = parts.toArray() |> filter { part: VehiclePart => part.position == "" } |> collectArray
    let targets = if (modifiers.position != "" && !unpositioned.isEmpty()) { unpositioned } else { [parts[parts.size - 1]] }
    parts.toArray() |> map { part: VehiclePart =>
        if (!(targets |> any { target: VehiclePart => refEq(target, part) })) {
            return part
        }
        let updated = part.copy()
        if (modifiers.position != "") {
            updated.position = modifiers.position
            updated.positionWord = modifiers.positionWord
        }
        if (modifiers.side != "") {
            updated.side = modifiers.side
            updated.sideWord = modifiers.sideWord
        }
        if (modifiers.quantity > 0) {
            updated.quantity = modifiers.quantity
        }
        updated
    } |> collectArrayList
}

func mentionSpec(mention: VehicleMention): VehicleSpec {
    VehicleSpec(mention.make, mention.model, mention.year, mention.engine)
}

func mergeDescribed(described: ?VehicleSpec, mention: VehicleSpec): VehicleSpec {
    let base = described ?? VehicleSpec()
    if (base.make != "" && mention.make != "" && !sameVehicleMake(base.make, mention.make)) {
        return VehicleSpec(mention.make, mention.model, mention.year, mention.engine)
    }
    let merged = VehicleSpec(if (mention.make != "") { mention.make } else { base.make },
        if (mention.model != "") { mention.model } else { base.model }, mention.year ?? base.year,
        if (mention.engine != "") { mention.engine } else { base.engine })
    merged.engineUnknown = base.engineUnknown
    merged
}

func differsFrom(described: ?VehicleSpec, mention: VehicleMention): Bool {
    let spec = described ?? return false
    (mention.make != "" && spec.make != "" && !sameVehicleMake(mention.make, spec.make)) ||
        (mention.model != "" && spec.model != "" && !sameVehicleModel(mention.model, spec.model))
}

public func selectionMatches(selection: ?VehicleSelection, mention: ?VehicleMention): Bool {
    let chosen = selection ?? return false
    let named = mention ?? return false
    if (chosen.make == "" && chosen.model == "") {
        return false
    }
    if (named.make != "" && !sameVehicleMake(chosen.make, named.make)) {
        return false
    }
    if (named.model != "" && !sameVehicleModel(chosen.model, named.model)) {
        return false
    }
    if (let (Some(asked), Some(owned)) <- (named.year, chosen.year)) {
        if (asked != owned) {
            return false
        }
    }
    named.make != "" || named.model != ""
}

public class StartedRequest {
    StartedRequest(public let state: VehicleState, public let mention: ?VehicleMention) {}
}

public func startRequest(text: String, selection: VehicleSelection): ?StartedRequest {
    let mention = parseVehicleMention(text)
    let parts = parsePartRequests(prepareRequestText(text).text, vehicleSpan: mention.map { found: VehicleMention => found.span } ??
        "")
    if (parts.isEmpty()) {
        return None
    }
    let selectedVin = selection.kind == "car" && selection.vin != ""
    if (mention.isSome() && selectedVin && selectionMatches(selection, mention)) {
        return None
    }
    if (mention.isNone() && selectedVin) {
        return None
    }
    let state = VehicleState()
    state.parts = ArrayList<VehiclePart>(parts)
    state.described = mention.map { found: VehicleMention => mentionSpec(found) }
    state.selection = selection
    StartedRequest(state, mention)
}

public func openRequest(state: VehicleState, mention: ?VehicleMention, context: FlowContext): FlowOutcome {
    let selection = state.selection ?? VehicleSelection.none()
    if (mention.isNone() && selection.kind == "reference" && selection.reference.isSome()) {
        state.reference = selection.reference
        state.described = selection.described
        state.identificationSource = "reference_garage"
        return consentCard(state)
    }
    if (let Some(named) <- mention) {
        if (named.ambiguous == "make_only") {
            let pending = PendingQuestion("model")
            pending.thenIdentify = true
            return ask(state, pending, "Какая модель ${named.make}? Напишите модель, чтобы я подобрал ${partsSummary(partsArray(state))}.",
                [FlowOption(OPTION_ENTER_VIN, "Ввести VIN")])
        }
        if (named.make != "" && named.model != "" && named.year.isSome()) {
            return startNoVinPath(state)
        }
    }
    let mismatch = if (mention.isSome() && selection.kind != "none" && selection.kind != "session" &&
        !selectionMatches(selection, mention)) {
        selection.displayLabel()
    } else {
        ""
    }
    identifyQuestion(state, mismatch: mismatch)
}

func withLead(outcome: FlowOutcome, lead: String): FlowOutcome {
    if (lead != "") {
        if (let Some(reply) <- outcome.reply) {
            outcome.reply = FlowReply("${lead}${reply.text}", reply.options)
        }
    }
    outcome
}

func reask(state: VehicleState, lead: String): FlowOutcome {
    let question = state.question
    if (question == "consent") {
        return withLead(consentCard(state), lead)
    }
    if (SPEC_QUESTIONS.contains(question)) {
        return askSpec(state, lead: lead) ?? identifyQuestion(state, lead: lead)
    }
    match (question) {
        case "enter_vin" => ask(state, state.pending.getOrThrow(),
            "${lead}Напишите VIN — 17 символов (латинские буквы и цифры). Он есть в техпаспорте и под лобовым стеклом.",
            [FlowOption(OPTION_SEND_PHOTO, "Отправить фото"), FlowOption(OPTION_NO_VIN, "VIN нет")])
        case "send_photo" => ask(state, state.pending.getOrThrow(), "${lead}Пришлите фото техпаспорта — сторону, где указан VIN.",
            [FlowOption(OPTION_ENTER_VIN, "Ввести VIN"), FlowOption(OPTION_NO_VIN, "VIN нет")])
        case "garage_vin" => withLead(afterActualVin(state, FlowContext(true)), lead)
        case "garage_reference" => withLead(afterConsent(state, FlowContext(true)), lead)
        case "choose_reference" => chooseReference(state, lead: lead)
        case "vin_conflict" => vinConflictQuestion(state, lead: lead)
        case "photo_confirm" => photoConfirm(state, lead: lead)
        case "selection_changed" => selectionChangedQuestion(state, state.pending.getOrThrow().selection ?? VehicleSelection.none(),
            lead: lead)
        case _ => identifyQuestion(state, lead: lead)
    }
}

func chooseReference(state: VehicleState, lead!: String = ""): FlowOutcome {
    let lines = ArrayList<String>()
    let options = ArrayList<FlowOption>()
    for (i in 0..state.candidates.size) {
        let candidate = state.candidates[i]
        lines.add("${i + 1}. ${candidate.line()}")
        let year = if (candidate.yearText != "") { " ${candidate.yearText}" } else { "" }
        let engine = if (candidate.engine != "") { " ${candidate.engine}" } else { "" }
        options.add(FlowOption("${REFERENCE_OPTION_PREFIX}${candidate.id}", "${i + 1}. ${candidate.title}${year}${engine}"))
    }
    options.add(FlowOption(OPTION_NO_CANDIDATE, "Нет подходящего"))
    ask(state, PendingQuestion("choose_reference"),
        "${lead}В нашей базе есть несколько похожих автомобилей. Какой ближе к вашему?\n${String.join(lines.toArray(), delimiter: "\n")}",
        options.toArray())
}

func vinConflictQuestion(state: VehicleState, lead!: String = ""): FlowOutcome {
    let resolved = (state.vinConflict ?? ActualVin()).vehicle.describe()
    let described = describedText(state)
    ask(state, PendingQuestion("vin_conflict"),
        "${lead}По этому VIN найден ${resolved}, а вы спрашивали про ${described}. Для какого автомобиля искать?",
        [FlowOption(OPTION_USE_VIN_VEHICLE, resolved), FlowOption(OPTION_USE_DESCRIBED, described)])
}

func photoConfirm(state: VehicleState, lead!: String = ""): FlowOutcome {
    let photo = state.photo ?? PhotoReading()
    let vehicle = String.join([photo.make, photo.model, photo.year.map { y: Int64 => y.toString() } ?? ""] |>
        filter { piece: String => piece != "" } |> collectArray, delimiter: " ")
    ask(state, PendingQuestion("photo_confirm"),
        "${lead}На фото распознано:\nVIN: ${photo.vin}${if (vehicle != "") { "\nАвтомобиль: ${vehicle}" } else { "" }}\nВсё верно?",
        [FlowOption(OPTION_PHOTO_OK, "Да, верно"), FlowOption(OPTION_ENTER_VIN, "Ввести VIN вручную"),
        FlowOption(OPTION_SEND_PHOTO, "Другое фото")])
}

func selectionChangedQuestion(state: VehicleState, selection: VehicleSelection, lead!: String = ""): FlowOutcome {
    let old = match (state.described) {
        case Some(spec) => spec.describe()
        case None => (state.selection ?? VehicleSelection.none()).displayLabel()
    }
    let pending = PendingQuestion("selection_changed")
    pending.previous = state.pending
    pending.selection = selection
    ask(state, pending, "${lead}Внизу выбран ${selection.displayLabel()}. Искать ${partsSummary(partsArray(state))} для него вместо ${old}?",
        [FlowOption(OPTION_SELECTION_NEW, "Да, для ${selection.displayLabel()}"), FlowOption(OPTION_SELECTION_KEEP, "Нет, для ${old}")])
}

func resolveVinEffect(state: VehicleState, vin: String, source: String): FlowOutcome {
    let pending = PendingQuestion("resolving_vin")
    pending.source = source
    state.pending = pending
    let outcome = FlowOutcome("pending", state)
    let effect = FlowEffect("resolve_vin")
    effect.vin = vin
    effect.source = source
    outcome.effect = effect
    outcome
}

func choose(state: VehicleState, optionId: String, context: FlowContext): ?FlowOutcome {
    let question = state.question
    match (optionId) {
        case _ where optionId == OPTION_ENTER_VIN || optionId == OPTION_REAL_VIN =>
            state.pending = PendingQuestion("enter_vin")
            reask(state, "")
        case _ where optionId == OPTION_SEND_PHOTO =>
            state.pending = PendingQuestion("send_photo")
            reask(state, "")
        case _ where optionId == OPTION_NO_VIN || optionId == OPTION_USE_DESCRIBED =>
            state.vinConflict = None
            state.actualVin = None
            startNoVinPath(state)
        case _ where optionId == OPTION_ENGINE_UNKNOWN =>
            if (question != "engine") {
                return None
            }
            let described = state.described ?? VehicleSpec()
            let unknown = VehicleSpec(described.make, described.model, described.year, "")
            unknown.engineUnknown = true
            state.described = unknown
            lookupReference(state)
        case _ where optionId == OPTION_CONSENT_YES =>
            if (question != "consent" || state.pending.getOrThrow().consentKey != consentKeyOf(state)) {
                return None
            }
            state.consentReferenceId = state.reference.map { car: ReferenceCar => car.id }
            state.consentKey = consentKeyOf(state)
            afterConsent(state, context)
        case _ where optionId == OPTION_CONSENT_NO =>
            if (question != "consent") {
                return None
            }
            state.reference = None
            state.consentReferenceId = None
            state.consentKey = ""
            ask(state, PendingQuestion("identify"),
                "Хорошо, по справочной базе подбирать не буду. Запрос ${partsSummary(partsArray(state))} сохранён — пришлите VIN или фото " +
                "техпаспорта, и я продолжу.", IDENTIFY_OPTIONS |> filter { option: FlowOption => option.id != OPTION_NO_VIN } |>
                collectArray)
        case _ where optionId == OPTION_GARAGE_ADD =>
            if (question != "garage_vin") {
                return None
            }
            state.garageDecision = "add"
            let outcome = FlowOutcome("pending", state)
            outcome.effect = FlowEffect("save_garage_vin")
            outcome
        case _ where optionId == OPTION_GARAGE_REF_ADD =>
            if (question != "garage_reference" || !state.consented) {
                return None
            }
            state.garageDecision = "add"
            let outcome = FlowOutcome("pending", state)
            outcome.effect = FlowEffect("save_garage_reference")
            outcome
        case _ where optionId == OPTION_GARAGE_SKIP =>
            if (question == "garage_vin") {
                state.garageDecision = "declined"
                let actual = state.actualVin ?? ActualVin()
                return searchOutcome(state, actual.source, vin: actual.vin)
            }
            if (question == "garage_reference") {
                state.garageDecision = "declined"
                return searchOutcome(state, "reference")
            }
            None
        case _ where optionId == OPTION_USE_VIN_VEHICLE =>
            if (question != "vin_conflict") {
                return None
            }
            let conflict = state.vinConflict ?? ActualVin()
            state.described = VehicleSpec(conflict.vehicle.make, conflict.vehicle.model, conflict.vehicle.year, "")
            state.actualVin = conflict
            state.vinConflict = None
            afterActualVin(state, context)
        case _ where optionId == OPTION_PHOTO_OK =>
            if (question != "photo_confirm") {
                return None
            }
            let vin = (state.photo ?? PhotoReading()).vin
            state.photo = None
            resolveVinEffect(state, vin, "photo_vin")
        case _ where optionId == OPTION_NO_CANDIDATE =>
            if (question != "choose_reference") {
                return None
            }
            state.candidates = ArrayList<ReferenceCar>()
            ask(state, PendingQuestion("identify"),
                "Тогда для точного подбора ${partsSummary(partsArray(state))} нужен VIN или фото техпаспорта. Если их нет — напишите, " +
                "и менеджер поможет вручную.", [FlowOption(OPTION_ENTER_VIN, "Ввести VIN"), FlowOption(OPTION_SEND_PHOTO, "Отправить фото")])
        case _ where optionId == OPTION_SELECTION_NEW =>
            if (question != "selection_changed") {
                return None
            }
            let switched = state.pending.getOrThrow().selection
            state.pending = None
            let outcome = FlowOutcome("closed", state)
            let effect = FlowEffect("switch_selection")
            effect.selection = switched
            outcome.effect = effect
            outcome
        case _ where optionId == OPTION_SELECTION_KEEP =>
            if (question != "selection_changed") {
                return None
            }
            state.pending = state.pending.getOrThrow().previous
            reask(state, "Хорошо, продолжаем для прежнего автомобиля. ")
        case _ =>
            if (optionId.startsWith(REFERENCE_OPTION_PREFIX) && question == "choose_reference") {
                let candidate = (state.candidates |> filter { car: ReferenceCar => "${REFERENCE_OPTION_PREFIX}${car.id}" == optionId } |>
                    first) ?? return None
                state.reference = candidate
                state.candidates = ArrayList<ReferenceCar>()
                return consentCard(state)
            }
            None
    }
}

func yesNoOptions(question: String): ?(String, String) {
    match (question) {
        case "consent" => (OPTION_CONSENT_YES, OPTION_CONSENT_NO)
        case "garage_vin" => (OPTION_GARAGE_ADD, OPTION_GARAGE_SKIP)
        case "garage_reference" => (OPTION_GARAGE_REF_ADD, OPTION_GARAGE_SKIP)
        case "photo_confirm" => (OPTION_PHOTO_OK, OPTION_ENTER_VIN)
        case "selection_changed" => (OPTION_SELECTION_NEW, OPTION_SELECTION_KEEP)
        case _ => None
    }
}

func leadingDigit(text: String): ?Int64 {
    let runes = text.trimAscii().toRuneArray()
    if (runes.isEmpty() || !isDigitRune(runes[0]) || (runes.size > 1 && isWordRune(runes[1]))) {
        return None
    }
    Int64.parse(String(runes[0..1]))
}

func typed(state: VehicleState, text: String, images: Array<String>, context: FlowContext): ?FlowOutcome {
    let trimmed = text.trimAscii()
    let question = state.question
    let intent = readReplyIntent(trimmed)
    if (!images.isEmpty() && readVin(trimmed).isNone() && PHOTO_QUESTIONS.contains(question)) {
        state.pending = PendingQuestion("reading_photo")
        let outcome = FlowOutcome("pending", state)
        let effect = FlowEffect("extract_photo")
        effect.images = images
        outcome.effect = effect
        return outcome
    }
    if (intent == "cancel") {
        state.pending = None
        let outcome = FlowOutcome("closed", state)
        outcome.reply = FlowReply("Хорошо, подбор отменён. Напишите, когда понадобится другая деталь.", [])
        return outcome
    }
    if (let Some(vin) <- readVin(trimmed)) {
        if (question != "vin_conflict") {
            return resolveVinEffect(state, vin, "customer_vin")
        }
    }
    if (let Some(malformed) <- readMalformedVin(trimmed)) {
        if (!namesPart(trimmed)) {
            state.pending = PendingQuestion("enter_vin")
            return reask(state,
                "«${malformed}» не похоже на VIN: в VIN ровно 17 символов, латинские буквы (без I, O, Q) и цифры. ")
        }
    }
    let mention = parseVehicleMention(trimmed)
    let newParts = parsePartRequests(prepareRequestText(trimmed).text,
        vehicleSpan: mention.map { found: VehicleMention => found.span } ?? "")
    if (let Some(named) <- mention) {
        if (differsFrom(state.described, named)) {
            let next = VehicleState()
            next.parts = if (newParts.isEmpty()) { state.parts } else { ArrayList<VehiclePart>(newParts) }
            next.selection = state.selection
            next.described = mergeDescribed(None, mentionSpec(named))
            return openRequest(next, mention, context)
        }
    }
    var noted = ""
    if (!newParts.isEmpty()) {
        let known = HashSet<String>(state.parts |> map { part: VehiclePart => part.name } |> collectArray)
        let added = newParts |> filter { part: VehiclePart => !known.contains(part.name) } |> collectArray
        let merged = state.parts |> map { part: VehiclePart =>
            (newParts |> filter { fresh: VehiclePart => fresh.name == part.name } |> first) ?? part
        } |> collectArrayList
        merged.add(all: added)
        state.parts = merged
        noted = "Добавил в запрос: ${partsSummary(newParts)}. "
    } else if (let Some(updated) <- applyModifiers(state.parts, readModifiers(trimmed))) {
        state.parts = updated
        noted = "Учёл: ${partsSummary(updated.toArray())}. "
    }
    let year = readYear(trimmed)
    let engine = readDisplacement(trimmed) ?? ""
    if (mention.isSome() || year.isSome() || engine != "") {
        let spoken = match (mention) {
            case Some(named) => mentionSpec(named)
            case None => VehicleSpec("", "", year, engine)
        }
        let described = mergeDescribed(state.described, spoken)
        described.year = year ?? described.year
        if (engine != "") {
            described.engine = engine
        }
        state.described = described
    }
    if (intent == "no_vin") {
        state.actualVin = None
        return startNoVinPath(state, lead: noted)
    }
    if (DETAIL_QUESTIONS.contains(question)) {
        let thenIdentify = state.pending.map { p: PendingQuestion => p.thenIdentify } ?? false
        if (thenIdentify && (state.described.map { spec: VehicleSpec => spec.model != "" } ?? false)) {
            return identifyQuestion(state, lead: noted)
        }
        if (mention.isSome() || year.isSome() || engine != "" || noted != "") {
            return startNoVinPath(state, lead: noted)
        }
    }
    if (let Some((yes, no)) <- yesNoOptions(question)) {
        if (intent == "yes" || intent == "no") {
            return choose(state, if (intent == "yes") { yes } else { no }, context)
        }
    }
    if (question == "consent" && (noted != "" || mention.isSome())) {
        state.consentReferenceId = None
        state.consentKey = ""
        return consentCard(state)
    }
    if (intent == "enter_vin") {
        return choose(state, OPTION_ENTER_VIN, context)
    }
    if (intent == "send_photo") {
        return choose(state, OPTION_SEND_PHOTO, context)
    }
    if (question == "choose_reference") {
        if (let Some(index) <- leadingDigit(trimmed)) {
            if (index >= 1 && index <= state.candidates.size) {
                return choose(state, "${REFERENCE_OPTION_PREFIX}${state.candidates[index - 1].id}", context)
            }
        }
    }
    if (noted != "" || mention.isSome() || year.isSome() || engine != "") {
        return reask(state, noted)
    }
    reask(state, "Не понял ответ. ")
}

public func reduceVehicle(stateIn: ?VehicleState, event: FlowEvent, context: FlowContext): ?FlowOutcome {
    let state = stateIn.map { stored: VehicleState => stored.copy() } ?? VehicleState()
    match (event) {
        case Choice(optionId) => choose(state, optionId, context)
        case Message(text, images) => typed(state, text, images, context)
        case VinResolved(result) =>
            if (!result.recognized) {
                return ask(state, PendingQuestion("enter_vin"),
                    "Не удалось найти автомобиль по этому VIN. Проверьте VIN и пришлите ещё раз — или выберите «VIN нет».",
                    [FlowOption(OPTION_SEND_PHOTO, "Отправить фото"), FlowOption(OPTION_NO_VIN, "VIN нет")])
            }
            let actual = ActualVin()
            actual.vin = result.vin
            actual.vehicle = VehicleSpec(result.make, result.model, result.year, "")
            actual.source = state.pending.flatMap { p: PendingQuestion => if (p.source == "") { None } else { p.source } } ??
                "customer_vin"
            actual.carId = context.ownedVins.get(result.vin)
            if (let Some(described) <- state.described) {
                if ((described.make != "" && !sameVehicleMake(described.make, actual.vehicle.make)) ||
                    (described.model != "" && actual.vehicle.model != "" && !sameVehicleModel(described.model, actual.vehicle.model))) {
                    state.vinConflict = actual
                    return vinConflictQuestion(state)
                }
            }
            state.actualVin = actual
            state.reference = None
            state.consentReferenceId = None
            state.consentKey = ""
            afterActualVin(state, context)
        case PhotoExtracted(result) =>
            if (!result.readable) {
                return ask(state, PendingQuestion("send_photo"),
                    "Не получилось прочитать техпаспорт на фото. Пришлите, пожалуйста, более чёткое фото стороны с VIN — или введите " +
                    "VIN вручную.", [FlowOption(OPTION_ENTER_VIN, "Ввести VIN"), FlowOption(OPTION_NO_VIN, "VIN нет")])
            }
            let vin = readVin(result.vin)
            if (!result.vinCertain || vin.isNone()) {
                let shown = if (result.vin != "") {
                    " Удалось прочитать: «${result.vin}» — часть символов неразборчива, исправлять их наугад я не буду."
                } else {
                    ""
                }
                return ask(state, PendingQuestion("enter_vin"),
                    "VIN на фото читается неуверенно.${shown} Пришлите более чёткое фото или введите VIN вручную.",
                    [FlowOption(OPTION_SEND_PHOTO, "Другое фото"), FlowOption(OPTION_NO_VIN, "VIN нет")])
            }
            let photo = PhotoReading()
            photo.vin = vin.getOrThrow()
            photo.make = result.make
            photo.model = result.model
            photo.year = result.year
            state.photo = photo
            photoConfirm(state)
        case ReferenceCandidates(candidates) =>
            if (candidates.isEmpty()) {
                state.candidates = ArrayList<ReferenceCar>()
                state.referenceMissFor = describedText(state)
                return ask(state, PendingQuestion("identify"),
                    "В нашей базе нет похожего автомобиля для ${describedText(state)}. Пришлите VIN или фото техпаспорта для точного " +
                    "подбора — или напишите, и менеджер поможет вручную.",
                    [FlowOption(OPTION_ENTER_VIN, "Ввести VIN"), FlowOption(OPTION_SEND_PHOTO, "Отправить фото")])
            }
            if (candidates.size == 1) {
                state.reference = candidates[0]
                state.candidates = ArrayList<ReferenceCar>()
                return consentCard(state)
            }
            state.candidates = ArrayList<ReferenceCar>(candidates)
            chooseReference(state)
        case GarageSaved(result) =>
            let note = if (result.ok) {
                ""
            } else {
                "${if (result.message == "") { "Не удалось сохранить автомобиль в гараж." } else { result.message }} Продолжаю подбор без " +
                    "сохранения.\n"
            }
            if (state.question == "garage_vin" || state.actualVin.isSome()) {
                let carId = if (result.ok) { result.carId } else { None<Int64> }
                let actual = state.actualVin ?? ActualVin()
                actual.carId = carId
                state.actualVin = actual
                state.garageSaved = true
                state.garageCarId = carId
                let outcome = searchOutcome(state, if (carId.isSome()) { "garage_vin" } else { actual.source }, vin: actual.vin,
                    persistVin: carId.isSome(), carId: carId)
                outcome.note = note
                return outcome
            }
            state.garageSaved = true
            state.garageReferenceId = if (result.ok) { result.referenceGarageId } else { None }
            let outcome = searchOutcome(state, if (result.ok) { "reference_garage" } else { "reference" })
            outcome.note = note
            outcome
    }
}

public func reconcileSelection(state: VehicleState, selection: VehicleSelection): ?FlowOutcome {
    if (state.pending.isNone()) {
        return None
    }
    let current = state.selection.map { chosen: VehicleSelection => chosen.key } ?? "none"
    if (current == selection.key || selection.kind == "session" || selection.kind == "none") {
        return None
    }
    selectionChangedQuestion(state.copy(), selection)
}
