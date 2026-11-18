package carmax_server.services

import std.collection.*
import std.regex.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.http.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*
import carmax_server.vendors.*

public const SCRAPE_TOOL = "scrape_website"
const MAX_BARE_NAME_WORDS = 5
const MAX_ORDINAL_DIGITS = 2
const TOOL_REPLY_TOKENS = 800
const OFFER_LIST_LINE = "Подскажите, какой вариант подходит, и я оформлю заказ."
public let CATALOG_UNAVAILABLE_MESSAGE = "⚠️ Каталог запчастей сейчас не ответил — это временный сбой, а не отсутствие детали. " +
    "Напишите «повтори», и я попробую ещё раз."
public let SEARCH_UNAVAILABLE_MESSAGE = "Поиск занял слишком много времени и не успел завершиться. Пожалуйста, повторите запрос."
let VIN_REJECTION_MESSAGE = "Проблема связана с некорректно указанным VIN-номером. Пожалуйста, проверьте и отправьте " +
    "правильный VIN-код автомобиля (17 символов, без пробелов и дефисов)."
let CAR_DETAILS_MESSAGE = "Не удалось определить автомобиль по VIN. Подскажите, пожалуйста, марку, модель, год выпуска и " +
    "объём (или код) двигателя — тогда я найду нужную деталь."
let SELECTION_FILLER = ["вариант", "варианта", "варианты", "вариантов", "номер", "номера", "пункт", "позиция", "позицию",
    "option", "no"]
let ORDINAL_STEMS = ["перв", "втор", "трет", "четв", "пят", "шест", "седьм", "first", "second", "third", "fourth", "fifth",
    "sixth", "seventh"]
let NOT_A_BARE_NAME = ["на", "для", "к", "у", "в", "с", "со", "от", "по", "из", "и", "или", "а", "но", "мне", "нам", "нужен",
    "нужна", "нужно", "нужны", "надо", "есть", "ещё", "еще", "тоже", "также", "какой", "какая", "какие", "сколько", "цена",
    "стоит", "почем", "почём", "наличие", "где", "как", "что", "можно", "дайте", "покажи", "покажите", "найди", "найдите",
    "хочу", "ищу", "такой", "такая", "такие", "же"]
let ADVICE_ONLY_PREFIX = Regex("^\\s*(?:how\\s+(?!much\\b)|when\\b|why\\b|what\\s+(?:is|does)\\b|" +
    "как\\s+(?!купить(?:\\s|$)|найти(?:\\s|$))|когда(?:\\s|$)|почему(?:\\s|$)|что\\s+такое(?:\\s|$)|" +
    "қалай\\s+(?!сатып(?:\\s|$)|табу(?:\\s|$))|қашан(?:\\s|$)|неге(?:\\s|$))")
let PART_OR_LIVE_CATALOG_TERM = Regex("\\b(?:auto\\s+part|spare\\s+part|filter|brake\\s+pad|brake\\s+disc|rotor|alternator|" +
    "starter|tie\\s+rod|bearing|spark\\s+plug|timing\\s+belt|sensor|bumper|headlight|shock\\s+absorber|strut|radiator|clutch|" +
    "battery|water\\s+pump|fuel\\s+pump|gasket|wiper|part\\s+number|oem|analog|alternative|price|stock|availability)\\b|" +
    "запчаст|детал|фильтр|колодк|тормозн|генератор|стартер|рулев|подшипник|свеч|ремень|датчик|бампер|фар|амортизатор|" +
    "радиатор|сцеплен|аккумулятор|насос|прокладк|дворник|артикул|аналог|цен|стоимост|наличи|қосалқы\\s+бөлшек|сүзгі|" +
    "тежегіш|мойынтірек|шам|белдік|сенсор|сорғы|баға|қоймада|ұқсас")

public func isBareOrdinalReply(text: String): Bool {
    let meaningful = letterRuns(lower(text).replace("ё", "е"), digits: true) |>
        filter { token: String => !SELECTION_FILLER.contains(token) } |> collectArray
    if (meaningful.size != 1) {
        return false
    }
    let token = meaningful[0]
    (token.size <= MAX_ORDINAL_DIGITS && (token.toRuneArray() |> all { r: Rune => r.isAsciiNumber() })) ||
        (ORDINAL_STEMS |> any { stem: String => token.startsWith(stem) })
}

public func requiresFreshCatalogLookup(latestText: String, imageCount: Int64): Bool {
    if (imageCount > 0) {
        return true
    }
    let latest = latestText.trimAscii()
    if (latest == "" || isBareOrdinalReply(latest)) {
        return false
    }
    if (looksLikeArticle(latest)) {
        return true
    }
    let lowered = lower(latest)
    ADVICE_ONLY_PREFIX.find(lowered).isNone() && PART_OR_LIVE_CATALOG_TERM.find(lowered).isSome()
}

func isRussianLetter(r: Rune): Bool {
    (r >= r'а' && r <= r'я') || r == r'ё'
}

public func bareSearchName(text: String): ?String {
    let value = collapseSpaces(trimChars(text.replace("\n", " ").replace("\t", " ").trimAscii(), "", ".!"))
    let runes = lower(value).toRuneArray()
    if (runes.isEmpty() || !isRussianLetter(runes[0]) || !isRussianLetter(runes[runes.size - 1]) ||
        !(runes |> all { r: Rune => isRussianLetter(r) || r == r' ' || r == r'-' })) {
        return None
    }
    let words = letterRuns(lower(value))
    if (words.size > MAX_BARE_NAME_WORDS ||
        (words |> any { word: String => NOT_A_BARE_NAME.contains(word) || isConversationalFiller(word) }) || looksNoisy(value)) {
        return None
    }
    if (hasRecognizedHead(buildSearchIntent(value))) { value } else { None }
}

public func preResolvedSearchCall(partName: String): JsonObject {
    let arguments = jsonOf([("partName1", JsonString(partName)), ("vin", JsonString("nothing"))])
    let call = jsonOf([("id", JsonString("call_preresolved_part_search")), ("type", JsonString("function")),
        ("function", jsonOf([("name", JsonString(SCRAPE_TOOL)), ("arguments", JsonString(arguments.toString()))]))])
    jsonOf([("role", JsonString("assistant")), ("content", JsonString("")), ("tool_calls", JsonArray([call]))])
}

public func scrapeTool(): JsonObject {
    JsonValue.fromStr("""
{"type": "function", "function": {"name": "scrape_website",
 "description": "ALWAYS call this when user asks about ANY auto part, stock, price, or analog. The backend resolves the car and handles image-based part detection.",
 "parameters": {"type": "object", "properties": {
   "partName1": {"type": "string", "description": "What the customer asked for, in their own words, translated to Russian. A vague or unfamiliar name is still the part name -- pass it through; the backend matches it against the car's real catalog. Return the string 'nothing' (lowercase) ONLY when this turn names no part at all, or when the customer sent a photo instead of a name."},
   "vin": {"type": "string", "description": "A VIN the customer wrote in THIS message. Otherwise return the string 'nothing' (lowercase) -- never copy a VIN from earlier messages and never guess one. The backend decides which of the customer's cars a search is for, and asks them when it does not know."}},
  "required": ["partName1", "vin"]}}}
""").asObject()
}

public class PartSearchReply {
    public var text = ""
    public var toolResult: ?JsonObject = None
    public var prompt: ?JsonObject = None
    public var activeVin = ""
}

public class PartSearchJob {
    public PartSearchJob(public let partName: String, public let rawSearchQuery: String, public let car: SearchCarChoice,
        public let persistableVin: String, public let direct: Bool, public let userId: ?Int64,
        public let messages: ArrayList<JsonObject>) {}
}

public class PartSearch {
    let db: Db
    let agent: ?ChatAgent
    let offers: ?(PartSearchJob) -> OfferCheckResult

    public PartSearch(db: Db, agent: ?ChatAgent, offers!: ?(PartSearchJob) -> OfferCheckResult = None) {
        this.db = db
        this.agent = agent
        this.offers = offers
    }

    public func run(turn: MaxibotTurn, chatRowId: Int64, modelArgs: JsonObject, resumedQuery: ?String,
        stored: ArrayList<JsonObject>, messages: ArrayList<JsonObject>): PartSearchReply {
        let supplied = turn.args
        let userText = if (turn.texts.isEmpty()) { "" } else { turn.texts[turn.texts.size - 1] }
        let modelName = jsonText(modelArgs, "partName1")
        let modelVin = jsonText(modelArgs, "vin").trimAscii()
        let partName1 = resumedQuery ?? (if (isPlaceholderPartName(modelName)) { jsonText(supplied, "partName1") } else { modelName })
        let task = agent.map { client: ChatAgent => TaskModel(db, client) }
        let nameCheck: ?GenAI = if (geminiConfigured()) { genaiClient() } else { None }
        let resolved = resolveSearchPartName(db, partName1, "", jsonText(supplied, "partName1"), jsonText(supplied, "rawSearchQuery"),
            userText, jsonText(supplied, "vin"), task, nameCheck)
        let reply = PartSearchReply()
        let partName = resolved.partName
        if (partName == "") {
            reply.activeVin = resolved.vin
            reply.toolResult = noSearchTarget(if (resolved.rejected) { "not_a_part" } else if (resolved.vin != "") { "vin_only" } else {
                "no_part_named"
            })
            return reply
        }
        let discount = readRepairDiscountPrompt(db, chatRowId)
        if (discount.status == "asked") {
            answerRepairDiscountPrompt(db, chatRowId, "declined", nonce: discount.nonce)
        } else if (discount.status == "unasked") {
            if (let Some(nonce) <- openRepairDiscountPrompt(db, chatRowId, partName)) {
                reply.text = repairDiscountQuestion(partName)
                reply.prompt = repairDiscountPromptPayload(reply.text, nonce)
                return reply
            }
        }
        let percent = readChatRepairDiscount(db, chatRowId)
        let direct = looksLikeArticle(partName)
        var car = SearchCarChoice()
        if (direct) {
            car.vin = resolved.vin
            car.kind = "article"
        } else {
            car = chooseSearchCar(db, turn.userId, turn.chatId, partName, resolved.vin, jsonText(supplied, "activeCarVin"),
                if (isPlaceholderPartName(modelVin)) { "" } else { modelVin }, stored, messages, userText, agent, catalogMatchModel())
            if (car.status == "prompt") {
                reply.text = car.reply
                reply.prompt = car.prompt
                return reply
            }
            if (car.status != "resolved") {
                reply.toolResult = jsonOf([("status", JsonString("needs_vehicle")), ("message", JsonString(
                    "Ask the customer for their car's VIN code (17 characters) so the right part can be found. The part they " +
                    "asked for is already saved -- do NOT ask them to repeat it, and do NOT claim to be searching yet.")),
                    ("partNumber", JsonNull())])
                return reply
            }
            if (car.kind != "reference") {
                reply.activeVin = car.vin
            }
        }
        let persistable = if (car.kind == "reference") { "" } else { car.vin }
        try {
            let job = PartSearchJob(partName, jsonText(supplied, "rawSearchQuery"), car, persistable, direct, turn.userId, messages)
            reply.text = renderOffers(match (offers) {
                case Some(search) => search(job)
                case None => liveOffers(job)
            }, partName, percent)
        } catch (e: PartSearchError) {
            failSearch(reply, e.code, e.explanation)
        } catch (e: VendorError) {
            failSearch(reply, e.code, "")
        } catch (e: Exception) {
            println("[Catalog] scrape pipeline failed (${e.message})")
            failSearch(reply, "", "")
        }
        reply
    }

    func liveOffers(job: PartSearchJob): OfferCheckResult {
        let task = agent.map { client: ChatAgent => TaskModel(db, client) }
        let client = genaiClient()
        var resolution = OemResolution()
        var rossko: ?JsonObject = None
        if (job.direct) {
            rossko = searchRosskoArticle(db, job.partName)
            resolution.partNumber = job.partName.trimAscii()
        } else {
            if (normalizeVin(job.car.vin).isNone()) {
                throw PartSearchError("invalid_vin_syntax")
            }
            let live = OemSources.live(db, agent, client, loadClientCars(db, job.userId), job.messages, job.persistableVin)
            let sources = OemSources({ vin: String, partName: String =>
                let outcome = live.searchCatalog(vin, partName)
                rememberCatalogCar(job, catalogVinCar(outcome.catalog))
                outcome
            }, live.recoverOem, live.scoreCompat, live.articleExists, live.describeCar)
            resolution = resolveOemNumber(sources, job.car.vin, job.persistableVin, job.partName, job.rawSearchQuery)
        }
        let merged = fetchVendorOffers(db, resolution.partNumber, job.partName, offerCache: true, rosskoPayload: rossko)
        let checks = OfferChecks.live(db, task, client, resolution.carContext, job.persistableVin, job.partName, resolution.partNumber,
            oemListedInVinCatalog(resolution.catalog, resolution.partNumber))
        checkVendorOffers(checks, merged, resolution, job.partName, job.persistableVin,
            resolution.catalog.flatMap { outcome: CatalogSearchOutcome => outcome.intent })
    }

    func rememberCatalogCar(job: PartSearchJob, vinCar: ?JsonObject): Unit {
        if (job.car.kind == "reference") {
            if (let Some(id) <- job.car.referenceId && vinCar.isNone()) {
                markReferenceFailed(db, id)
            }
        } else if (let Some(decoded) <- vinCar) {
            persistSearchedCar(db, job.userId, job.car.vin, decoded)
            recordReferenceVin(db, job.car.vin, decoded, jsonText(decoded, "catalog"))
        }
    }
}

func noSearchTarget(reason: String): JsonObject {
    let (status, message) = match (reason) {
        case "vin_only" => ("needs_part_name", "The customer gave a VIN but never named a part. The VIN is on file. Do NOT claim " +
            "to be searching for anything and do NOT invent a part name -- ask them in one short line which part they need.")
        case "not_a_part" => ("needs_part_name", "Whatever was resolved this turn is not the name of a car part, so no search was " +
            "run. This usually means a photo could not be read. Do NOT claim to be searching, do NOT repeat the rejected text " +
            "back, and do NOT invent a part name -- say in one short line that you could not make out which part is needed, and " +
            "ask the customer to name it or send a clearer photo.")
        case _ => ("no_search_needed", "No part or article was actually referenced this turn. Do not mention searching; just " +
            "answer or continue the conversation normally.")
    }
    jsonOf([("status", JsonString(status)), ("message", JsonString(message))])
}

public func searchFailureText(code: String, explanation: String): String {
    match (code) {
        case "invalid_vin_syntax" | "vin_not_found" => VIN_REJECTION_MESSAGE
        case "catalog_unavailable" => CATALOG_UNAVAILABLE_MESSAGE
        case "needs_car_details" => CAR_DETAILS_MESSAGE
        case "part_not_applicable" => buildPartNotOnVehicleMessage(explanation)
        case "oem_fitment_unverified" => buildOemUnverifiedMessage()
        case "needs_part_details" => buildNeedsPartDetailsMessage(explanation)
        case _ => ""
    }
}

func failSearch(reply: PartSearchReply, code: String, explanation: String): Unit {
    println("[Catalog] scrape pipeline failed (code=${if (code == "") { "scrape_failed" } else { code }})")
    reply.text = searchFailureText(code, explanation)
    if (reply.text == "") {
        reply.toolResult = jsonOf([("status", JsonString("error")), ("message", JsonString("Part search temporarily unavailable")),
            ("partNumber", JsonNull())])
    }
}

public func renderOffers(result: OfferCheckResult, partName: String, percent: Float64): String {
    let shown = rankSessionAnalogOffers(result.offers, limit: OFFER_PAGE_SIZE) |>
        filter { offer: RankedOffer => isPriceable(offer.vendorPrice) } |> collectArray
    if (shown.isEmpty()) {
        return if (result.droppedForCompatibility > 0) {
            "Нашёл, какая именно деталь нужна на вашу машину — «${partName}».\n\nНо подходящих предложений сейчас нет: те " +
                "аналоги, что есть в наличии, по нашей проверке не подходят именно к вашей модели и году, и я не предлагаю их " +
                "вам. Могу заказать оригинал под ваш автомобиль."
        } else {
            "Нашёл, какая именно деталь нужна на вашу машину — «${partName}», но сейчас её нет в наличии. Могу заказать её " +
                "под ваш автомобиль."
        }
    }
    let lines = ArrayList<String>()
    for (i in 0..shown.size) {
        let offer = shown[i]
        let line = "${i + 1}) ${offer.name}\n 💰 ${formatReferencePricePair(offer.price, percent: percent)}"
        lines.add(match (offer.deliveryStart.flatMap { start: String => describeAvailability(start) }) {
            case Some(when) => "${line}\n 📍 ${when}"
            case None => line
        })
    }
    lines.add(OFFER_LIST_LINE)
    String.join(lines.toArray(), delimiter: "\n\n")
}
