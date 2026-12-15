package carmax_server.services

import std.collection.*
import std.regex.*
import std.time.*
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
const SEARCH_OUT_OF_TIME = "search_out_of_time"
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

public func requiresFreshCatalogLookup(latestText: String, imageCount: Int64, lastAssistant!: String = ""): Bool {
    if (imageCount > 0) {
        return true
    }
    let latest = latestText.trimAscii()
    if (latest == "") {
        return false
    }
    if (isAwaitingReservationSlot(lastAssistant) && PART_OR_LIVE_CATALOG_TERM.find(lower(latest)).isNone()) {
        return false
    }
    if (isBareOrdinalReply(latest)) {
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

public func searchSubjectLine(part: String, car: String, byArticle: Bool): String {
    let name = part.trimAscii()
    if (name == "") {
        return ""
    }
    let head = if (byArticle) { "🔍 Деталь по артикулу «${name}»" } else { "🔍 «${name}»" }
    if (car == "") { head } else { "${head}\n${car}" }
}

public class PartSearchReply {
    public var text = ""
    public var toolResult: ?JsonObject = None
    public var prompt: ?JsonObject = None
    public var activeVin: ?String = None
    public var navTag = ""
    public var offerNav: ?JsonObject = None
    public var vendorTierArticle = ""
    public var noMoreOffers = false
    public var searchedArticle: ?String = None
    public var outage = false
    public var substitution: ?PartSubstitute = None
    public var searchAttempted = false
    public var unavailable: ?(String, String) = None
    public var questionTag = ""
    public var detailQuestion = ""
}

public class ExpansionTarget {
    public ExpansionTarget(public let original: OriginalPart, public let compatibility: Compatibility) {}
}

public class PartSearchJob {
    public PartSearchJob(public let partName: String, public let rawSearchQuery: String, public let car: SearchCarChoice,
        public let persistableVin: String, public let direct: Bool, public let userId: ?Int64,
        public let messages: ArrayList<JsonObject>, public let expansion!: ?ExpansionTarget = None) {}
}

public class PartSearch {
    let db: Db
    let agent: ?ChatAgent
    let offers: ?(PartSearchJob) -> OfferCheckResult
    var progress: (String) -> Unit = { _: String => }

    public PartSearch(db: Db, agent: ?ChatAgent, offers!: ?(PartSearchJob) -> OfferCheckResult = None) {
        this.db = db
        this.agent = agent
        this.offers = offers
    }

    public func run(turn: MaxibotTurn, chatRowId: Int64, modelArgs: JsonObject, resumedQuery: ?String,
        stored: ArrayList<JsonObject>, messages: ArrayList<JsonObject>, inferred!: ?SavedSearch = None,
        substituteAllowed!: Bool = true): PartSearchReply {
        progress = turn.progress
        let supplied = turn.args
        let userText = if (turn.texts.isEmpty()) { "" } else { turn.texts[turn.texts.size - 1] }
        let modelName = jsonText(modelArgs, "partName1")
        let modelVin = jsonText(modelArgs, "vin").trimAscii()
        if (let Some(original) <- expansionOriginal(supplied, modelName, inferred)) {
            return expand(turn, chatRowId, original, stored)
        }
        let partName1 = resumedQuery ?? (if (isPlaceholderPartName(modelName)) { jsonText(supplied, "partName1") } else { modelName })
        let task = agent.map { client: ChatAgent => TaskModel(db, client) }
        let nameCheck: ?GenAI = if (geminiConfigured()) { genaiClient() } else { None }
        let resolved = resolveSearchPartName(db, partName1, turn.photoPart, jsonText(supplied, "partName1"), jsonText(supplied, "rawSearchQuery"),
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
        if (turn.prepared.isSome()) {
            ()
        } else if (discount.status == "asked") {
            answerRepairDiscountPrompt(db, chatRowId, "declined", nonce: discount.nonce)
        } else if (discount.status == "unasked") {
            if (let Some(nonce) <- openRepairDiscountPrompt(db, chatRowId, resolved.gatedName)) {
                reply.text = repairDiscountQuestion(resolved.gatedName)
                reply.prompt = repairDiscountPromptPayload(reply.text, nonce)
                reply.activeVin = ""
                return reply
            }
        }
        let direct = looksLikeArticle(partName)
        var car = SearchCarChoice()
        let gateDecision = turn.vehicle.flatMap { gate: VehicleGate => gate.decision }
        if (direct) {
            car.vin = resolved.vin
            car.kind = "article"
        } else if (let Some(described) <- turn.prepared.flatMap { envelope: PreparedSearch => envelope.car }) {
            car.kind = "described"
            car.described = described
        } else if (let Some(decision) <- gateDecision) {
            car.vin = decision.vin
            car.kind = decision.kind
            car.persist = decision.persistVin
            car.car = decision.carId.flatMap { id: Int64 => loadClientCars(db, turn.userId) |> filter { owned: JsonObject =>
                jsonScalar(owned.get("id")) == id.toString() } |> first }
            if (car.kind != "reference") {
                reply.activeVin = car.vin
            }
        } else {
            car = chooseSearchCar(db, turn.userId, turn.chatId, partName, resolved.vin, jsonText(supplied, "activeCarVin"),
                if (isPlaceholderPartName(modelVin)) { "" } else { modelVin }, stored, messages, userText, agent, catalogMatchModel(),
                selection: turn.vehicle.flatMap { gate: VehicleGate => gate.selection }, telegram: turn.telegram)
            if (car.status == "prompt") {
                reply.text = car.reply
                reply.prompt = car.prompt
                reply.questionTag = car.questionTag
                reply.activeVin = ""
                return reply
            }
            if (car.kind != "reference" && car.kind != "described") {
                reply.activeVin = car.vin
            }
        }
        let persistable = if (car.kind == "reference" || car.kind == "described") { "" } else { car.vin }
        reply.searchAttempted = true
        let carLabel = if (direct) {
            ""
        } else {
            match (gateDecision) {
                case Some(decision) where decision.label != "" => decision.label
                case _ => formatSearchCarLabel(car.car, car.vin)
            }
        }
        turn.subject(searchSubjectLine(partName, carLabel, direct))
        try {
            let result = search(PartSearchJob(partName, jsonText(supplied, "rawSearchQuery"), car, persistable, direct, turn.userId,
                messages))
            present(reply, turn, chatRowId, result, partName, None, carLabel: carLabel)
            prefetchPerCar(reply.activeVin ?? persistable, result, partName)
        } catch (e: PartSearchError) {
            let budgetSpent = agent.flatMap { client: ChatAgent => client.enrichmentDeadline }.map { end: MonoTime =>
                end <= MonoTime.now() } ?? false
            let unearned = budgetSpent && (e.code == "needs_car_details" ||
                (e.code == "needs_part_details" && buildNeedsPartDetailsMessage(e.explanation) != ""))
            failSearch(reply, if (unearned) { SEARCH_OUT_OF_TIME } else { e.code }, e.explanation)
            if (substituteAllowed && (e.code == "part_not_applicable" || e.code == "oem_fitment_unverified")) {
                substitute(reply, if (partName1 != "") { partName1 } else { userText }, e)
            }
        } catch (e: VendorError) {
            failSearch(reply, e.code, "")
        } catch (e: Exception) {
            println("[Catalog] scrape pipeline failed (${e.message})")
            failSearch(reply, "", "")
        }
        reply
    }

    func expansionOriginal(supplied: JsonObject, modelName: String, inferred: ?SavedSearch): ?OriginalPart {
        if (jsonTruthy(supplied.get("showMore")) && looksLikeArticle(jsonText(supplied, "partNumber"))) {
            let article = jsonText(supplied, "partNumber").trimAscii()
            let savedName = normalizePartQuery(jsonText(supplied, "savedPartName"))
            return OriginalPart(if (savedName == "") { article } else { savedName }, jsonText(supplied, "savedPartBrand"),
                jsonText(supplied, "savedPartGuid"), article)
        }
        let saved = inferred ?? return None
        let named = normalizePartQuery(modelName)
        if (named != "" && !namesSamePart(named, saved.original.name)) {
            println("[Catalog] dropped progressive inference (model_named_different_part)")
            return None
        }
        if (looksLikeArticle(saved.original.article)) { saved.original } else { None }
    }

    public func searchOffers(partName: String, vin: String): OfferCheckResult {
        let car = SearchCarChoice()
        car.vin = vin
        car.kind = "vin"
        search(PartSearchJob(partName, partName, car, vin, looksLikeArticle(partName), None, ArrayList<JsonObject>()))
    }

    func search(job: PartSearchJob): OfferCheckResult {
        match (offers) {
            case Some(fake) => fake(job)
            case None => liveOffers(job)
        }
    }

    func expand(turn: MaxibotTurn, chatRowId: Int64, original: OriginalPart, stored: ArrayList<JsonObject>): PartSearchReply {
        let saved = latestSearch(db, chatRowId, article: original.article)
        if (hasExpandedAllVendorTiers(stored, original.article)) {
            if (let Some(found) <- saved) {
                return nextPage(turn, chatRowId, found)
            }
        }
        let reply = PartSearchReply()
        try {
            let prior = saved.map { found: SavedSearch => found.analogs } ?? []
            let compatibility = extractStoredCompatibility(prior) ??
                createOriginalOnlyCompatibility(original.article, "stored_verification_missing")
            let result = search(PartSearchJob(original.name, "", SearchCarChoice(), "", true, turn.userId, ArrayList<JsonObject>(),
                expansion: ExpansionTarget(original, compatibility)))
            present(reply, turn, chatRowId, result, original.name, prior)
        } catch (e: Exception) {
            println("[Catalog] «покажи ещё» failed (${e.message}); answering with the saved list")
            match (saved) {
                case Some(found) => return savedList(turn, chatRowId, found, min(found.currentIndex, found.analogs.size),
                    unavailable: true)
                case None => failSearch(reply, "", "")
            }
        }
        reply
    }

    func present(reply: PartSearchReply, turn: MaxibotTurn, chatRowId: Int64, result: OfferCheckResult, partName: String,
        prior: ?Array<VendorOffer>, carLabel!: String = ""): Unit {
        progress("offers_assembly")
        var analogs = result.offers.toArray()
        var foundNothing = false
        if (let Some(previous) <- prior) {
            let union = unionProgressiveOffers(previous, analogs)
            foundNothing = !union.isEmpty() && (union |> all { offer: VendorOffer => offer.previouslyShown })
            println("[AGGREGATION] progressive union: ${previous.size} stored + ${analogs.size} new = ${union.size} offer(s)")
            analogs = union.toArray()
        }
        let original = result.original
        reply.vendorTierArticle = original.article
        reply.searchedArticle = original.article
        let percent = turn.prepared.map { envelope: PreparedSearch => envelope.repairDiscountPercent } ??
            readChatRepairDiscount(db, chatRowId)
        let view = buildClientOfferView(analogs, loyaltyPercentOf(db, turn.userId))
        let firstEnd = clientPageEnd(0, OFFER_PAGE_SIZE, view.offers.size, view.preferredCount)
        saveSearchResult(db, chatRowId, original, analogs, view.offers.size, firstEnd)
        let batch = view.offers[..firstEnd]
        if (batch.isEmpty()) {
            reply.text = if (result.droppedOnEvidence == 0 && result.droppedForCompatibility > 0) {
                "Нашёл, какая именно деталь нужна на вашу машину — «${partName}».\n\nАналоги в наличии есть, но проверить их " +
                    "совместимость с вашей машиной сейчас не удалось: каталоги не ответили. Непроверенное не предлагаю — могу " +
                    "заказать оригинал под ваш автомобиль или повторить проверку чуть позже."
            } else if (result.droppedForCompatibility > 0) {
                "Нашёл, какая именно деталь нужна на вашу машину — «${partName}».\n\nНо подходящих предложений сейчас нет: те " +
                    "аналоги, что есть в наличии, по нашей проверке не подходят именно к вашей модели и году, и я не предлагаю их " +
                    "вам. Могу заказать оригинал под ваш автомобиль."
            } else {
                "Нашёл, какая именно деталь нужна на вашу машину — «${partName}», но сейчас её нет в наличии. Могу заказать её " +
                    "под ваш автомобиль."
            }
            if (original.article != "") {
                reply.text = "${reply.text}\n\n${PART_UNAVAILABLE_QUESTION}"
                reply.unavailable = (partName, original.article)
            }
            return
        }
        let notes = OfferListNotes()
        notes.offers = batch
        notes.remainingCount = view.offers.size - firstEnd
        notes.locationMatched = view.locationMatched
        notes.remainingElsewhere = view.preferredCount > 0 && firstEnd >= view.preferredCount
        notes.compatibilityStatus = result.compatibility.status
        notes.expansionFoundNothing = foundNothing
        reply.text = assembleOfferReply([formatCountryGroupSummary(batch, percent, oemNumber: original.article), OFFER_LIST_LINE,
            formatOfferListNotes(notes), if (turn.telegram && carLabel != "") {
                "Искал для ${carLabel}.\nЕсли деталь нужна для другой машины — напишите «другая машина»."
            } else {
                ""
            }])
        if (isSectionedOfferList(batch)) {
            return
        }
        let snapshot = OfferNavSnapshot()
        snapshot.oemNumber = original.article
        snapshot.offers = view.offers
        snapshot.preferredCount = view.preferredCount
        snapshot.discountPercent = percent
        snapshot.locationMatched = view.locationMatched
        try {
            saveOfferNav(db, snapshot)
            if (let Some(first) <- renderOfferNavLevel(snapshot, formatOfferNavLevel(0, None))) {
                reply.navTag = first.tag(snapshot.id)
                reply.offerNav = first.descriptor(snapshot.id)
            }
        } catch (e: Exception) {
            println("[Catalog] offer list snapshot not saved (${e.message})")
        }
    }

    func nextPage(turn: MaxibotTurn, chatRowId: Int64, search: SavedSearch): PartSearchReply {
        let view = buildClientOfferView(search.analogs, loyaltyPercentOf(db, turn.userId))
        let total = view.offers.size
        let start = min(search.currentIndex, total)
        let end = clientPageEnd(start, OFFER_PAGE_SIZE, total, view.preferredCount)
        if (end == start) {
            let reply = savedList(turn, chatRowId, search, start, foundNothing: true)
            reply.noMoreOffers = true
            return reply
        }
        let batch = view.offers[start..end]
        let notes = OfferListNotes()
        notes.offers = batch
        notes.remainingCount = total - end
        notes.locationMatched = view.locationMatched
        notes.elsewherePage = view.preferredCount > 0 && start >= view.preferredCount
        notes.remainingElsewhere = view.preferredCount > 0 && end >= view.preferredCount
        let reply = PartSearchReply()
        reply.text = assembleOfferReply([formatCountryGroupSummary(batch, readChatRepairDiscount(db, chatRowId),
            oemNumber: search.original.article),
            OFFER_LIST_LINE, formatOfferListNotes(notes)])
        updateSearchCursor(db, search.id, end, total > end)
        reply
    }

    func savedList(turn: MaxibotTurn, chatRowId: Int64, search: SavedSearch, shownCount: Int64, foundNothing!: Bool = false,
        unavailable!: Bool = false): PartSearchReply {
        let view = buildClientOfferView(search.analogs, loyaltyPercentOf(db, turn.userId))
        let shown = view.offers[..(if (shownCount > 0) { min(shownCount, view.offers.size) } else { view.offers.size })]
        let reply = PartSearchReply()
        if (shown.isEmpty()) {
            reply.text = NO_SAVED_OFFERS
            return reply
        }
        let notes = OfferListNotes()
        notes.offers = shown
        notes.remainingCount = view.offers.size - shown.size
        notes.locationMatched = view.locationMatched
        notes.expansionFoundNothing = foundNothing
        notes.expansionUnavailable = unavailable
        reply.text = assembleOfferReply([formatCountryGroupSummary(shown, readChatRepairDiscount(db, chatRowId)),
            formatOfferListNotes(notes)])
        reply
    }

    func substitute(reply: PartSearchReply, partName: String, error: PartSearchError): Unit {
        if (error.context.isNone() || !geminiConfigured()) {
            return
        }
        let context = error.context.getOrThrow()
        let reason = if (error.code == "part_not_applicable") { error.explanation } else {
            "найденные номера по проверке относятся к другой модели или модификации"
        }
        if (let Some(found) <- resolvePartSubstitute(db, partName, context, genaiClient(), reason: reason)) {
            reply.substitution = found
            reply.toolResult = None
            reply.text = "${found.note}\n\nИщу «${found.to}»…"
        }
    }

    func prefetchPerCar(vin: String, result: OfferCheckResult, partName: String): Unit {
        if (vin == "" || result.original.article == "" || !geminiConfigured()) {
            return
        }
        let name = if (result.original.name != "") { result.original.name } else { partName }
        let client = genaiClient()
        prefetchPartSet(db, vin, result.original.article, name, result.carContext, client)
        prefetchPartCompanions(db, vin, result.original.article, name, result.carContext, client)
        ()
    }

    func liveOffers(job: PartSearchJob): OfferCheckResult {
        let task = agent.map { client: ChatAgent => TaskModel(db, client) }
        let client = genaiClient()
        if (let Some(target) <- job.expansion) {
            let resolution = OemResolution()
            resolution.partNumber = target.original.article
            progress("vendor_lookup")
            let merged = fetchVendorOffers(db, target.original.article, job.partName, offerCache: true, skipRossko: true)
            progress("analog_check")
            let checks = OfferChecks.live(db, task, client, None, "", job.partName, target.original.article, false)
            return checkVendorOffers(checks, merged, resolution, job.partName, "", None, savedOriginal: target.original,
                storedCompatibility: target.compatibility)
        }
        var resolution = OemResolution()
        var rossko: ?JsonObject = None
        if (job.direct) {
            rossko = searchRosskoArticle(db, job.partName)
            resolution.partNumber = job.partName.trimAscii()
        } else if (let Some(described) <- job.car.described) {
            progress("catalog_search")
            let live = OemSources.live(db, agent, client, loadClientCars(db, job.userId), job.messages, "")
            resolution = resolveDescribedOem(live, described, job.partName, job.rawSearchQuery)
        } else {
            if (normalizeVin(job.car.vin).isNone()) {
                throw PartSearchError("invalid_vin_syntax")
            }
            progress("catalog_search")
            let live = OemSources.live(db, agent, client, loadClientCars(db, job.userId), job.messages, job.persistableVin,
                budget: catalogSearchBudget(agent.flatMap { chat: ChatAgent => chat.enrichmentDeadline }))
            let sources = OemSources({ vin: String, partName: String =>
                let outcome = live.searchCatalog(vin, partName)
                rememberCatalogCar(job, catalogVinCar(outcome.catalog))
                outcome
            }, live.recoverOem, live.scoreCompat, live.articleExists, live.describeCar)
            resolution = resolveOemNumber(sources, job.car.vin, job.persistableVin, job.partName, job.rawSearchQuery)
        }
        progress("vendor_lookup")
        let merged = fetchVendorOffers(db, resolution.partNumber, job.partName, offerCache: true, rosskoPayload: rossko)
        progress("compatibility_check")
        let checks = OfferChecks.live(db, task, client, resolution.carContext, job.persistableVin, job.partName, resolution.partNumber,
            oemListedInVinCatalog(resolution.catalog, resolution.partNumber))
        let result = try {
            checkVendorOffers(checks, merged, resolution, job.partName, job.persistableVin,
                resolution.catalog.flatMap { outcome: CatalogSearchOutcome => outcome.intent })
        } catch (e: PartSearchError) {
            if (e.context.isNone()) {
                e.context = resolution.carContext
            }
            throw e
        }
        result.carContext = resolution.carContext ?? resolution.vinCar.flatMap { car: JsonObject => contextFromVinCar(car) }
        result
    }

    func rememberCatalogCar(job: PartSearchJob, vinCar: ?JsonObject): Unit {
        if (job.car.kind == "reference") {
            if (let Some(id) <- job.car.referenceId && vinCar.isNone()) {
                markReferenceFailed(db, id)
            }
        } else if (let Some(decoded) <- vinCar) {
            if (job.car.persist) {
                persistSearchedCar(db, job.userId, job.car.vin, decoded)
            }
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
        case "search_out_of_time" => SEARCH_UNAVAILABLE_MESSAGE
        case "part_not_applicable" => buildPartNotOnVehicleMessage(explanation)
        case "oem_fitment_unverified" => buildOemUnverifiedMessage()
        case "needs_part_details" => buildNeedsPartDetailsMessage(explanation)
        case _ => ""
    }
}

func failSearch(reply: PartSearchReply, code: String, explanation: String): Unit {
    println("[Catalog] scrape pipeline failed (code=${if (code == "") { "scrape_failed" } else { code }})")
    reply.outage = code == "catalog_unavailable"
    reply.text = searchFailureText(code, explanation)
    if (code == "needs_part_details") {
        reply.detailQuestion = reply.text
    }
    if (reply.text == "") {
        reply.toolResult = jsonOf([("status", JsonString("error")), ("message", JsonString("Part search temporarily unavailable")),
            ("partNumber", JsonNull())])
    }
}
