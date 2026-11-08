package carmax_server.parts

import std.collection.*
import std.convert.*
import std.env.*
import std.time.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.util.*

const DEFAULT_FITMENT_BUDGET_MILLIS = 25_000
const FITMENT_TEMPERATURE = 0.1
const MAX_APPLIES_TO = 8
const MAX_LISTED_ENGINES = 8
let CARTYPES_REJECTIONS = ["cartypes_make_not_found", "cartypes_model_not_found", "cartypes_year_out_of_range",
    "cartypes_engine_not_listed"]

public class WebFitment {
    public var verdict = "unknown"
    public var skipped = ""
    public var confidence: ?String = None
    public var reason = ""
    public var appliesTo = ArrayList<String>()
    public var supersededBy = ""
    public var correctOem = ""
    public var grounded = false
    public var groundingDomains = ArrayList<String>()

    public prop applied: Bool {
        get() { verdict != "unknown" }
    }

    public static func unknown(skipped: String): WebFitment {
        let result = WebFitment()
        result.skipped = skipped
        result
    }
}

public class FitmentGate {
    public FitmentGate(public let applicable: Bool, public let decision: String, public let rossko: FitmentVerdict,
        public let web: WebFitment) {}
}

public func fitmentCheckEnabled(): Bool {
    (getVariable("GEMINI_FITMENT_CHECK") ?? "on").toAsciiLower() != "off"
}

public func fitmentCheckBudget(): Duration {
    match (Int64.tryParse(getVariable("GEMINI_FITMENT_BUDGET_MS") ?? "")) {
        case Some(millis) where millis > 0 => Duration.millisecond * millis
        case _ => Duration.millisecond * DEFAULT_FITMENT_BUDGET_MILLIS
    }
}

public func buildFitmentQuery(oemCode: String, carDescriptor: String, vin: String): String {
    "${oemCode} проверь подходить ли эта оригинальная деталь на ${carDescriptor |> orDefault("неизвестный автомобиль")} VIN номер ${vin |> orDefault("не указан")}"
}

public func buildFitmentPrompt(oemCode: String, partName: String, context: CarContext, vin: String,
    rosskoEvidence: ?FitmentVerdict): String {
    let year = context.year.map { y: Int64 => y.toString() } ?? ""
    """
Ты эксперт по оригинальным автозапчастям. Проверь применимость номера.
ЗАПРОС:
${buildFitmentQuery(oemCode, context.descriptor, vin)}
АВТОМОБИЛЬ:
${vehicleBlock(context)}
ПРОВЕРЯЕМАЯ ДЕТАЛЬ:
Оригинальный номер: ${oemCode}
Название: ${partName |> orDefault("не указано")}
ЧТО УЖЕ ИЗВЕСТНО:
${evidenceBlock(rosskoEvidence)}
ИНСТРУКЦИИ:
1. Обязательно используй Google Search. Ищи по самому номеру и по автомобилю:
   "${oemCode}"
   "${oemCode} применимость"
   "${oemCode} ${context.make} ${context.model}"
   "${oemCode} fitment ${context.make} ${context.model} ${year}"
2. Сначала установи, для каких автомобилей вообще выпускается этот номер:
   производитель, модели, годы выпуска, поколения, двигатели, рынки.
3. Только потом решай, входит ли автомобиль выше в этот список. Не подгоняй
   пункт 2 под желаемый ответ.
4. Особое внимание: поколение и рестайлинг, дата выпуска, вариант двигателя,
   рынок (Европа / США / Япония / Азия), лево/право, перед/зад, ABS/не-ABS.
5. Если номер заменён более новым (superseded), это всё равно применимость —
   укажи актуальный номер в "supersededBy", но "fits" оставь по исходному.
6. Если достоверных данных нет — верни "fits": null. Пустой ответ честный и
   полезный; выдуманный приводит к продаже не той детали живому клиенту.
Верни СТРОГО JSON, без markdown и без блоков кода:
{
  "fits": true,
  "confidence": "high",
  "appliesTo": ["модель (годы, двигатель)"],
  "supersededBy": "",
  "reason": "",
  "correctOem": ""
}
"fits" — true / false / null (null = достоверно установить не удалось).
"confidence" — ровно "high", "medium" или "low".
"correctOem" — заполняй только если "fits" false И ты нашёл правильный номер.
"""
}

public func verifyFitmentOnWeb(oemCode: String, partName: String, context: ?CarContext, vin: String,
    rosskoEvidence: ?FitmentVerdict, deadline: MonoTime, client: GenAI): WebFitment {
    if (!fitmentCheckEnabled()) {
        return WebFitment.unknown("disabled")
    }
    if (!geminiConfigured()) {
        return WebFitment.unknown("not_configured")
    }
    if (oemCode.trimAscii() == "") {
        return WebFitment.unknown("no_oem")
    }
    let car = match (context) {
        case Some(found) where found.make != "" && found.model != "" => found
        case _ => return WebFitment.unknown("no_car_context")
    }
    let request = GenRequest(buildFitmentPrompt(oemCode, partName, car, vin, rosskoEvidence))
    request.temperature = FITMENT_TEMPERATURE
    request.googleSearch = true
    request.deadline = deadline
    request.meta.put("stage", JsonString("oem_fitment"))
    request.meta.put("oem", JsonString(oemCode))
    println("[GeminiFitment] asking the web: ${buildFitmentQuery(oemCode, car.descriptor, maskIdentifier(vin))}")
    let response = try { client.generate(request) } catch (_: Exception) { return WebFitment.unknown("call_failed") }
    let parsed = try { extractJson(response.text) } catch (_: AiError) { return WebFitment.unknown("unparseable") }
    let result = WebFitment()
    result.verdict = match (parsed.get("fits")) {
        case Some(fits: JsonBool) => if (fits.getValue()) { "fits" } else { "not_fits" }
        case _ => "unknown"
    }
    let confidence = jsonText(parsed, "confidence").toAsciiLower()
    result.confidence = if (confidence == "high" || confidence == "medium" || confidence == "low") { confidence } else { None }
    for (item in parsed.get("appliesTo").flatMap { v: JsonValue => v as JsonArray }?.getItems() ?? ArrayList<JsonValue>()) {
        if (let Some(text) <- (item as JsonString)) {
            if (text.getValue().trimAscii() != "" && result.appliesTo.size < MAX_APPLIES_TO) {
                result.appliesTo.add(text.getValue().trimAscii())
            }
        }
    }
    result.reason = jsonText(parsed, "reason").trimAscii()
    result.supersededBy = jsonText(parsed, "supersededBy").trimAscii()
    result.correctOem = jsonText(parsed, "correctOem").trimAscii()
    result.grounded = response.grounded
    result.groundingDomains = groundingDomains(response)
    let outcome = JsonObject()
    outcome.put("verdict", JsonString(result.verdict))
    outcome.put("confidence", result.confidence.map { c: String => (JsonString(c) as JsonValue).getOrThrow() } ?? JsonNull())
    outcome.put("appliesTo", JsonArray(result.appliesTo |> map { a: String => (JsonString(a) as JsonValue).getOrThrow() } |> collectArrayList))
    noteOutcome(response, outcome)
    result
}

public func rosskoRejectedFitment(rossko: FitmentVerdict): Bool {
    !rossko.matched && CARTYPES_REJECTIONS.contains(rossko.reason)
}

public func askWebUnlessConfirmed(rossko: FitmentVerdict): Bool {
    !rossko.matched
}

public func verifyOriginalPartFitment(oemCode: String, posture: String, checkFitment: () -> FitmentVerdict,
    checkWeb: (FitmentVerdict, MonoTime) -> WebFitment, webDeadline!: ?MonoTime = None,
    vinCatalogConfirmed!: Bool = false, shouldAskWeb!: (FitmentVerdict) -> Bool = askWebUnlessConfirmed): FitmentGate {
    let open = posture == "open"
    if (vinCatalogConfirmed) {
        println("[GeminiFitment] stage 0 this VIN's own catalog lists ${oemCode} — applicable, no other check needed")
        return FitmentGate(true, "vin_catalog_confirmed", FitmentVerdict(false, "not_needed"), WebFitment.unknown("not_needed"))
    }
    let rossko = checkFitment()
    if (!shouldAskWeb(rossko)) {
        return FitmentGate(rossko.matched || open, if (rossko.matched) { "rossko_confirmed" } else { "web_not_asked" }, rossko,
            WebFitment.unknown("not_needed"))
    }
    let ownBudget = MonoTime.now() + fitmentCheckBudget()
    let deadline = match (webDeadline) {
        case Some(ceiling) where ceiling < ownBudget => ceiling
        case _ => ownBudget
    }
    let web = checkWeb(rossko, deadline)
    let (applicable, decision) = if (web.verdict == "fits" && !open && !web.grounded) {
        (false, "web_fits_ungrounded")
    } else if (web.verdict == "fits") {
        (true, "web_override_rossko")
    } else if (web.verdict == "not_fits" && rosskoRejectedFitment(rossko)) {
        (false, "both_reject")
    } else if (web.verdict == "not_fits") {
        (open, if (open) { "web_only_reject_kept_open" } else { "web_only_reject" })
    } else {
        (open, if (open) { "unresolved_kept_open" } else { "unresolved_failed_closed" })
    }
    println("[GeminiFitment] ${oemCode}: rossko=${rossko.reason} web=${web.verdict} -> ${decision}")
    FitmentGate(applicable, decision, rossko, web)
}

func vehicleBlock(context: CarContext): String {
    let lines = ArrayList<String>([
        "Марка:     ${context.make |> orDefault("неизвестно")}",
        "Модель:    ${context.model |> orDefault("неизвестно")}",
        "Год:       ${context.year.map { y: Int64 => y.toString() } ?? "неизвестно"}",
        "Двигатель: ${context.engine |> orDefault("неизвестно")}"])
    if (!context.specs.isEmpty()) {
        lines.add("Прочее:    ${String.join(context.specs, delimiter: "; ")}")
    }
    String.join(lines.toArray(), delimiter: "\n")
}

func evidenceBlock(rossko: ?FitmentVerdict): String {
    let evidence = rossko ?? return "Данных каталога поставщика нет."
    let lines = ArrayList<String>()
    if (evidence.matched) {
        lines.add("Каталог поставщика (Rossko) ПОДТВЕРЖДАЕТ применимость по марке/модели/году.")
    } else {
        lines.add("Каталог поставщика (Rossko) не подтвердил применимость. Причина: ${evidence.reason |> orDefault("неизвестна")}.")
        lines.add("Таблица применимости этого поставщика заведомо неполная — отсутствие записи")
        lines.add("НЕ доказывает, что деталь не подходит. Проверь это самостоятельно.")
    }
    if (evidence.engine.engineChecked) {
        let listed = String.join(evidence.engine.engineListed[..min(MAX_LISTED_ENGINES, evidence.engine.engineListed.size)], delimiter: ", ")
        lines.add(if (evidence.engine.engineMatched == Some(true)) {
            "Двигатель автомобиля найден в списке каталога: ${listed}."
        } else {
            "Двигатель автомобиля НЕ найден в списке каталога: ${listed}."
        })
    }
    String.join(lines.toArray(), delimiter: "\n")
}
