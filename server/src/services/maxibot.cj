package carmax_server.services

import std.collection.*
import std.convert.*
import std.env.*
import std.regex.*
import std.sync.*
import std.time.*
import stdx.crypto.crypto.*
import stdx.encoding.hex.*
import stdx.encoding.json.*
import stdx.net.http.*
import carmax_server.ai.*
import carmax_server.http.*
import carmax_server.integrations.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

public const USER_QUESTION_PATH = "/api/chat/user-question"
public const ACCOUNT_CHAT_ID_OFFSET = 1_000_000_000
const MAX_TURN_MESSAGES = 50
const MAX_MESSAGE_LENGTH = 8_000
const MAX_TURN_IMAGES = 4
const MAX_IMAGE_LENGTH = 6_000_000
const MAX_FUNCTION_ARGS_BYTES = 65_536
const MAX_STORED_TEXT = 5000
const MAX_CHAT_ID_DIGITS = 20
const DEFAULT_HISTORY_MESSAGES = 24
const DEFAULT_HISTORY_CHARS = 12_000
const MIN_HISTORY_MESSAGES = 4
const MAX_NAV_ENTRY = 99
const PART_REQUEST_LOOKBACK = 8
let ORDER_INTENT = Regex("беру|возьму|закажу|куплю|order|buy|take|want|confirm|reserve|book|(?:^|[^a-z])(?:ctr|mann|bmw|kayaba|ngk|bosch)(?:$|[^a-z])")
let PICK_OR_YES_NO_REPLY = Regex("^\\s*(?:(?:вариант|номер|№)\\s*)?\\d{1,2}\\s*(?:\\.|\\))?\\s*$|^\\s*(?:да|нет|ок|ok|давай|перв${LETTER}*|" +
    "втор${LETTER}*|трет${LETTER}*|четв${LETTER}*|пят${LETTER}*|покажи\\s+ещ(?:е|ё))(?:$|\\s|\\.|,|!)")
const PHOTO_ONLY_TEXT = "[Фото]"
public const TELEGRAM_CHAT_PREFIX = "tg"
public let CONTACT_REQUEST_TEXT = "📱 Чтобы оформить заказ, поделитесь, пожалуйста, своим контактом:"
public const CHAT_MESSAGES_PATH = "/api/chat/messages"
public const IMAGE_RESOLVER_PATH = "/api/ai/image-resolver"
let PROGRESS_KEEPALIVE = Duration.second * 15
let ALLOWED_KEYS = ["userMessages", "userImages", "source", "chatId", "functionArgs", "debugTrace", "debugTerminalTrace",
    "conversationChannel", "vehicleSelection", "clientTurnId"]
let SELECTION_KINDS = ["car", "reference", "session", "none"]
const SUBMISSION_ID_BYTES: Int32 = 16
let SELECTION_KEYS = ["kind", "carId", "referenceGarageId"]
let VEHICLE_OPTION_LETTERS = "abcdefghijklmnopqrstuvwxyz_"
const MIN_VEHICLE_OPTION = 2
const MAX_VEHICLE_OPTION = 24
const MAX_REFERENCE_OPTION_DIGITS = 10
let CHANNEL_OFFSETS = HashMap<String, Int64>([("web", ACCOUNT_CHAT_ID_OFFSET), ("telegram", 2_000_000_000),
    ("whatsapp", 3_000_000_000), ("instagram", 4_000_000_000)])
let maxibotTurns = FixedWindowLimiter(120, Duration.minute)
let maxibotTurnsPerChat = FixedWindowLimiter(20, Duration.minute)
let SYSTEM_META_TAG = Regex("[ \\t]*\\[SYSTEM_META:[^\\]]*\\]")
let EXTRA_BLANK_LINES = Regex("\\n{3,}")

public let REFERENCE_VIN_READBACK_REMINDER = "Напоминаю: подбор по справочному VIN, совместимость не гарантирована."
let ORDER_READBACK_MARK = "🧾 Ваш заказ:"

public func applyReferenceVinCaution(text: String, isReference: Bool): String {
    if (!isReference || !text.contains(ORDER_READBACK_MARK)) { text } else { "${REFERENCE_VIN_READBACK_REMINDER}\n\n${text}" }
}

public class VehicleGate {
    public var override = VehicleOverride()
    public var context = JsonObject()
    public var note = ""
    public var forceSearch = false

    public prop decision: ?VehicleDecision {
        get() { if (override.mode == "decision") { override.decision } else { None } }
    }

    public prop selection: ?VehicleOverride {
        get() { if (override.mode == "selection") { override } else { None } }
    }

    public prop isReference: Bool {
        get() { decision.map { chosen: VehicleDecision => chosen.kind == "reference" } ?? false }
    }

    public prop carriedVin: ?String {
        get() {
            match (decision) {
                case Some(chosen) => if (chosen.kind == "reference") { "" } else { chosen.vin }
                case None => selection.map { chosen: VehicleOverride => chosen.vin ?? "" }
            }
        }
    }
}

public class MaxibotTurn {
    public let chatId: String
    public var texts: Array<String>
    public var images: Array<String>
    public let userId: ?Int64
    public var args: JsonObject
    public let baseUrl: String
    public let ip: String
    public var progress: (String) -> Unit = { _: String => }
    public var subject: (String) -> Unit = { _: String => }
    public var photoPart = ""
    public var selection: ?JsonObject = None
    public var vehicle: ?VehicleGate = None
    public var prepared: ?PreparedSearch = None
    public var clientTurnId = ""
    public var viewerIsAdmin = false
    public var costTool = ""
    public var listActive = false
    public let submissionId = toHexString(SecureRandom().nextBytes(SUBMISSION_ID_BYTES))

    public MaxibotTurn(chatId: String, texts: Array<String>, images: Array<String>, userId!: ?Int64 = None,
        args!: JsonObject = JsonObject(), baseUrl!: String = "", ip!: String = "") {
        this.chatId = chatId
        this.texts = texts
        this.images = images
        this.userId = userId
        this.args = args
        this.baseUrl = baseUrl
        this.ip = ip
    }

    public prop imageCount: Int64 {
        get() { images.size }
    }

    public prop telegram: Bool {
        get() { chatId.startsWith(TELEGRAM_CHAT_PREFIX) }
    }
}

public class MaxibotReply {
    public var prompt: ?JsonObject = None
    public var offerNav: ?JsonObject = None
    public var noMoreOffers = false
    public var images: Array<String> = []
    public var autoContinue: ?JsonObject = None
    public var orderStatus = ""
    public var vehicleContext: ?JsonObject = None
    public var rendered = false
    public var contactRequested = false

    public MaxibotReply(public var text: String) {}
}

public class Maxibot {
    let db: Db
    let auth: Auth
    let agent: () -> ?ChatAgent
    let partOffers: ?(PartSearchJob) -> OfferCheckResult
    let photoFetch: ?(String, Array<(String, String)>) -> WebBytes
    let events: ?Events
    let vision: () -> ?GenAI

    public init(db: Db, auth: Auth, agent!: () -> ?ChatAgent = { => chatAgent() },
        partOffers!: ?(PartSearchJob) -> OfferCheckResult = None,
        photoFetch!: ?(String, Array<(String, String)>) -> WebBytes = None, events!: ?Events = None,
        vision!: () -> ?GenAI = { => if (geminiConfigured()) { genaiClient() } else { None } }) {
        this.db = db
        this.auth = auth
        this.agent = agent
        this.vision = vision
        this.partOffers = partOffers
        this.photoFetch = photoFetch
        this.events = events
    }

    public func register(router: Router): Unit {
        router.post(USER_QUESTION_PATH, userQuestion)
        router.post(CHAT_MESSAGES_PATH, chatMessages)
        router.post(IMAGE_RESOLVER_PATH, resolveImages)
        router.post("/api/maxi/prompt-response", promptResponse)
    }

    func admit(request: Request): MaxibotTurn {
        let body = match (try { JsonValue.fromStr(request.body) } catch (_: Exception) { JsonNull() }) {
            case object: JsonObject where validIngress(object) => object
            case _ => throw ApiError(400, "Invalid request")
        }
        let chatId = chatIdOf(request, body)
        let userId = auth.session(request).map { session: Session => session.user.id }
        for ((limiter, key) in [(maxibotTurns, "user-question"), (maxibotTurnsPerChat, "chat:${chatId}")]) {
            if (let Some(retryAfter) <- limiter.check(key)) {
                throw ApiError(429, "Too many requests", data: jsonOf([("retry_after_seconds", JsonInt(retryAfter))]))
            }
        }
        let turn = MaxibotTurn(chatId, jsonStrings(body.get("userMessages")), jsonStrings(body.get("userImages")), userId: userId,
            args: (body.get("functionArgs") ?? JsonObject()) as JsonObject ?? JsonObject(), baseUrl: request.baseUrl,
            ip: request.ip)
        turn.selection = body.get("vehicleSelection").flatMap { value: JsonValue => value as JsonObject }
        turn.clientTurnId = jsonText(body, "clientTurnId")
        turn.viewerIsAdmin = auth.session(request).map { session: Session => session.admin } ?? false
        turn
    }

    func userQuestion(request: Request): Response {
        settle(admit(request))
    }

    public func streamUserQuestion(ctx: HttpContext, request: Request): ?Response {
        let turn = try { admit(request) } catch (e: ApiError) { return fail(e.status, e.message, data: e.data) }
        ctx.responseBuilder.status(200).header("Content-Type", "text/event-stream; charset=utf-8")
            .header("Cache-Control", "no-cache, no-store, must-revalidate, no-transform").header("X-Accel-Buffering", "no")
            .header("Transfer-Encoding", "chunked")
        let writer = HttpResponseWriter(ctx)
        let lock = Mutex()
        let write = { text: String =>
            synchronized(lock) {
                try {
                    writer.write(text.toArray())
                } catch (_: Exception) {}
            }
        }
        let key = turn.chatId
        liveTurns.begin(key)
        turn.progress = { stage: String =>
            if (liveTurns.record(key, stage)) {
                write("event: progress\ndata: ${jsonOf([("stage", JsonString(stage))]).toString()}\n\n")
            }
        }
        let finished = AtomicBool(false)
        spawn {
            while (!finished.load()) {
                sleep(PROGRESS_KEEPALIVE)
                if (!finished.load()) {
                    write(": keepalive\n\n")
                }
            }
        }
        let response = localizeResponse(request, try {
            settle(turn)
        } catch (e: ApiError) {
            fail(e.status, e.message, data: e.data)
        } catch (e: Exception) {
            eprintln("POST ${USER_QUESTION_PATH} failed: ${e}")
            fail(500, "Internal server error")
        })
        finished.store(true)
        liveTurns.end(key)
        let payload = try { JsonValue.fromStr(response.body) } catch (_: Exception) { JsonNull() }
        write("event: complete\ndata: ${jsonOf([("status", JsonInt(Int64(response.status))), ("payload", payload)]).toString()}\n\n")
        None
    }

    func chatMessages(request: Request): Response {
        let body = request.json()
        if (jsonScalar(body.get("chatId")) == "" && auth.session(request).isNone()) {
            throw ApiError(400, "User ID is required")
        }
        let chatId = chatIdOf(request, body)
        let live = liveTurns.read(chatId)
        let chat = db.json("select coalesce(jsonb_agg(jsonb_build_object('text', m.text, 'metadata', " +
            "jsonb_build_object('role', m.role, 'createdAt', m.created_at)) order by m.id), '[]')::text from chats c " +
            "join chat_messages m on m.chat_id = c.id where c.source = 'website' and c.external_id = $1", [chatId])
        for (entry in jsonObjects(chat)) {
            let raw = jsonText(entry, "text")
            entry.put("text", JsonString(stripSystemMetaTags(raw)))
            if (entry.get("metadata").flatMap { meta: JsonValue => (meta as JsonObject).map { m: JsonObject => jsonText(m, "role") } } ==
                Some("assistant")) {
                putChoices(entry, jsonText(entry, "text"))
                if (let Some(tag) <- readOfferNavTag(raw)) {
                    entry.put("offerNav", OfferNavView(tag.level, "", tag.kind, 0, tag.parent, tag.next, []).descriptor(tag.id))
                }
            }
        }
        let result = jsonOf([("chat", chat)])
        if (let Some(turn) <- live) {
            result.put("liveTurn", turn)
        }
        ok(result)
    }

    public func settle(turn: MaxibotTurn): Response {
        let spentBefore = aiCostSnapshot()
        let started = MonoTime.now()
        try {
            settleTurn(turn)
        } finally {
            let spent = aiCostSnapshot().minus(spentBefore)
            println(spent.format("user-question"))
            persistAiTurnCost(db, spent, AiTurnLabels(newAiTurnId(), "user-question",
                channel: if (turn.telegram) { "telegram" } else { "website" }, chatKey: turn.chatId,
                intent: classifyTurnIntent(turn.costTool, turn.listActive), tool: turn.costTool,
                durationMs: (MonoTime.now() - started).toMilliseconds()))
        }
    }

    func settleTurn(turn: MaxibotTurn): Response {
        let reply = try {
            answer(turn)
        } catch (e: AiError) {
            println("[UserQuestion] handler failed (${e.status} ${e.code}): ${e.message}")
            if (isBudgetFailure(e)) {
                return fail(408, "Request timeout. Please try again.")
            }
            return fail(500, "Internal server error")
        }
        if (let Some(gate) <- turn.vehicle) {
            if (reply.text != "") {
                reply.text = "${gate.note}${applyReferenceVinCaution(reply.text, gate.isReference)}"
            }
            reply.vehicleContext = gate.context
        }
        let answered = jsonOf([("response", JsonString(reply.text)), ("matchedPartIds", JsonArray()), ("oemCandidates", JsonArray())])
        putChoices(answered, reply.text)
        if (let Some(context) <- reply.vehicleContext) {
            answered.put("vehicleContext", context)
        }
        if (let Some(prompt) <- reply.prompt) {
            answered.put("promptSent", JsonBool(true))
            answered.put("prompt", prompt)
        }
        if (let Some(nav) <- reply.offerNav) {
            answered.put("offerNav", nav)
        }
        if (reply.noMoreOffers) {
            answered.put("noMoreOffers", JsonBool(true))
        }
        if (reply.orderStatus != "") {
            answered.put("status", JsonString(reply.orderStatus))
        }
        if (let Some(next) <- reply.autoContinue) {
            answered.put("autoContinue", next)
        }
        if (reply.contactRequested) {
            answered.put("contactRequested", JsonBool(true))
        }
        if (!reply.images.isEmpty()) {
            answered.put("images", JsonArray(reply.images |> map { url: String => (JsonString(url) as JsonValue).getOrThrow() } |>
                collectArrayList))
        }
        ok(answered)
    }

    func vehicleChoice(request: Request, body: JsonObject): Response {
        let channel = if (body.get("conversationChannel").isNone()) { "web" } else { jsonText(body, "conversationChannel") }
        if (channel != "web" && channel != "telegram") {
            throw ApiError(400, "Unsupported conversation channel.")
        }
        let userId = auth.session(request).map { session: Session => session.user.id }
        let externalId = match (userId) {
            case Some(id) => "${(CHANNEL_OFFSETS.get(channel) ?? 0) + id}"
            case None where validExternalChatId(body.get("chatId")) => chatIdOf(request, body)
            case None => throw ApiError(400, "Unknown conversation.")
        }
        promptAnswer(answerPrompt(externalId, userId, VEHICLE_PROMPT_KIND, jsonText(body, "nonce"), jsonText(body, "optionId")))
    }

    func promptAnswer(result: JsonObject): Response {
        if (jsonText(result, "status") == "failed") {
            return fail(502, "That choice could not be saved. Please try again.")
        }
        ok(result)
    }

    public func answerPrompt(chatId: String, userId: ?Int64, kind: String, nonce: String, optionId: String): JsonObject {
        if (!validPromptNonce(nonce)) {
            throw ApiError(400, "Malformed prompt reference.")
        }
        if (kind == VEHICLE_PROMPT_KIND) {
            return vehicleAnswer(chatId, userId, nonce, optionId)
        }
        if (kind != PROMPT_REPAIR_DISCOUNT && kind != PROMPT_CHOOSE_CAR) {
            throw ApiError(400, "Unsupported prompt kind.")
        }
        if (kind == PROMPT_CHOOSE_CAR) {
            return carChoice(userId ?? throw ApiError(401, UNAUTHENTICATED), chatId, nonce, optionId.trimAscii())
        }
        let decision = parseRepairDiscountAnswer(optionId) ?? throw ApiError(400, "Choose one of the offered options.")
        let chatRowId = chatRowIdOf(chatId) ?? return jsonOf([("status", JsonString("stale"))])
        match (answerRepairDiscountPrompt(db, chatRowId, decision, nonce: nonce)) {
            case Some(parked) => jsonOf([("status", JsonString("applied")),
                ("queryText", parked.map { q: String => (JsonString(q) as JsonValue).getOrThrow() } ?? JsonNull())])
            case None => jsonOf([("status", JsonString("stale"))])
        }
    }

    func vehicleAnswer(chatId: String, userId: ?Int64, nonce: String, optionId: String): JsonObject {
        if (!validVehicleOption(optionId)) {
            throw ApiError(400, "Choose one of the offered options.")
        }
        let result = try {
            answerVehicleChoice(db, chatId, userId, nonce, optionId, loadVehicleGarage(db, userId),
                vehicleFlowDeps(db, userId, vision))
        } catch (e: ApiError) {
            throw e
        } catch (e: Exception) {
            println("[Maxi] vehicle prompt answer failed (${e.message})")
            return jsonOf([("status", JsonString("failed"))])
        }
        if (result.status == "stale") {
            return jsonOf([("ok", JsonBool(true)), ("status", JsonString("stale"))])
        }
        let status = if (result.resumeToken != "") { "resumed" } else if (result.selection.isSome()) { "switched" } else { "applied" }
        let answered = jsonOf([("ok", JsonBool(true)), ("status", JsonString(status)),
            ("message", result.message.map { text: String => (JsonString(text) as JsonValue).getOrThrow() } ?? JsonNull()),
            ("prompt", result.prompt.map { prompt: JsonObject => (prompt as JsonValue).getOrThrow() } ?? JsonNull()),
            ("vehicleContext", result.vehicleContext.map { context: JsonObject => (context as JsonValue).getOrThrow() } ?? JsonNull())])
        if (result.resumeToken != "") {
            answered.put("vehicleSearchToken", JsonString(result.resumeToken))
        }
        if (let Some(selection) <- result.selection) {
            answered.put("selection", jsonOf([("kind", JsonString(selection.kind)), ("carId", intJson(selection.carId)),
                ("referenceGarageId", intJson(selection.referenceGarageId))]))
            answered.put("queryText", result.resumeQuery.map { text: String => (JsonString(text) as JsonValue).getOrThrow() } ??
                JsonNull())
        }
        answered
    }

    func promptResponse(request: Request): Response {
        let body = request.json()
        if (jsonText(body, "kind") == VEHICLE_PROMPT_KIND) {
            return vehicleChoice(request, body)
        }
        let user = auth.requireUser(request)
        let channel = if (body.get("conversationChannel").isNone()) { "web" } else { jsonText(body, "conversationChannel") }
        if (channel != "web" && channel != "telegram") {
            throw ApiError(400, "Unsupported conversation channel.")
        }
        let kind = jsonText(body, "kind")
        if (kind != PROMPT_REPAIR_DISCOUNT && kind != PROMPT_CHOOSE_CAR) {
            throw ApiError(400, "Unsupported prompt kind.")
        }
        promptAnswer(answerPrompt("${(CHANNEL_OFFSETS.get(channel) ?? 0) + user.id}", user.id, kind, jsonText(body, "nonce"),
            jsonText(body, "optionId")))
    }

    func carChoice(userId: Int64, chatId: String, nonce: String, optionId: String): JsonObject {
        let stale = jsonOf([("status", JsonString("stale"))])
        if (optionId == CAR_OPTION_OTHER) {
            if (switchCarSelectionToAwaitingVin(db, chatId, nonce).isNone()) {
                return stale
            }
            return jsonOf([("status", JsonString("awaiting_vin")), ("message", JsonString(VIN_REQUEST_FOR_NEW_CAR_MESSAGE)),
                ("queryText", JsonNull())])
        }
        let carId = match (Int64.tryParse(optionId)) {
            case Some(id) where id > 0 && optionId.size <= 16 && !optionId.startsWith("0") => id
            case _ => throw ApiError(400, "Choose one of the offered options.")
        }
        let queryText = consumeCarSelectionChoice(db, chatId, carId, nonce) ?? return stale
        match (resolveSelectedCar(db, userId, carId)) {
            case Some((vin, _)) => jsonOf([("status", JsonString("resumed")), ("queryText", JsonString(queryText)),
                ("vin", JsonString(vin)), ("carId", JsonInt(carId))])
            case None => jsonOf([("status", JsonString("unresolved")), ("message",
                JsonString("Не удалось определить выбранный автомобиль. Пришлите, пожалуйста, его VIN-код.")),
                ("queryText", JsonNull())])
        }
    }

    public func chatRowIdOf(chatId: String): ?Int64 {
        match (db.json("select id from chats where source = 'website' and external_id = $1", [chatId])) {
            case id: JsonInt => id.getValue()
            case _ => None
        }
    }

    func chatIdOf(request: Request, body: JsonObject): String {
        let channel = jsonText(body, "conversationChannel")
        match (auth.session(request)) {
            case Some(session) => "${(CHANNEL_OFFSETS.get(if (channel == "") { "web" } else { channel }) ?? 0) + session.user.id}"
            case None =>
                let claimed = jsonScalar(body.get("chatId"))
                if (!validExternalChatId(body.get("chatId")) || (Int64.tryParse(claimed) ?? 0) > ACCOUNT_CHAT_ID_OFFSET ||
                    claimed.size >= 10) {
                    throw ApiError(401, "Sign in to continue this conversation")
                }
                claimed
        }
    }

    func gateVehicle(turn: MaxibotTurn): ?MaxibotReply {
        let raw = turn.selection ?? return None
        turn.progress("checking_vehicle")
        let input = VehicleTurnInput()
        input.userId = turn.userId
        input.text = String.join(turn.texts, delimiter: "\n")
        input.images = turn.images
        input.rawSelection = raw
        input.functionArgs = turn.args
        let gate = VehicleGate()
        try {
            let outcome = handleVehicleTurn(db, turn.chatId, input, loadVehicleGarage(db, turn.userId),
                vehicleFlowDeps(db, turn.userId, vision))
            if (outcome.kind != "proceed" && outcome.kind != "pass") {
                let text = if (outcome.text == "") { "Уточните, пожалуйста, автомобиль." } else { outcome.text }
                saveTurn(turn.chatId, String.join(turn.texts, delimiter: "\n"), text)
                let reply = MaxibotReply(text)
                reply.prompt = outcome.prompt
                reply.vehicleContext = outcome.vehicleContext
                return reply
            }
            gate.context = outcome.vehicleContext ?? JsonObject()
            if (outcome.kind == "proceed") {
                gate.override = decisionOverride(outcome.decision.getOrThrow())
                gate.note = outcome.note
                gate.forceSearch = outcome.messages.size == 1
                turn.texts = outcome.messages
                turn.images = []
                turn.args = if (outcome.messages.size == 1) {
                    jsonOf([("partName1", JsonString(outcome.messages[0])), ("rawSearchQuery", JsonString(outcome.messages[0]))])
                } else {
                    JsonObject()
                }
            } else {
                gate.override = outcome.override ?? VehicleOverride()
                let remaining = JsonObject()
                for ((key, value) in turn.args.getFields()) {
                    if (key != "vehicleSearchToken" && key != "activeCarVin") {
                        remaining.put(key, value)
                    }
                }
                turn.args = remaining
            }
        } catch (e: Exception) {
            println("[VehicleFlow] identification failed (${e.message})")
            gate.override = VehicleOverride()
            gate.context = selectionContext(VehicleSelection.none())
        }
        turn.vehicle = gate
        None
    }

    public func answer(turn: MaxibotTurn): MaxibotReply {
        let client = agent() ?? throw AiError(500, "AI clients failed to initialize")
        let turnEnd = MonoTime.now() + turnBudget()
        client.turnDeadline = turnEnd
        turn.progress("understanding_request")
        if (let Some(envelope) <- turn.prepared && envelope.vin != "") {
            turn.vehicle = preparedGate(envelope)
        }
        if (let Some(gated) <- gateVehicle(turn)) {
            return gated
        }
        let stored = loadChatMessages(turn.chatId)
        let messages = ArrayList<JsonObject>([jsonOf([("role", JsonString("system")),
            ("content", JsonString(systemPrompt(describeBusinessNow())))])])
        messages.add(all: promptHistory(stored))
        let spoken = if (turn.texts.isEmpty()) { [""] } else { turn.texts }
        for (text in spoken) {
            messages.add(jsonOf([("role", JsonString("user")), ("content", JsonArray([jsonOf([("type", JsonString("text")),
                ("text", JsonString(text))])]))]))
        }
        let lastText = if (turn.texts.isEmpty()) { "" } else { turn.texts[turn.texts.size - 1] }
        let photo = readPhotos(turn, client, stored, messages)
        turn.photoPart = photo.partName
        if (let Some(document) <- photo.document && !photo.identified && photo.parts.size < 2) {
            let typed = applyPartSlang(prepareRequestText(stripVinTokens(String.join(turn.texts, delimiter: "\n"))).text)
            if (!namesPart(typed)) {
                let reply = photoDocumentReply(document)
                saveTurn(turn.chatId, withPhotoMemory(if (turn.texts.isEmpty()) { PHOTO_ONLY_TEXT } else {
                    String.join(turn.texts, delimiter: "\n") }, buildPhotoMemoryTag(photo.photos.toArray())),
                    withTags(reply, [activeCarTag(if (document.vinCertain) { document.vin } else { readActiveCarVin(stored) ?? "" })]))
                return MaxibotReply(reply)
            }
        }
        if (let Some(document) <- photo.document && document.vinCertain && jsonText(turn.args, "vin") == "" &&
            extractVin(lastText).isNone()) {
            turn.args.put("vin", JsonString(document.vin))
        }
        let userText = withPhotoMemory(if (!turn.texts.isEmpty()) {
            String.join(turn.texts, delimiter: "\n")
        } else if (turn.imageCount > 0) {
            PHOTO_ONLY_TEXT
        } else {
            ""
        }, buildPhotoMemoryTag(photo.photos.toArray()))
        let lastAssistant = lastAssistantText(stored) ?? ""
        let chatRow = chatRowIdOf(turn.chatId)
        let settled = chatRow.flatMap { row: Int64 => settleRepairDiscountReply(db, row, lastText) }
        if (settled.isNone()) {
            if (let Some(answered) <- settleVisitAttachReply(db, events, turn.userId, lastAssistant, lastText)) {
                saveTurn(turn.chatId, userText, withTags(answered, [activeCarTag(readActiveCarVin(stored) ?? "")]))
                return MaxibotReply(answered)
            }
        }
        let resumedQuery = settled.flatMap { answer: (String, ?String) => answer[1] }
        let repairOpen = if (settled.isNone()) {
            chatRow.map { row: Int64 => readRepairDiscountPrompt(db, row) }.flatMap { prompt: RepairDiscountPrompt =>
                if (prompt.status == "asked") { prompt.parkedQuery ?? "" } else { None<String> } }
        } else {
            None<String>
        }
        let statusIntent = detectCustomerStatusIntent(lastText)
        let gatedVin = turn.vehicle.flatMap { gate: VehicleGate => gate.carriedVin }
        let carried = gatedVin ?? (if (wantsDifferentCar(lastText)) { "" } else { readActiveCarVin(stored) ?? "" })
        let forceSearch = turn.vehicle.map { gate: VehicleGate => gate.forceSearch } ?? false
        let loyalty = loyaltyPercentOf(db, turn.userId)
        var plan = CartPlan()
        plan.chatRowId = chatRow
        if (settled.isNone() && statusIntent.isNone() && !forceSearch && turn.prepared.isNone()) {
            let plannerText = if (photo.parts.size >= 2) {
                numberedPartList(photo.parts.toArray() |> map { part: (String, String) => part[0] } |> collectArray)
            } else {
                lastText
            }
            let task = TaskModel(db, client)
            let carLabel = match (turn.vehicle) {
                case Some(gate) where jsonText(gate.context, "kind") != "none" => jsonText(gate.context, "label").split(" · ")[0]
                case _ => ""
            }
            let readList = { text: String =>
                Some(readPartListWithSearch(text, carDescriptor: carLabel) ?? extractWithModel(text, task))
            }
            let freshPartRequest = turn.imageCount == 0 && !jsonTruthy(turn.args.get("showMore")) &&
                !jsonTruthy(turn.args.get("continue")) && requiresFreshCatalogLookup(lastText, 0, lastAssistant: lastAssistant)
            let tappedReadBack = match (turn.args.get("listReadBack")) {
                case Some(shown: JsonString) => Some(shown.getValue())
                case _ => None<String>
            }
            plan = CartPlanner(db, task, { id: String => chatRowFor(id) }, extractParts: readList, kitCheck: checkKits).plan(
                CartTurn(chatRow, turn.chatId,
                plannerText, turn.imageCount > 0, lastAssistant, loyalty, lastPartRequest(stored),
                turn.args.get("offerNav").flatMap { value: JsonValue => value as JsonObject }, carried,
                freshPartRequest: freshPartRequest, tappedReadBack: tappedReadBack))
        }
        turn.listActive = (plan.queue.map { queue: PartQueue => queue.total } ?? 0) >= 2
        if (let Some(query) <- resumedQuery) {
            if (let Some(row) <- chatRow) {
                resumeQueueHead(plan, row, query)
            }
        }
        let listing = if (turn.prepared.isNone() && (plan.forcedTool == Some(SCRAPE_TOOL) || resumedQuery.isSome())) {
            releasePrepared(turn, plan, stored, messages, lastText, client, turnEnd)
        } else {
            ListRelease()
        }
        if (let Some(ready) <- listing.answer) {
            return answerFromPrepared(turn, plan, listing, ready, userText)
        }
        if (let Some((query, total, readyCount)) <- listing.stillRunning) {
            let waiting = MaxibotReply("🔎 Ещё подбираю варианты по списку: готово ${readyCount} из ${total}. Покажу, как только будут " +
                "готовы.")
            let row = plan.chatRowId ?? 0
            if (claimPreparedRelease("wait:${row}:${query}")) {
                waiting.autoContinue = jsonOf([("reason", JsonString("queue_resume")), ("query", JsonString(query))])
            }
            let carriedTags = ArrayList<String>()
            carryPendingTags(carriedTags, lastAssistant)
            saveTurn(turn.chatId, userText, withTags(waiting.text, carriedTags.toArray()))
            releaseListClaim(listing)
            return waiting
        }
        let notices = ArrayList<String>(plan.notices)
        let tags = ArrayList<String>()
        let footers = ArrayList<String>()
        if (plan.ambiguous) {
            notices.add(brandChoiceQuestion(plan.ambiguousCandidates, chatRow.flatMap { row: Int64 => latestSearch(db, row) }))
        }
        if (plan.answered) {
            let reply = MaxibotReply(sanitizeClientText(String.join(notices.toArray(), delimiter: "\n\n").trimAscii(),
                shownArticles: articleAllowlist(turn, messages, notices.toArray())))
            if (let Some(view) <- plan.navView) {
                reply.offerNav = view.descriptor(plan.navId)
                tags.add(view.tag(plan.navId))
            }
            addPlanTags(tags, plan, carried, turn)
            tags.add(activeCarTag(carried))
            saveTurn(turn.chatId, userText, withTags(reply.text, tags.toArray()))
            return reply
        }
        let saved = chatRow.flatMap { row: Int64 => latestSearch(db, row) }
        let substituteTarget = plan.activeQueueItem.map { item: QueueItem => item.query } ??
            (if (jsonText(turn.args, "partName1") != "") { jsonText(turn.args, "partName1") } else { lastText })
        let substitutionResume = readSubstitutionTag(lastAssistant).flatMap { pending: PartSubstitute =>
            if (sameSubstituteName(pending.to, substituteTarget)) { pending } else { None }
        }
        if (let Some(resumed) <- substitutionResume) {
            notices.add("🔁 ${resumed.note}")
        }
        let expansionAsked = saved.isSome() && isVendorExpansionIntent(lastText)
        let showMore = jsonTruthy(turn.args.get("showMore"))
        let freshLookup = requiresFreshCatalogLookup(lastText, turn.imageCount, lastAssistant: lastAssistant) || expansionAsked ||
            showMore
        let clock = describeBusinessNow()
        let spokenTime = if (isAwaitingReservationSlot(lastAssistant)) { resolveSpokenTime(lastText) } else { None<String> }
        if (let Some(time) <- spokenTime) {
            messages.add(jsonOf([("role", JsonString("user")), ("content", JsonString("[SYSTEM_NOTE] The customer's reply resolves " +
                "to ${time} (business hours are ${clock.openTime}-${clock.closeTime}, it is now ${clock.time} on ${clock.date} " +
                "${clock.offset}). Use \"${time}\" as the reservation time -- do not ask the customer to disambiguate it." +
                (if (time < clock.time) { " That hour has already passed today, so it can only mean ${clock.tomorrow} (or a " +
                "later day) -- confirm the day with the customer before booking." } else { "" })))]))
        }
        let dateReverification = readReservationStage(lastAssistant) == "date" && looksLikeDateReply(lastText)
        let slotReply = isAwaitingReservationSlot(lastAssistant) && !lastAssistant.contains("Запись сохранена в личном кабинете") &&
            (looksLikeDateReply(lastText) || spokenTime.isSome() || normalizeLicencePlate(extractPlateToken(lastText))[1])
        let pickTool = if (saved.isSome() && isBareOrdinalReply(lastText) &&
            findOrdinalValue(lastText, saved.getOrThrow().analogs.size).isSome()) {
            Some(if (plan.inFlight) { "add_to_cart" } else { ORDER_PARTS_TOOL })
        } else {
            None<String>
        }
        let forced: ?String = if (statusIntent.isSome()) {
            "check_customer_status"
        } else if (resumedQuery.isSome()) {
            SCRAPE_TOOL
        } else if (plan.forcedTool.isSome()) {
            plan.forcedTool
        } else if (substitutionResume.isSome() || forceSearch) {
            SCRAPE_TOOL
        } else if (dateReverification || slotReply) {
            RESERVATION_TOOL
        } else if (freshLookup && (!plan.sideTurn || expansionAsked || showMore)) {
            SCRAPE_TOOL
        } else {
            pickTool
        }
        if (plan.inFlight || plan.sideTurn) {
            messages.add(jsonOf([("role", JsonString("user")), ("content", JsonString(listStateNote(plan)))]))
        }
        let bareName = if (forced == Some(SCRAPE_TOOL) && freshLookup && !expansionAsked && !showMore && plan.forcedTool.isNone() &&
            !dateReverification &&
            !plan.inFlight && substitutionResume.isNone() && resumedQuery.isNone() && turn.imageCount == 0 && turn.texts.size == 1 &&
            extractVin(lastText).isNone() && HashSet<String>(collectHistoryVins(stored)).size <= 1) {
            bareSearchName(lastText)
        } else {
            None<String>
        }
        let suppliedExpansion = showMore && looksLikeArticle(jsonText(turn.args, "partNumber")) &&
            jsonText(turn.args, "partName1").trimAscii() != ""
        let backendTool = plan.forcedTool.flatMap { name: String =>
            if (name == "checkout_cart" || name == "review_cart" || name == ASK_MORE_PARTS_TOOL) { name } else { None }
        }
        let botchedRepairReply = repairOpen.isSome() && plan.sideTurn && looksLikeBotchedReply(lastText)
        var routed = match (statusIntent) {
            case Some(categories) => preResolvedStatusCall(categories)
            case None where botchedRepairReply => jsonOf([("role", JsonString("assistant")), ("content", JsonString(""))])
            case None where backendTool.isSome() => preResolvedCall(backendTool.getOrThrow(), plan.forcedArgs)
            case None where suppliedExpansion => preResolvedSearchCall(jsonText(turn.args, "partName1").trimAscii())
            case None where turn.prepared.isSome() => preResolvedSearchCall(jsonText(turn.args, "partName1"))
            case None where bareName.isSome() => preResolvedSearchCall(bareName.getOrThrow())
            case None =>
                let named = firstSome(forced) { => jevCustomerTool(lastText, turn.imageCount > 0) }
                let pendingState = SYSTEM_META_TAG.findAll(lastAssistant) |> any { tag: MatchData =>
                    metaTagKey(tag.matchString()) != "search_vin" }
                let lite = if (named.isNone() && liteConversationEnabled() && turn.imageCount == 0 &&
                    (plan.sideTurn || (!plan.inFlight && !pendingState))) {
                    runLiteConversation(client, stored, lastText, clock)
                } else {
                    None<LiteReply>
                }
                match (lite) {
                    case Some(answered) where !answered.handoff =>
                        jsonOf([("role", JsonString("assistant")), ("content", JsonString(answered.reply))])
                    case _ => routeWithModel(client, messages, named)
                }
        }
        if (jsonObjects(routed.get("tool_calls")).isEmpty() && ORDER_INTENT.find(lower(lastText)).isSome()) {
            messages.add(jsonOf([("role", JsonString("user")), ("content", JsonString(if (plan.inFlight) {
                "USER INTENT: pick a part from the list just shown. Use add_to_cart with the chosen analog (include its article). " +
                    "Do not order yet."
            } else {
                "USER INTENT: Order parts. Please use order_parts function with available analogs from chat history."
            }))]))
            routed = routeWithModel(client, messages, Some(if (plan.inFlight) { "add_to_cart" } else { ORDER_PARTS_TOOL }))
        }
        var reply = MaxibotReply(stripSystemMetaTags(jsonText(routed, "content")))
        var carVin = carried
        var autoContinue: ?(String, String) = None
        var morePartsPending = plan.morePartsPending
        var searchedThisTurn = false
        var lastSearch: ?PartSearchReply = None
        if (let Some(call) <- (jsonObjects(routed.get("tool_calls")) |> first)) {
            let function = (call.get("function") ?? JsonObject()) as JsonObject ?? JsonObject()
            let arguments = try { JsonValue.fromStr(jsonText(function, "arguments")).asObject() } catch (_: Exception) {
                JsonObject()
            }
            let name = jsonText(function, "name")
            turn.costTool = name
            turn.progress(progressStageFor(name))
            reply = match (name) {
                case "check_customer_status" => MaxibotReply(customerStatus(normalizeStatusCategories(arguments.get("categories")),
                    turn))
                case "scrape_website" =>
                    searchedThisTurn = true
                    let sideQuery = jsonText(plan.forcedArgs, "partName1")
                    let forcedQuery = if (resumedQuery.isSome()) {
                        resumedQuery
                    } else if (plan.activeQueueItem.isSome()) {
                        plan.activeQueueItem.map { item: QueueItem => item.query }
                    } else if (plan.forcedTool == Some(SCRAPE_TOOL) && sideQuery != "") {
                        sideQuery
                    } else {
                        None<String>
                    }
                    let searched = PartSearch(db, client, offers: partOffers).run(turn, chatRowFor(turn.chatId), arguments,
                        forcedQuery, stored, messages, inferred: if (expansionAsked) { saved } else { None },
                        substituteAllowed: substitutionResume.isNone())
                    lastSearch = searched
                    carVin = searched.activeVin ?? carried
                    tags.add(searched.navTag)
                    tags.add(vendorTierTag(searched.vendorTierArticle))
                    tags.add(searched.questionTag)
                    if (let Some((partName, oem)) <- searched.unavailable) {
                        tags.add(buildPartUnavailableTag(UnavailablePart(partName, oem,
                            plan.activeQueueItem.map { item: QueueItem => item.id })))
                    }
                    if (let Some(found) <- searched.substitution) {
                        tags.add(substitutionTag(found))
                        if (plan.activeQueueItem.isNone()) {
                            autoContinue = ("part_substitution", found.to)
                        }
                    }
                    if (searched.searchAttempted) {
                        if (let Some(item) <- plan.activeQueueItem) {
                            autoContinue = advanceQueue(plan, item, searched, notices) ?? autoContinue
                            if (searched.searchedArticle.isNone() && !searched.outage && searched.detailQuestion != "") {
                                plan.partDetailPending = item.id
                            }
                            if (searched.searchedArticle.isSome()) {
                                prepareRestOfList(turn, plan, item, searched.activeVin ?? "", stored, messages, lastText, client)
                            }
                        }
                    }
                    let searchedReply = MaxibotReply(match (searched.toolResult) {
                        case Some(result) => phraseToolResult(client, messages, routed, call, result)
                        case None => searched.text
                    })
                    searchedReply.rendered = searched.toolResult.isNone()
                    searchedReply.prompt = searched.prompt
                    searchedReply.offerNav = searched.offerNav
                    searchedReply.noMoreOffers = searched.noMoreOffers
                    searchedReply
                case "find_and_send_pictures" =>
                    let photos = match (photoFetch) {
                        case Some(fetch) => OfferPhotos(db, turn.baseUrl, fetch: fetch)
                        case None => OfferPhotos(db, turn.baseUrl)
                    }
                    let (result, urls) = pictureToolResult(db, chatRow, lastText,
                        arguments.get("partData").flatMap { data: JsonValue => data as JsonObject } ?? JsonObject(), loyalty, photos)
                    let shown = MaxibotReply(phraseToolResult(client, messages, routed, call, result))
                    shown.images = urls
                    shown
                case _ where CART_TOOLS.contains(name) =>
                    let outcome = cartTool(name, arguments, chatRowFor(turn.chatId), loyalty, notices, lastText)
                    autoContinue = outcome.autoContinue ?? autoContinue
                    morePartsPending = morePartsPending || outcome.morePartsPending
                    if (let Some(lines) <- outcome.orderLines) {
                        orderedReply(turn, client, messages, routed, call, orderParts(turn, lines, stored, loyalty,
                            tags, cartId: outcome.cartId), footers, tags)
                    } else {
                        MaxibotReply(match (outcome.result) {
                            case Some(result) => phraseToolResult(client, messages, routed, call, result)
                            case None => ""
                        })
                    }
                case "order_parts" =>
                    let lines = jsonObjects(arguments.get("partNumbers")).toArray() |> map { entry: JsonObject =>
                        let line = OrderLine()
                        line.partName = jsonText(entry, "partName")
                        line.brand = jsonText(entry, "brand")
                        line.article = jsonText(entry, "article")
                        line.orderQuantity = max(1, Int64(optionalNumber(entry.get("orderQuantity")) ?? 1.0))
                        line.partPrice = optionalNumber(entry.get("partPrice")) ?? 0.0
                        line
                    } |> collectArray
                    orderedReply(turn, client, messages, routed, call, orderParts(turn, lines, stored, loyalty, tags),
                        footers, tags)
                case "submit_contact_phone" =>
                    MaxibotReply(phraseToolResult(client, messages, routed, call, submitPhone(turn, jsonText(arguments, "phone"))))
                case "make_reservation" =>
                    let booking = reserve(turn, arguments, stored, spokenTime, clock, loyalty, client)
                    if (booking.say != "") {
                        notices.add(booking.say)
                    }
                    if (booking.stage != "") {
                        tags.add(reservationStageTag(booking.stage))
                    }
                    if (booking.footer != "") {
                        footers.add(booking.footer)
                    }
                    let booked = MaxibotReply(match (booking.result) {
                        case Some(result) => phraseToolResult(client, messages, routed, call, result, instruction: booking.instruction)
                        case None => booking.text
                    })
                    booked.orderStatus = booking.result.map { result: JsonObject => jsonText(result, "status") } ?? ""
                    booked
                case "verify_contact_code" =>
                    orderedReply(turn, client, messages, routed, call, verifyCode(turn, jsonText(arguments, "code"), stored,
                        loyalty, tags), footers, tags)
                case _ => MaxibotReply("")
            }
        }
        if (let Some(tracked) <- plan.trackedQueueItem && plan.activeQueueItem.isNone()) {
            recordTrackedPart(plan, tracked, lastSearch)
        }
        turn.progress("preparing_response")
        var listStatusShown = false
        if (let Some(items) <- plan.listProposal && plan.listProposalKeptOpen) {
            footers.add(buildListProposalReminder(items))
        } else if (let Some(part) <- plan.partUnavailableOpen && !searchedThisTurn) {
            footers.add(buildPartUnavailableReminder(part.name))
        } else if (let Some(parked) <- repairOpen && plan.sideTurn && !searchedThisTurn) {
            footers.add(repairDiscountQuestion(parked))
        } else if (plan.sideTurn && !searchedThisTurn) {
            if (let Some(status) <- sideTurnStatus(turn, plan, stored, messages, lastText, client)) {
                listStatusShown = true
                let (line, hop) = describeListWhileAnswering(status)
                footers.add(line)
                if (hop) {
                    autoContinue = ("queue_resume", status.query)
                }
            }
        }
        let ours = ArrayList<String>(notices)
        ours.add(all: footers)
        if (reply.rendered) {
            ours.add(reply.text)
        }
        notices.add(reply.text)
        notices.add(all: footers)
        reply.text = sanitizeClientText(String.join(notices.toArray() |> map { part: String => part.trimAscii() } |>
            filter { part: String => part != "" } |> collectArray, delimiter: "\n\n"),
            shownArticles: articleAllowlist(turn, messages, ours.toArray()))
        if (!listStatusShown && (plan.queue.isSome() || plan.trackedQueueItem.isSome() || plan.activeQueueItem.isSome())) {
            if (let Some(chatRowId) <- plan.chatRowId) {
                let openLine = formatOpenItemsLine(getPartQueue(db, chatRowId))
                if (openLine != "") {
                    footers.add(openLine)
                }
            }
        }
        plan.morePartsPending = morePartsPending
        addPlanTags(tags, plan, carVin, turn)
        tags.add(buildPhotoPartTag(photo.partName, photo.confidence))
        tags.add(activeCarTag(carVin))
        if (plan.sideTurn && !searchedThisTurn) {
            carryPendingTags(tags, lastAssistant)
        }
        saveTurn(turn.chatId, userText, withTags(reply.text, tags.toArray()))
        releaseListClaim(listing)
        if (let Some((reason, query)) <- autoContinue) {
            reply.autoContinue = jsonOf([("reason", JsonString(reason)), ("query", JsonString(query))])
        }
        reply
    }

    func readPhotos(turn: MaxibotTurn, client: ChatAgent, stored: ArrayList<JsonObject>, messages: ArrayList<JsonObject>):
        PhotoIdentification {
        let note = { text: String =>
            messages.add(jsonOf([("role", JsonString("user")), ("content", JsonArray([jsonOf([("type", JsonString("text")),
                ("text", JsonString(text))])]))]))
        }
        var photo = PhotoIdentification()
        let typed = String.join(turn.texts, delimiter: " ")
        if (turn.images.isEmpty()) {
            if (!referencesPhoto(typed)) {
                return photo
            }
            if (let Some(descriptions) <- readPhotoMemory(stored)) {
                note(buildPhotoMemoryHint(descriptions, remembered: true))
            }
            if (let Some((name, confidence)) <- readPhotoPart(stored)) {
                photo.partName = name
                photo.confidence = confidence
                note(buildPhotoPartHint(name, confidence, remembered: true))
            }
            return photo
        }
        let hint = stripVinTokens(typed)
        if (!(squeezeSpaces(hint).split(" ", removeEmpty: true) |> any { token: String => looksLikeArticle(token) })) {
            turn.progress("image_processing")
            try {
                photo = identifyPartFromImages(resolveImagesForVision(db, turn.images), vision(), client, customerHint: hint)
            } catch (e: Exception) {
                println("[UserQuestion] image identification failed (${e.message})")
            }
        }
        let names = photo.parts.toArray() |> map { part: (String, String) => part[0] } |> collectArray
        if (names.size >= 2) {
            photo.partName = ""
            photo.confidence = ""
            note(buildPhotoListHint(names))
        } else if (photo.identified) {
            note(buildPhotoPartHint(photo.partName, photo.confidence, article: photo.article, brand: photo.brand))
        } else if (photo.document.isSome()) {
            note(PHOTO_DOCUMENT_HINT)
        } else {
            note(PHOTO_UNIDENTIFIED_HINT)
        }
        let descriptions = describePhotos(photo.photos.toArray())
        if (descriptions != "") {
            note(buildPhotoMemoryHint(descriptions))
        }
        photo
    }

    func checkKits(chatRow: Int64, companions: Array<CartCompanion>): Array<CartCompanion> {
        if (companions.isEmpty()) {
            return companions
        }
        try {
            match (vision()) {
                case Some(genai) => markCompanionsInKit(db, chatRow, companions, genai, photoFetch ?? fetchKitPhoto)
                case None => companions
            }
        } catch (e: Exception) {
            println("[KitContents] skipped (${e.message})")
            companions
        }
    }

    func resolveImages(request: Request): Response {
        auth.requireAdmin(request)
        let body = request.json()
        if ((stringsWithin(body.get("userImages"), MAX_TURN_IMAGES, MAX_IMAGE_LENGTH) ?? 0) == 0) {
            throw ApiError(400, "Invalid user images list")
        }
        let found = try {
            identifyPartFromImages(resolveImagesForVision(db, jsonStrings(body.get("userImages"))), vision(), agent())
        } catch (e: Exception) {
            eprintln("[ImageResolver] identification failed: ${e.message}")
            return fail(500, "Error while resolving user images")
        }
        if (!found.identified) {
            return fail(422, "Could not identify a part from the images")
        }
        ok(jsonOf([("partName", JsonString(found.partName))]))
    }

    func listEnvelope(turn: MaxibotTurn, chatRow: Int64, stored: ArrayList<JsonObject>, messages: ArrayList<JsonObject>,
        lastText: String, client: ChatAgent): ?PreparedSearch {
        let envelope = PreparedSearch()
        envelope.userId = turn.userId
        envelope.repairDiscountPercent = readChatRepairDiscount(db, chatRow)
        let own = turn.vehicle.flatMap { gate: VehicleGate => gate.selection }.flatMap { chosen: VehicleOverride => chosen.vin } ??
            readActiveCarVin(stored) ?? ""
        if (own != "") {
            envelope.vin = own
            return envelope
        }
        if (let Some(decision) <- turn.vehicle.flatMap { gate: VehicleGate => gate.decision } && decision.vin != "") {
            envelope.vin = decision.vin
            envelope.vinKind = if (decision.kind == "reference") { "reference" } else { "customer" }
            return envelope
        }
        let described = describedCarFor(carFromConversation(stored, lastText), { =>
            describeSearchCar([], messages, client, catalogMatchModel()) }) ?? return None
        if (described.engine == "") {
            described.engine = engineAnswerFromHistory(stored, lastText) ?? ""
        }
        let engineAsked = described.engineUnknown || askedEngineVolumeLast(stored)
        if (let Some((_, vin)) <- findReferenceForDescribedCar(db, described, engineAsked: engineAsked)) {
            envelope.vin = vin
            envelope.vinKind = "reference"
            return envelope
        }
        if (!describedCarComplete(described, engineAsked: engineAsked)) {
            return None
        }
        envelope.car = described.context()
        envelope
    }

    func repairSettled(chatRow: Int64): Bool {
        let status = readRepairDiscountPrompt(db, chatRow).status
        status == "accepted" || status == "declined"
    }

    func unpreparedItems(queue: PartQueue): Array<QueueItem> {
        queue.items |> filter { item: QueueItem =>
            item.status == "pending" && preparedSearchInFlight(item.id).isNone() && readPreparedSearch(db, item.id).isNone()
        } |> collectArray
    }

    func releasePrepared(turn: MaxibotTurn, plan: CartPlan, stored: ArrayList<JsonObject>, messages: ArrayList<JsonObject>,
        lastText: String, client: ChatAgent, turnEnd: MonoTime): ListRelease {
        let release = ListRelease()
        let head = plan.activeQueueItem ?? return release
        let chatRow = plan.chatRowId ?? return release
        let queue = plan.queue ?? return release
        if (claimPreparedRelease(head.id.toString())) {
            release.claimed = head.id
        }
        try {
            let envelope = listEnvelope(turn, chatRow, stored, messages, lastText, client) ?? return release
            if (!repairSettled(chatRow)) {
                return release
            }
            release.vinKind = envelope.vinKind
            release.listStart = plan.prepareQueue || (queue.items |> all { item: QueueItem => item.status == "pending" })
            let waitUntil = turnEnd - PREPARED_WAIT_MARGIN
            let toPrepare = unpreparedItems(queue)
            if (!toPrepare.isEmpty()) {
                turn.progress("vendor_lookup")
            }
            prepareQueueSearches(toPrepare, envelope, { hidden: MaxibotTurn => answer(hidden) },
                waitUntil: if (release.listStart) { waitUntil } else { MonoTime.now() })
            waitForPrepared(head.id, waitUntil)
            match (readPreparedSearch(db, head.id)) {
                case Some(ready) where preparedSearchInFlight(head.id).isNone() =>
                    release.answer = ready
                    release.vin = if (envelope.vinKind == "reference") { "" } else { envelope.vin }
                    turn.progress("offers_assembly")
                case _ where preparedSearchInFlight(head.id).isSome() =>
                    let readyCount = (queue.items |> filter { item: QueueItem =>
                        item.status != "pending" || readPreparedSearch(db, item.id).isSome() } |> collectArray).size
                    release.stillRunning = (head.query, queue.total, readyCount)
                case _ => ()
            }
        } catch (e: Exception) {
            println("[UserQuestion] prepared search release failed (${e.message})")
            release.answer = None
        }
        release
    }

    func answerFromPrepared(turn: MaxibotTurn, plan: CartPlan, listing: ListRelease, ready: PreparedAnswer, userText: String):
        MaxibotReply {
        let head = plan.activeQueueItem.getOrThrow()
        let chatRow = plan.chatRowId.getOrThrow()
        let total = plan.queue.map { queue: PartQueue => queue.total } ?? 1
        let notices = ArrayList<String>()
        if (listing.listStart && total >= 2) {
            notices.add("✅ Подобрал и проверил варианты по всем позициям (${total}). Показываю по очереди — выберите вариант для каждой.")
        }
        notices.add(all: plan.notices)
        notices.add(stripSystemMetaTags(ready.text))
        if (listing.listStart && listing.vinKind == "reference") {
            notices.add(REFERENCE_SEARCH_NOTE)
        }
        var autoContinue: ?JsonObject = None
        match (adoptPreparedSearch(db, ready, chatRow)) {
            case Some(article) => setQueueItemStatus(db, head.id, "searched", searchedArticle: article)
            case None =>
                setQueueItemStatus(db, head.id, "skipped")
                let next = getPartQueue(db, chatRow).flatMap { queue: PartQueue => queue.current() }
                if (let Some(pending) <- next) {
                    autoContinue = jsonOf([("reason", JsonString("queue_advance_after_miss")), ("query", JsonString(pending.query))])
                }
        }
        let reply = MaxibotReply(sanitizeClientText(String.join(notices.toArray() |> map { part: String => part.trimAscii() } |>
            filter { part: String => part != "" } |> collectArray, delimiter: "\n\n"), shownArticles: articleAllowlist(
            turn, ArrayList<JsonObject>(), notices.toArray())))
        reply.rendered = true
        reply.autoContinue = autoContinue
        if (let Some(tag) <- readOfferNavTag(ready.text)) {
            if (let Some(view) <- loadOfferNav(db, tag.id).flatMap { snapshot: OfferNavSnapshot =>
                renderOfferNavLevel(snapshot, tag.level) }) {
                reply.offerNav = view.descriptor(tag.id)
            }
        }
        let tags = ArrayList<String>()
        carryPendingTags(tags, ready.text)
        tags.add(activeCarTag(listing.vin))
        saveTurn(turn.chatId, userText, withTags(reply.text, tags.toArray()))
        deletePreparedChats(db, [head.id])
        releaseListClaim(listing)
        reply
    }

    func releaseListClaim(listing: ListRelease): Unit {
        if (let Some(itemId) <- listing.claimed) {
            releasePreparedClaim(itemId.toString())
        }
    }

    func prepareRestOfList(turn: MaxibotTurn, plan: CartPlan, searched: QueueItem, searchedVin: String,
        stored: ArrayList<JsonObject>, messages: ArrayList<JsonObject>, lastText: String, client: ChatAgent): Unit {
        let chatRow = plan.chatRowId ?? return
        let queue = getPartQueue(db, chatRow) ?? return
        let remaining = unpreparedItems(queue) |> filter { item: QueueItem => item.id != searched.id } |> collectArray
        if (remaining.isEmpty() || !repairSettled(chatRow)) {
            return
        }
        let envelope = if (searchedVin != "") {
            let own = PreparedSearch()
            own.userId = turn.userId
            own.vin = searchedVin
            own.repairDiscountPercent = readChatRepairDiscount(db, chatRow)
            Some(own)
        } else {
            listEnvelope(turn, chatRow, stored, messages, lastText, client)
        }
        if (let Some(found) <- envelope) {
            prepareQueueSearches(remaining, found, { hidden: MaxibotTurn => answer(hidden) })
        }
    }

    func sideTurnStatus(turn: MaxibotTurn, plan: CartPlan, stored: ArrayList<JsonObject>, messages: ArrayList<JsonObject>,
        lastText: String, client: ChatAgent): ?ListStatus {
        let chatRow = plan.chatRowId ?? return None
        let queue = plan.queue ?? return None
        let head = queue.current() ?? return None
        let status = ListStatus()
        try {
            let pending = queue.items |> filter { item: QueueItem => item.status == "pending" } |> collectArray
            let ready = (pending |> filter { item: QueueItem => preparedReady(db, item) } |> collectArray).size
            let canPrepare = repairSettled(chatRow) && !pending.isEmpty()
            let envelope = if (canPrepare) { listEnvelope(turn, chatRow, stored, messages, lastText, client) } else { None<PreparedSearch> }
            if (let Some(found) <- envelope) {
                prepareQueueSearches(unpreparedItems(queue), found, { hidden: MaxibotTurn => answer(hidden) })
            }
            status.total = queue.total
            status.position = head.position + 1
            status.query = head.query
            status.awaitingPick = head.status == "searched"
            status.headReady = head.status == "pending" && preparedReady(db, head)
            status.headShownElsewhere = preparedReleaseClaimed(head.id.toString())
            status.readyCount = ready + (queue.items |> filter { item: QueueItem => item.status != "pending" } |> collectArray).size
            status.searching = pending.size > ready && envelope.isSome()
            status.canHop = status.headReady && !status.headShownElsewhere && claimPreparedRelease("hop:${chatRow}:${head.query}")
        } catch (e: Exception) {
            println("[UserQuestion] side-turn list status failed (${e.message})")
            return None
        }
        status
    }

    func resumeQueueHead(plan: CartPlan, chatRow: Int64, query: String): Unit {
        let found = getPartQueue(db, chatRow)
        if (found.isNone()) {
            return
        }
        let queue = found.getOrThrow()
        if (let Some(head) <- queue.current()) {
            if (head.status == "pending" && lower(head.query.trimAscii()) == lower(query.trimAscii())) {
                plan.queue = queue
                plan.cart = getCart(db, chatRow)
                plan.activeQueueItem = head
                plan.notices.add("🔎 Позиция ${head.position + 1} из ${queue.total}: ${head.query}")
            }
        }
    }

    func recordTrackedPart(plan: CartPlan, tracked: QueueItem, searched: ?PartSearchReply): Unit {
        try {
            match (searched) {
                case Some(found) where found.searchedArticle.isSome() =>
                    setQueueItemStatus(db, tracked.id, "searched", searchedArticle: found.searchedArticle)
                case Some(found) where found.detailQuestion != "" =>
                    parkQueueItem(db, tracked.id, found.detailQuestion)
                    plan.partDetailPending = tracked.id
                case Some(found) where found.substitution.isSome() =>
                    renameQueueItem(db, tracked.id, found.substitution.getOrThrow().to)
                case _ => setQueueItemStatus(db, tracked.id, "skipped")
            }
        } catch (e: Exception) {
            println("[UserQuestion] backlog record failed (${e.message})")
        }
    }

    func advanceQueue(plan: CartPlan, item: QueueItem, searched: PartSearchReply, notices: ArrayList<String>): ?(String, String) {
        if (let Some(article) <- searched.searchedArticle) {
            setQueueItemStatus(db, item.id, "searched", searchedArticle: article)
            return None
        }
        if (searched.outage) {
            return None
        }
        if (searched.detailQuestion != "") {
            parkQueueItem(db, item.id, searched.detailQuestion)
            return None
        }
        if (let Some(found) <- searched.substitution) {
            renameQueueItem(db, item.id, found.to)
            return ("part_substitution", found.to)
        }
        setQueueItemStatus(db, item.id, "skipped")
        let next = plan.chatRowId.flatMap { row: Int64 => getPartQueue(db, row) }.flatMap { queue: PartQueue =>
            queue.items |> filter { candidate: QueueItem => candidate.status == "pending" } |> first
        }
        match (next) {
            case Some(pending) =>
                notices.add("⚠️ Не нашёл: ${item.query}. Перехожу к следующей позиции.")
                ("queue_advance_after_miss", pending.query)
            case None =>
                notices.add("⚠️ Не нашёл: ${item.query}.")
                None
        }
    }

    func addPlanTags(tags: ArrayList<String>, plan: CartPlan, vin: String, turn: MaxibotTurn): Unit {
        if (let Some(pending) <- plan.setQuantity) {
            tags.add(pending.tag())
        }
        if (let Some(names) <- plan.companionsPending) {
            tags.add(companionsTag(names))
        }
        if (plan.kitAckPending) {
            tags.add(kitAckTag())
        }
        if (let Some((partName, items)) <- plan.shopParts) {
            let visit = if (turn.telegram) { turn.userId.flatMap { user: Int64 => activeSessionForCar(db, user, vin) } } else {
                None<Int64>
            }
            match (visit) {
                case Some(sessionId) =>
                    recordShopParts(db, sessionId, partName, items)
                    events?.publish("session.updated", sessionId)
                case None => tags.add(shopPartsTag(partName, items, vin))
            }
        }
        if (plan.morePartsPending) {
            tags.add(MORE_PARTS_TAG)
        }
        if (let Some(itemId) <- plan.partDetailPending) {
            tags.add(partDetailTag(itemId))
        }
        if (let Some((query, axis)) <- plan.sideClarify) {
            tags.add(sideClarifyTag(query, axis, queueItemId: plan.sideClarifyQueueItemId))
        }
        if (let Some(items) <- plan.listProposal) {
            tags.add(buildListProposalTag(items))
        }
        tags.add(brandChoiceTag(if (plan.ambiguous) { plan.ambiguousCandidates } else { plan.offerNarrowing }))
        if (let Some((groups, expandedKey)) <- plan.countryGroups) {
            tags.add(countryGroupTag(groups, expandedKey))
        }
    }

    func brandChoiceQuestion(candidates: Array<VendorOffer>, search: ?SavedSearch): String {
        let brand = candidates[0].brand
        let explanation = explainAnalogDifferences(db, candidates, search.map { s: SavedSearch => s.original.article } ?? "",
            genaiClient(), partName: search.map { s: SavedSearch => s.original.name } ?? "")
        let choices = if (explanation.ok) { explanation.text } else {
            String.join((0..candidates.size) |> map { i: Int64 => "${i + 1}) ${candidates[i].brand}".trimAscii() } |> collectArray,
                delimiter: "\n")
        }
        "У бренда ${brand} есть несколько вариантов этой детали:\n\n${choices}\n\n" +
            (if (explanation.ok) { "Какой вариант взять — первый или второй?" } else { "Какой вариант взять?" })
    }

    func reserve(turn: MaxibotTurn, arguments: JsonObject, stored: ArrayList<JsonObject>, spokenTime: ?String,
        clock: BusinessClock, loyalty: Float64, client: ChatAgent): BookingOutcome {
        let booking = BookingOutcome()
        let date = jsonText(arguments, "date").trimAscii()
        let time = spokenTime ?? jsonText(arguments, "time").trimAscii()
        let hours = resolveBookingHours(arguments.get("duration"))
        if (date == "" || date == "nothing") {
            booking.result = cartResult("missing_date", "No date was given. Today is ${clock.date} (${clock.time}, ${clock.timeZone} " +
                "${clock.offset}). Ask the customer which day they want to come in, then call make_reservation again with a " +
                "YYYY-MM-DD date that is today or later.")
            return booking
        }
        let slot = checkBookingSlot(date, time, clock)
        if (!slot.ok) {
            let result = cartResult("past_datetime", "${slot.reason} Offer ${slot.suggestedDate} at ${slot.suggestedTime} (or ask " +
                "which other day suits them). Apologise briefly, state the current time, and do NOT call make_reservation again in " +
                "this turn -- wait for the customer to name a new day or time first.")
            for ((key, value) in [("code", slot.code), ("currentDate", clock.date), ("currentTime", clock.time),
                ("timeZone", clock.timeZone), ("utcOffset", clock.offset), ("openingHours", "${clock.openTime}-${clock.closeTime}"),
                ("earliestAvailableToday", clock.earliestToday ?? ""), ("suggestedDate", slot.suggestedDate),
                ("suggestedTime", slot.suggestedTime)]) {
                result.put(key, JsonString(value))
            }
            booking.result = result
            booking.stage = "date"
            return booking
        }
        if (db.json("select id::text from calendar where date = $1::date", [date]) is JsonNull) {
            booking.result = cartResult("error", "На ${date} нет данных о расписании.")
            booking.stage = "date"
            if (turn.telegram) {
                booking.say = "На ${date} нет данных о расписании."
            }
            return booking
        }
        if (bookingMinutes(time).isNone()) {
            let capacity = summarizeDayCapacity(db, date, clock)
            let dayOver = jsonTruthy(capacity.get("dayOver"))
            capacity.put("status", JsonString(if (dayOver) { "day_over" } else { "success" }))
            capacity.put("message", JsonString(if (dayOver) {
                "${date} is over -- it is already ${clock.time} (${clock.timeZone}, ${clock.offset}) and every slot for that day " +
                    "has passed. Offer ${clock.tomorrow} instead, from ${clock.openTime}."
            } else {
                "Availability on ${date}. Offer ONLY the times in freeSlots -- any hour missing from it has either been taken " +
                    "or has already passed today."
            }))
            for ((key, value) in [("requestedDate", date), ("currentDate", clock.date), ("currentTime", clock.time),
                ("timeZone", clock.timeZone), ("utcOffset", clock.offset)]) {
                capacity.put(key, JsonString(value))
            }
            booking.result = capacity
            booking.instruction = "INSTRUCTION: Summarize availability in a friendly, customer-friendly way. Do not mention " +
                "'capacity', 'boxes', 'slots', mechanics, or any technical terms. Just list the start times that are still open and " +
                "ask which one suits them. Never offer a time that is not in freeSlots, and never offer an hour that has already " +
                "passed today."
            return booking
        }
        let end = addHoursToTime(time, hours)
        let overlapping = if (validateBookingWindow(time, end).isNone()) { countOverlappingBookings(db, date, time, end) } else { 0 }
        let refusal = validateBookingWindow(time, end) ?? (if (overlapping >= REPAIR_BOX_CAPACITY) {
            "All repair boxes are taken for that time. Please choose another time."
        } else {
            ""
        })
        if (refusal != "") {
            let result = cartResult("fail", "The Reason of the Fail: ${refusal}")
            result.put("capacity", JsonInt(REPAIR_BOX_CAPACITY))
            result.put("bookedDuringWindow", JsonInt(overlapping))
            booking.result = result
            return booking
        }
        if (turn.userId.isNone() && turn.telegram) {
            booking.say = "📱 Чтобы записаться на ремонт, сначала поделитесь, пожалуйста, своим контактом."
            return booking.ask(cartResult("needs_contact", "This customer has no account yet. Ask them to share their contact " +
                "so the booking can be completed."))
        }
        let userId = turn.userId ?? return booking.ask(cartResult("needs_phone", "This customer has no account yet. Ask for their " +
            "phone number, then call submit_contact_phone."))
        let cars = loadClientCars(db, userId)
        let wantedVin = jsonText(arguments, "vin").trimAscii().toAsciiUpper()
        let matching = if (wantedVin == "" || wantedVin == "NOTHING") { cars } else {
            cars |> filter { car: JsonObject => jsonText(car, "vin").trimAscii().toAsciiUpper() == wantedVin } |> collectArray
        }
        let car = if (matching.size == 1) { Some(matching[0]) } else { None<JsonObject> }
        var (plate, plateValid) = normalizeLicencePlate(jsonText(arguments, "licensePlate"))
        if (!plateValid) {
            if (let Some(found) <- car) {
                (plate, plateValid) = normalizeLicencePlate(jsonText(found, "license_plate"))
            }
        }
        if (car.isNone() || !plateValid) {
            booking.stage = "vehicle"
            booking.text = if (cars.isEmpty()) {
                "Не нашёл в базе автомобиль для этой записи. Укажите, пожалуйста, VIN обслуживаемого автомобиля."
            } else if (car.isNone()) {
                "Не удалось однозначно определить автомобиль по этому VIN. Подтвердите, пожалуйста, VIN, чтобы я мог завершить " +
                    "запись на нужный автомобиль."
            } else {
                let parts = date.split("-")
                "Чтобы записать вас на ${parts[2]}.${parts[1]}.${parts[0]} в ${time}, напишите, пожалуйста, гос. номер автомобиля " +
                    "(например, 123ABC01) — по нему мастер найдёт вашу машину, когда вы приедете."
            }
            return booking
        }
        let bookedCar = car.getOrThrow()
        let named = match (arguments.get("repairPartsIds")) {
            case Some(list: JsonArray) => list.getItems() |> map { id: JsonValue => jsonScalar(id).trimAscii() } |> collectArray
            case _ => Array<String>()
        }
        var orderIds = HashSet<String>(named.concat(extractOrderIdsFromHistory(stored)) |> filter { id: String => id != "" } |>
            collectArray).toArray()
        if (orderIds.isEmpty()) {
            orderIds = jsonObjects(db.json("select coalesce(jsonb_agg(jsonb_build_object('id', order_id) order by id), '[]')::text " +
                "from part_orders where user_id = $1::int and reservation_id is null and (purchase_date is null or purchase_date >= " +
                "now() - interval '${UNBOOKED_ORDER_DAYS} days')", [userId.toString()])).toArray() |> map { row: JsonObject =>
                jsonText(row, "id") } |> collectArray
        }
        let available = jsonObjects(db.json("select coalesce(jsonb_agg(jsonb_build_object('id', i.part_id, 'itemId', i.id, 'name', " +
            "i.name, 'article', i.article, 'quantity', i.quantity, 'price', i.price, 'arrival', i.arrival_date, 'status', i.status, " +
            "'purchased', o.purchase_date) order by i.id), '[]')::text from part_orders o join part_order_items i on " +
            "i.part_order_id = o.id where o.user_id = $1::int and o.order_id = any($2::text[])", [userId.toString(),
            textArrayLiteral(orderIds)]))
            .toArray()
        let orderedNames = available |> map { part: JsonObject => jsonText(part, "name") } |> collectArray
        let searchedNames = savedSearches(chatRowFor(turn.chatId)) |> map { s: SavedSearch => s.original.name } |>
            filter { name: String => name != "" } |> collectArray
        let (perPart, _) = derivePerPartWorks(orderedNames)
        let workLabels = HashSet<String>(perPart |> map { work: PlannedWork => lower(work.serviceType) } |> collectArray)
        let extras = ArrayList<String>()
        for (raw in (match (arguments.get("serviceTypes")) { case Some(list: JsonArray) => list.getItems() |> map { v: JsonValue =>
            jsonScalar(v).trimAscii() } |> collectArray
            case _ => Array<String>() }) where raw != "" && workLabels.add(lower(raw))) {
            extras.add(raw)
        }
        let planned = ArrayList<PlannedWork>(perPart)
        for (extra in extras) {
            planned.add(PlannedWork(extra, ""))
        }
        if (perPart.isEmpty() && extras.isEmpty()) {
            let (fallback, _) = deriveServiceTypes(if (orderedNames.isEmpty()) { searchedNames } else { orderedNames })
            for (serviceType in fallback) {
                planned.add(PlannedWork(serviceType, ""))
            }
        }
        if (planned.isEmpty()) {
            booking.result = cartResult("missing_details", "No work type could be determined -- this customer has ordered nothing " +
                "and searched for nothing in this conversation. Ask them what the car needs doing, then call make_reservation again.")
            return booking
        }
        let descriptions = serviceDescriptions(client, available, planned.toArray()) ?? return booking.ask(cartResult("error",
            "Could not process reservation details. Please try again."))
        let reservationId = persistReservation(userId, bookedCar, plate, date, time, end, loyalty, orderIds, available,
            planned.toArray(), descriptions)
        if (let Some(stream) <- events) {
            stream.publish("booking.created", reservationId, version: DateTime.now().toUnixTimeStamp().toMilliseconds())
        }
        booking.footer = formatRepairArrivalAddresses()
        if (turn.telegram) {
            booking.footer = "${booking.footer}\n\n${RESERVATION_ACCOUNT_LINK_TEXT}"
        }
        let result = cartResult("success", "Successfully created a reservation for ${date} at ${time} (${clock.timeZone}, " +
            "${clock.offset}). Confirm that exact date and time back to the customer. Do NOT write the shop addresses yourself " +
            "-- both are appended to your reply automatically. End your own text right after the confirmation so they read as " +
            "the closing lines.")
        result.put("serviceTypes", JsonArray(planned.toArray() |> map { work: PlannedWork => (JsonString(work.serviceType) as JsonValue)
            .getOrThrow() } |> collectArrayList))
        booking.result = result
        booking
    }

    func serviceDescriptions(client: ChatAgent, parts: Array<JsonObject>, planned: Array<PlannedWork>): ?HashMap<String, String> {
        let partsList = if (parts.isEmpty()) { "No parts selected." } else {
            String.join(parts |> map { p: JsonObject => "- ID: \"${jsonScalar(p.get("id"))}\", Name: \"${jsonText(p, "name")}\", " +
                "Part Number: \"${jsonText(p, "article")}\", Quantity: ${jsonScalar(p.get("quantity"))}, Unit Price: " +
                "${jsonScalar(p.get("price"))}, Arrival Date: \"${jsonScalar(p.get("arrival"))}\", Status: \"${jsonText(p, "status")}\""
            } |> collectArray, delimiter: "\n")
        }
        let required = String.join(planned |> map { work: PlannedWork => "- \"${work.serviceType}\"" + (if (work.partName != "") {
            " — for the part: ${work.partName}" } else { " — extra work the customer asked for, no part attached" }) } |> collectArray,
            delimiter: "\n")
        let prompt = "You are a reservation assistant. Use ONLY the parts provided below. DO NOT invent, guess, or fabricate any " +
            "part details.\nAVAILABLE PARTS (use these EXACTLY — do not change names, IDs, prices, or quantities):\n${partsList}\n" +
            "REQUIRED SERVICE TYPES (one job per ordered part — write a description for every one):\n${required}\nYou are " +
            "writing the human-readable description of each job. Which part belongs\nto which job is decided by the backend from " +
            "the part names, NOT by you — the\nparts list above is context so your wording matches the actual work.\n" +
            "INSTRUCTIONS:\n1. Return a JSON object with \"confirmationMessage\" and \"services\".\n2. Return one entry per service " +
            "type in the required list, each with:\n   - \"serviceType\": the exact string from the required list above, unchanged" +
            "\n   - \"description\": one short sentence describing that job, in Russian\n3. Do NOT invent service types, and do NOT " +
            "drop any from the list.\n4. NEVER mention prices, quantities, part ids, or a mechanic's name.\n5. Output ONLY valid " +
            "JSON. No markdown, no extra text.\nExample output structure:\n{\n  \"confirmationMessage\": \"Готово.\",\n  " +
            "\"services\": [\n    {\n      \"serviceType\": \"Замена масла и масляного фильтра\",\n      \"description\": " +
            "\"Замена моторного масла и масляного фильтра.\"\n    }\n  ]\n}"
        let reply = try {
            client.chat(ArrayList<JsonObject>([jsonOf([("role", JsonString("user")), ("content", JsonString(prompt))])]),
                jsonOf([("response_format", jsonOf([("type", JsonString("json_object"))]))]))
        } catch (e: AiError) {
            println("[Reservation] service plan call failed (${e.code})")
            return None
        }
        let services = parseServicePlan(jsonText(firstMessage(reply), "content")) ?? return None
        HashMap<String, String>(services)
    }

    func persistReservation(userId: Int64, car: JsonObject, plate: String, date: String, start: String, end: String,
        loyalty: Float64, orderIds: Array<String>, parts: Array<JsonObject>, planned: Array<PlannedWork>,
        descriptions: HashMap<String, String>): Int64 {
        let partsByName = HashMap<String, JsonObject>()
        for (part in parts) {
            partsByName[lower(jsonText(part, "name").trimAscii())] = part
        }
        let works = ArrayList<(String, String, Array<JsonObject>)>()
        let attached = HashSet<String>()
        for (work in planned) {
            let matched = if (work.partName == "") { Array<JsonObject>() } else {
                partsByName.get(lower(work.partName.trimAscii())).map { p: JsonObject => [p] } ?? []
            }
            for (part in matched) {
                attached.add(jsonScalar(part.get("id")))
            }
            works.add((work.serviceType, descriptions.get(work.serviceType) ?? work.serviceType, matched))
        }
        for (part in parts where !attached.contains(jsonScalar(part.get("id")))) {
            works.add(("Установка: ${jsonText(part, "name")}", "Установка детали «${jsonText(part, "name")}».", [part]))
        }
        db.transaction<Int64> {
            let id = Int64.parse(jsonScalar(db.json("insert into reservations (reservation_id, date, start_time, end_time, client_id, " +
                "client_phone, client_name, client_email, client_car_vin, client_car_make, client_car_model, client_car_year, " +
                "client_car_color, client_car_license_plate, client_discount_percent) select 'pending-' || md5(random()::text || " +
                "clock_timestamp()::text), ($1::date)::timestamp at time zone $2, $3, $4, u.id, coalesce(u.phone, ''), u.name, " +
                "u.email, $5, nullif($6, ''), nullif($7, ''), $8::int, nullif($9, ''), $10, $11::numeric from users u where " +
                "u.id = $12::int returning id::text", [date, businessTimeZone(), start, end, jsonText(car, "vin"), jsonText(car, "make"),
                jsonText(car, "model"), Int64.tryParse(jsonScalar(car.get("year"))).map { y: Int64 => y.toString() }, jsonText(car, "color"),
                plate, loyalty.toString(), userId.toString()])))
            db.query("update reservations set reservation_id = id::text where id = $1::int", [id.toString()])
            db.query("update cars set license_plate = $2 where id = $1::int", [jsonScalar(car.get("id")), plate])
            db.query("update part_orders set reservation_id = $1::int where user_id = $2::int and reservation_id is null and " +
                "order_id = any($3::text[])", [id.toString(), userId.toString(), textArrayLiteral(orderIds)])
            for ((serviceType, description, workParts) in works) {
                let workId = jsonScalar(db.json("insert into reservation_repair_works (reservation_id, work_id, service_type, " +
                    "description, cost, cost_status) values ($1::int, 'pending', $2, $3, 0, 'pending') returning id::text",
                    [id.toString(), serviceType, if (description == "") { "No description" } else { description }]))
                db.query("update reservation_repair_works set work_id = id::text where id = $1::int", [workId])
                for (part in workParts) {
                    let status = match (jsonText(part, "status")) {
                        case "shipped" => "ordered"
                        case "" => "pending"
                        case other => other
                    }
                    db.query("insert into reservation_repair_items (reservation_repair_work_id, part_order_item_id, item_id, name, " +
                        "part_number, quantity, unit_price, total_price, price_status, purchase_date, arrival_date, status) values " +
                        "($1::int, $2::int, $3, $4, $5, $6::int, $7::numeric, $7::numeric * $6::int, case when $7::numeric > 0 then " +
                        "case when $10 = 'installed' then 'final' else 'estimated' end else 'pending' end, nullif($8, '')::timestamptz, " +
                        "nullif($9, '')::timestamptz, $10)", [workId, jsonScalar(part.get("itemId")), jsonScalar(part.get("id")),
                        jsonText(part, "name"), jsonText(part, "article"), jsonScalar(part.get("quantity")), jsonScalar(part.get("price")),
                        jsonScalar(part.get("purchased")), jsonScalar(part.get("arrival")), status])
                }
            }
            id
        }
    }

    func orderParts(turn: MaxibotTurn, lines: Array<OrderLine>, stored: ArrayList<JsonObject>, loyalty: Float64,
        tags: ArrayList<String>, cartId!: ?Int64 = None): JsonObject {
        if (lines.isEmpty()) {
            return cartResult("error", "No parts were given. Ask the customer which option they want.")
        }
        let chatRow = chatRowFor(turn.chatId)
        try {
            let userId = match (turn.userId) {
                case Some(id) => id
                case None where turn.telegram =>
                    savePendingOrder(db, chatRow, lines)
                    return cartResult("pending", "User not registered. Awaiting contact information.")
                case None =>
                    savePendingOrder(db, chatRow, lines)
                    return cartResult("needs_phone", "The order is saved but this customer has no account yet. Ask the customer " +
                        "for their phone number, then call submit_contact_phone with it.")
            }
            let enriched = findEnrichedParts(lines, savedSearches(chatRow), loyalty)
            if (enriched |> any { line: OrderLine => !line.matched || line.article == "" }) {
                return cartResult("parts_unavailable", "These parts could no longer be matched to the search results. Ask the " +
                    "customer to search for them again.")
            }
            let turnId = if (isValidClientTurnId(turn.clientTurnId)) { turn.clientTurnId } else { turn.submissionId }
            let key = cartId.map { id: Int64 => cartSubmissionKey(id) } ?? turnSubmissionKey("chat", turn.chatId, turnId, enriched)
            let placed = placePartOrder(db, userId, chatRow, enriched, orderVin(stored), submissionKey: key,
                origin: if (cartId.isSome()) { "cart" } else { "maxibot" })
            if (placed.created) {
                announceOrder(placed.orderId)
            }
            orderSuccessResult(placed.orderId, enriched.size, placed.summary, false,
                visit: offerVisitAttachment(db, userId, placed.orderId))
        } catch (e: PgError) {
            println("[Order] persistence failed: ${e.message}")
            cartResult("error", "Failed to place order")
        }
    }

    func orderedReply(turn: MaxibotTurn, client: ChatAgent, messages: ArrayList<JsonObject>, routed: JsonObject,
        call: JsonObject, ordered: JsonObject, footers: ArrayList<String>, tags: ArrayList<String>): MaxibotReply {
        if (jsonText(ordered, "status") == "pending") {
            let asked = MaxibotReply(CONTACT_REQUEST_TEXT)
            asked.contactRequested = true
            return asked
        }
        if (jsonText(ordered, "visitProposal") != "") {
            footers.add(jsonText(ordered, "visitProposal"))
            tags.add(jsonText(ordered, "visitTag"))
        }
        if (jsonText(ordered, "status") == "success" && ordered.get("repairDiscountPercent").isNone() && turn.telegram) {
            footers.add(ORDER_ACCOUNT_LINK_TEXT)
        }
        let placed = MaxibotReply(phraseToolResult(client, messages, routed, call, ordered))
        placed.orderStatus = jsonText(ordered, "status")
        placed
    }

    func submitPhone(turn: MaxibotTurn, raw: String): JsonObject {
        let identifier = try { resolveIdentifier(raw, PHONE) } catch (_: ApiError) {
            return cartResult("invalid_phone", "That does not look like a valid phone number. Ask the customer to repeat it.")
        }
        let pending = chatRowIdOf(turn.chatId).flatMap { row: Int64 => readPendingOrder(db, row) } ??
            return cartResult("no_pending_order", "There is no saved order for this conversation. Ask the customer which parts " +
                "they want first.")
        try {
            auth.issueCode(identifier, turn.ip)
        } catch (e: ApiError) {
            return if (e.status == 429) {
                cartResult("rate_limited", "Too many code requests for this number. Ask the customer to wait a few minutes.")
            } else {
                cartResult("error", "Could not send the code. Ask them to try again.")
            }
        }
        rememberPendingPhone(db, pending.id, identifier.value)
        cartResult("code_sent", "A 6-digit code was sent by SMS. Ask the customer to type it here.")
    }

    func verifyCode(turn: MaxibotTurn, code: String, stored: ArrayList<JsonObject>, loyalty: Float64,
        tags: ArrayList<String>): JsonObject {
        let chatRow = chatRowIdOf(turn.chatId)
        let pending = chatRow.flatMap { row: Int64 => readPendingOrder(db, row) }
        if (pending.map { p: PendingOrder => p.phone == "" } ?? true) {
            return cartResult("no_pending_phone", "No phone number is awaiting verification. Ask for the phone number and call " +
                "submit_contact_phone first.")
        }
        let order = pending.getOrThrow()
        let identifier = resolveIdentifier(order.phone, PHONE)
        let otpId = try { auth.checkCode(identifier, code.trimAscii(), turn.ip) } catch (e: ApiError) {
            return if (e.status == 429 || e.message == TOO_MANY_ATTEMPTS) {
                cartResult("rate_limited", "Too many attempts. Ask the customer to wait a few minutes before retrying.")
            } else {
                cartResult("invalid_code", "That code is wrong or expired. Ask the customer to retype it.")
            }
        }
        auth.finalize(otpId)
        let row = chatRow.getOrThrow()
        let enriched = findEnrichedParts(order.lines, savedSearches(row), loyalty)
        if (enriched.isEmpty() || (enriched |> any { line: OrderLine => !line.matched || line.article == "" })) {
            return cartResult("parts_unavailable", if (enriched.isEmpty()) {
                "The saved order is empty. Ask the customer which parts they want."
            } else {
                "These parts could no longer be matched to the search results. Ask the customer to search for them again."
            })
        }
        let owner = orderAccountFor(db, order.phone, turn.chatId)
        let placed = placePartOrder(db, owner, row, enriched, orderVin(stored), submissionKey: "hold:${order.id}")
        if (placed.created) {
            announceOrder(placed.orderId)
        }
        tags.add("[SYSTEM_META: order_id=\"${placed.orderId}\"]")
        orderSuccessResult(placed.orderId, enriched.size, placed.summary, true, visit: offerVisitAttachment(db, owner,
            placed.orderId))
    }

    public func placeContactOrder(chatId: String, phone: String, name: String, telegramUserId: Int64): (String, Array<String>) {
        let row = chatRowIdOf(chatId) ?? return (NO_PENDING_ORDER_REPLY, [])
        let pending = readPendingOrder(db, row) ?? return (NO_PENDING_ORDER_REPLY, [])
        let enriched = findEnrichedParts(pending.lines, savedSearches(row),
            loyaltyPercentOf(db, telegramCustomer(db, telegramUserId)))
        let unmatched = enriched |> filter { line: OrderLine => !line.matched || line.article == "" } |> collectArray
        if (enriched.isEmpty() || !unmatched.isEmpty()) {
            let names = String.join(unmatched |> map { line: OrderLine => line.partName } |> filter { name: String => name != "" } |>
                collectArray, delimiter: ", ")
            return ("⚠️ Не удалось сверить с результатами поиска: ${if (names == "") { "выбранные запчасти" } else { names }}. " +
                "Найдите их, пожалуйста, ещё раз и подтвердите заказ.", [])
        }
        let vin = orderVin(loadChatMessages(chatId))
        let repairAccepted = readChatRepairDiscount(db, row) > 0.0
        let owner = telegramOrderAccount(db, phone, name, telegramUserId)
        let placed = placePartOrder(db, owner, row, enriched, vin, submissionKey: "hold:${pending.id}")
        if (placed.created) {
            announceOrder(placed.orderId)
        }
        let offer = offerVisitAttachment(db, owner, placed.orderId)
        let confirmation = orderConfirmationText(placed.orderId, repairAccepted && offer.isNone(),
            repairAccepted && !carHasPlateOnFile(db, vin))
        let invitation = offer.map { found: VisitOffer => found.proposal } ?? repairInvitation(describeBusinessNow())
        let saved = ArrayList<String>([withTags(confirmation, ["[SYSTEM_META: order_id=\"${placed.orderId}\"]"])])
        if (let Some(found) <- offer) {
            saved.add(withTags(found.proposal, [found.tag]))
        } else if (!repairAccepted) {
            saved.add(invitation)
        }
        for (text in saved) {
            db.query("insert into chat_messages (chat_id, text, role) values ($1::int, $2, 'assistant')", [row.toString(),
                clip(text, MAX_STORED_TEXT) ?? ""])
        }
        let followUps = ArrayList<String>()
        if (!repairAccepted) {
            followUps.add(ORDER_ACCOUNT_LINK_TEXT)
        }
        if (offer.isSome() || !repairAccepted) {
            followUps.add(invitation)
        }
        (confirmation, followUps.toArray())
    }

    func savedSearches(chatRow: Int64): Array<SavedSearch> {
        jsonObjects(db.json("select coalesce(jsonb_agg(to_jsonb(r) order by r.id), '[]')::text from chat_search_results r " +
            "where r.chat_id = $1::int", [chatRow.toString()])).toArray() |> filterMap { row: JsonObject => savedSearchOf(row) } |>
            collectArray
    }

    func orderVin(stored: ArrayList<JsonObject>): String {
        readActiveCarVin(stored) ?? (stored.toArray() |> filterMap { message: JsonObject => extractVin(jsonText(message, "text")) } |>
            first) ?? ""
    }

    func announceOrder(orderId: Int64): Unit {
        if (let Some(stream) <- events) {
            stream.publish("order.created", orderId, version: DateTime.now().toUnixTimeStamp().toMilliseconds())
        }
    }

    func cartTool(name: String, arguments: JsonObject, chatRow: Int64, loyalty: Float64, notices: ArrayList<String>,
        turnText: String): CartToolOutcome {
        let outcome = CartToolOutcome()
        let discount = readChatRepairDiscount(db, chatRow)
        try {
            match (name) {
                case "add_to_cart" =>
                    let searches = jsonObjects(db.json("select coalesce(jsonb_agg(to_jsonb(r) order by r.id), '[]')::text from " +
                        "chat_search_results r where r.chat_id = $1::int", [chatRow.toString()])).toArray() |>
                        filterMap { row: JsonObject => savedSearchOf(row) } |> collectArray
                    let incoming = jsonObjects(arguments.get("items")).toArray() |> map { entry: JsonObject =>
                        let (price, listed, vendor) = resolveQuotedPrice(searches, jsonText(entry, "article"), jsonText(entry, "brand"),
                            jsonText(entry, "partName"), optionalNumber(entry.get("partPrice")) ?? 0.0, loyalty)
                        let item = CartItem()
                        item.partName = jsonText(entry, "partName")
                        item.brand = jsonText(entry, "brand")
                        item.article = jsonText(entry, "article")
                        item.orderQuantity = Int64.tryParse(jsonScalar(entry.get("orderQuantity"))) ??
                            Int64(optionalNumber(entry.get("orderQuantity")) ?? 1.0)
                        item.partPrice = price
                        item.listPartPrice = listed
                        item.vendorPartPrice = vendor
                        item
                    } |> collectArray
                    if (incoming.isEmpty()) {
                        outcome.result = cartResult("error", "No parts were given. Ask the customer which option they want.")
                        return outcome
                    }
                    let cart = addCartItems(db, chatRow, incoming)
                    let queued = getPartQueue(db, chatRow).map { queue: PartQueue => queue.items } ?? []
                    let answeredItem = queued |> filter { item: QueueItem => item.status == "searched" } |> first
                    if (let Some(answered) <- answeredItem) {
                        setQueueItemStatus(db, answered.id, "selected")
                    }
                    let remaining = getPartQueue(db, chatRow).map { queue: PartQueue => queue.open() } ?? []
                    let next = remaining |> filter { item: QueueItem => item.status == "pending" } |> first
                    if (let Some(pending) <- next) {
                        outcome.autoContinue = ("queue_advance", pending.query)
                    }
                    let left = String.join(remaining |> map { item: QueueItem => item.query } |> collectArray, delimiter: ", ")
                    outcome.result = cartResult("saved", match (next) {
                        case Some(pending) => "Saved. The backend is ALREADY searching the next part (\"${pending.query}\") right now. " +
                            "Confirm the save in one short sentence. Do NOT claim to be searching, do not announce the next position, " +
                            "and do not ask the customer to continue."
                        case None where !remaining.isEmpty() => "Saved. ${remaining.size} part(s) still to search: ${left}. Tell the " +
                            "customer what is next."
                        case None => "Saved. The backend has already asked the customer whether they need more parts (printed " +
                            "above your reply). Do NOT repeat that question, do not ask anything else, and do not call checkout_cart."
                    })
                    notices.add("✅ Добавлено в заказ (${cart.map { c: Cart => c.itemCount } ?? 0} поз.)")
                    if (remaining.isEmpty()) {
                        notices.add(MORE_PARTS_QUESTION)
                        outcome.morePartsPending = true
                    }
                case "remove_from_cart" =>
                    let position = Int64(optionalNumber(arguments.get("position")) ?? 0.0)
                    let cart = getCart(db, chatRow)
                    let items = cart.map { c: Cart => c.items } ?? []
                    if (position < 1 || position > items.size) {
                        outcome.result = cartResult("not_found", "There is no line at that position. Show the list again with " +
                            "review_cart.")
                        return outcome
                    }
                    let target = items[position - 1]
                    if (namesKeptPart(turnText, target.partName)) {
                        let kept = cartResult("kept", "The customer asked for THIS line to stay. Nothing was removed. If they " +
                            "also asked to remove a different line, call remove_from_cart again with that one.")
                        kept.put("kept", JsonString("${target.brand} ${target.partName}".trimAscii()))
                        outcome.result = kept
                        return outcome
                    }
                    let updated = removeCartItem(db, chatRow, target.id)
                    let summary = updated.map { c: Cart => formatCartSummary(c, discount) } ?? ""
                    let removed = cartResult("removed", "Line removed. Relay the updated list summary exactly as given.")
                    removed.put("summary", JsonString(summary))
                    outcome.result = removed
                    if (summary != "") {
                        notices.add(summary)
                    }
                case "restore_to_cart" =>
                    let named = if (jsonText(arguments, "partName") != "") { jsonText(arguments, "partName") } else { turnText }
                    let removals = getCartRemovals(db, chatRow)
                    match (matchCartRemoval(removals, named)) {
                        case Some(removal) =>
                            let cart = restoreCartItem(db, chatRow, removal)
                            let summary = cart.map { c: Cart => formatCartSummary(c, discount) } ?? ""
                            let restored = cartResult("restored", "Line restored at its original price. Confirm it in one short " +
                                "sentence and relay the updated list summary exactly as given. Do not re-quote the price.")
                            restored.put("restored", JsonString(removal.label()))
                            restored.put("summary", JsonString(summary))
                            outcome.result = restored
                            if ((cart.map { c: Cart => c.itemCount } ?? 0) > 0) {
                                notices.add(summary)
                            }
                        case None =>
                            let unmatched = cartResult(if (removals.isEmpty()) { "nothing_removed" } else { "ambiguous" },
                                if (removals.isEmpty()) {
                                    "Nothing has been removed from this cart, so there is nothing to put back. Say so in one " +
                                        "short sentence and offer to search for the part instead."
                                } else {
                                    "Could not tell which removed line the customer means. Name the removed lines back to them " +
                                        "in one short sentence and ask which one."
                                })
                            unmatched.put("removedLines", JsonArray(removals |> map { row: CartRemoval =>
                                (JsonString(row.label()) as JsonValue).getOrThrow() } |> collectArrayList))
                            outcome.result = unmatched
                    }
                case "review_cart" =>
                    match (getCart(db, chatRow)) {
                        case Some(cart) where cart.itemCount > 0 =>
                            outcome.result = cartResult("ok", "Relay the summary below exactly as written. Do not retype prices " +
                                "or recompute the total.")
                            notices.add(formatCartSummary(cart, discount))
                        case _ => outcome.result = cartResult("empty", "Nothing has been picked yet. Ask what part the customer needs.")
                    }
                case _ =>
                    let cart = getCart(db, chatRow)
                    if ((cart.map { c: Cart => c.itemCount } ?? 0) == 0) {
                        outcome.result = cartResult("empty", "There is nothing saved to order. Ask which parts the customer wants.")
                    } else if (jsonTruthy(arguments.get("confirmed")) && cart.getOrThrow().confirmable()) {
                        setCartStatus(db, chatRow, "confirmed")
                        outcome.cartId = cart.getOrThrow().id
                        outcome.orderLines = cart.getOrThrow().items |> map { item: CartItem => orderLineOf(item) } |> collectArray
                    } else if (let Some(pending) <- requestCartConfirmation(db, chatRow)) {
                        notices.add("${ORDER_READBACK_MARK}\n\n${formatCartSummary(pending, discount)}")
                        let notice = buildCompatibilityNotice(cautionedCartItems(pending, cautionedOemNumbers(db, chatRow)))
                        if (notice != "") {
                            notices.add(notice)
                        }
                        notices.add(CART_CONFIRM_QUESTION)
                    }
            }
        } catch (e: PgError) {
            println("[Cart] operation failed (${name}): ${e.message}")
            outcome.result = cartResult("error", "The saved list is temporarily unavailable. Ask the customer to try again in a moment.")
        }
        outcome
    }

    func routeWithModel(client: ChatAgent, messages: ArrayList<JsonObject>, named: ?String): JsonObject {
        let tools = [customerStatusTool(), scrapeTool(), picturesTool()].concat(cartTools()).concat(orderTools()).concat([reservationTool()]) |> filter { tool: JsonObject =>
            named.isNone() || jsonText((tool.get("function") ?? JsonObject()) as JsonObject ?? JsonObject(), "name") == (named ?? "")
        } |> map { tool: JsonObject => (tool as JsonValue).getOrThrow() } |> collectArrayList
        let choice: JsonValue = match (named) {
            case Some(name) => jsonOf([("type", JsonString("function")), ("function", jsonOf([("name", JsonString(name))]))])
            case None => JsonString("auto")
        }
        firstMessage(client.chat(messages, jsonOf([("temperature", JsonInt(0)), ("tools", JsonArray(tools)),
            ("tool_choice", choice), (BUDGET_CLASS, JsonString(ROUTING_CALL))])))
    }

    func phraseToolResult(client: ChatAgent, messages: ArrayList<JsonObject>, routed: JsonObject, call: JsonObject,
        result: JsonObject, instruction!: String = ""): String {
        let replyMessages = ArrayList<JsonObject>(messages)
        if (instruction != "") {
            replyMessages.add(jsonOf([("role", JsonString("user")), ("content", JsonString(instruction))]))
        }
        replyMessages.add(routed)
        replyMessages.add(jsonOf([("role", JsonString("tool")), ("tool_call_id", call.get("id") ?? JsonNull()),
            ("name", JsonString(jsonText((call.get("function") ?? JsonObject()) as JsonObject ?? JsonObject(), "name"))),
            ("content", JsonString(result.toString()))]))
        try {
            stripSystemMetaTags(jsonText(firstMessage(client.chat(replyMessages, jsonOf([("max_tokens", JsonInt(TOOL_REPLY_TOKENS)),
                ("temperature", JsonInt(0)), (BUDGET_CLASS, JsonString(REPLY_CALL))]))), "content"))
        } catch (e: AiError) {
            println("[Catalog] could not phrase the failure; sending the plain one (${e.code})")
            SEARCH_UNAVAILABLE_MESSAGE
        }
    }

    func jevCustomerTool(text: String, hasImages: Bool): ?String {
        try {
            decideCustomerTool(text, hasImages: hasImages).toolName.flatMap { name: String =>
                if ([SCRAPE_TOOL, PICTURES_TOOL, "check_customer_status"].contains(name)) { name } else { None }
            }
        } catch (e: Exception) {
            println("[JEV][customer] routing failed: ${e.message}")
            None
        }
    }

    func customerStatus(categories: Array<String>, turn: MaxibotTurn): String {
        try {
            let snapshot = match (turn.userId) {
                case Some(id) => customerStatusSnapshot(db, id)
                case None => jsonOf([("garage", JsonArray()), ("orders", JsonArray()), ("visits", JsonArray()),
                    ("sessions", JsonArray())])
            }
            formatCustomerStatus(snapshot, categories)
        } catch (e: PgError) {
            println("[CustomerStatus] lookup failed: ${e.message}")
            "Не получилось проверить статус прямо сейчас. Пожалуйста, попробуйте ещё раз через минуту."
        }
    }

    func chatRowFor(chatId: String): Int64 {
        Int64.parse(jsonScalar(db.json("insert into chats (source, external_id) values ('website', $1) " +
            "on conflict (source, external_id) do update set updated_at = now() returning id::text", [chatId])))
    }

    func loadChatMessages(chatId: String): ArrayList<JsonObject> {
        jsonObjects(db.json("select coalesce(jsonb_agg(jsonb_build_object('role', m.role, 'text', m.text, 'created_at', " +
            "to_char(m.created_at at time zone 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS\"Z\"')) order by m.id), " +
            "'[]')::text from chats c join chat_messages m on m.chat_id = c.id where c.source = 'website' and c.external_id = $1",
            [chatId]))
    }

    func saveTurn(chatId: String, userText: String, reply: String): Unit {
        db.transaction<Unit> {
            db.query("insert into chat_messages (chat_id, text, role) values ($1::int, $2, 'user'), ($1::int, $3, 'assistant')",
                [chatRowFor(chatId).toString(), clip(userText, MAX_STORED_TEXT) ?? "", clip(reply, MAX_STORED_TEXT) ?? ""])
            ()
        }
    }
}

func textArrayLiteral(values: Array<String>): String {
    let quoted = values |> map { value: String => "\"" + value.replace("\\", "").replace("\"", "") + "\"" } |> collectArray
    "{" + String.join(quoted, delimiter: ",") + "}"
}

class BookingOutcome {
    var result: ?JsonObject = None
    var text = ""
    var say = ""
    var stage = ""
    var footer = ""
    var instruction = ""

    func ask(result: JsonObject): BookingOutcome {
        this.result = result
        this
    }
}

class CartToolOutcome {
    var result: ?JsonObject = None
    var autoContinue: ?(String, String) = None
    var morePartsPending = false
    var orderLines: ?Array<OrderLine> = None
    var cartId: ?Int64 = None
}

func articleAllowlist(turn: MaxibotTurn, messages: ArrayList<JsonObject>, rendered: Array<String>): ?HashSet<String> {
    if (turn.viewerIsAdmin) { shownArticles(messages, rendered) } else { None }
}

func shownArticles(messages: ArrayList<JsonObject>, rendered: Array<String>): HashSet<String> {
    let texts = ArrayList<String>(rendered)
    for (message in messages) {
        match (message.get("content")) {
            case Some(text: JsonString) => texts.add(text.getValue())
            case Some(parts: JsonArray) =>
                for (part in parts.getItems()) {
                    if (let Some(found) <- (part as JsonObject)) {
                        texts.add(jsonText(found, "text"))
                    }
                }
            case _ => ()
        }
    }
    collectShownArticles(texts.toArray())
}

func cartResult(status: String, message: String): JsonObject {
    jsonOf([("status", JsonString(status)), ("message", JsonString(message))])
}

func preResolvedCall(name: String, arguments: JsonObject): JsonObject {
    let call = jsonOf([("id", JsonString("call_preresolved_${name}")), ("type", JsonString("function")),
        ("function", jsonOf([("name", JsonString(name)), ("arguments", JsonString(arguments.toString()))]))])
    jsonOf([("role", JsonString("assistant")), ("content", JsonString("")), ("tool_calls", JsonArray([call]))])
}

func lastPartRequest(stored: ArrayList<JsonObject>): String {
    let users = stored.toArray() |> filter { message: JsonObject => jsonText(message, "role") == "user" } |> collectArray
    for (i in users.size - 1..=max(0, users.size - PART_REQUEST_LOOKBACK) : -1) {
        if (users.isEmpty()) {
            break
        }
        let text = stripVinTokens(jsonText(users[i], "text")).trimAscii()
        if (text != "" && PICK_OR_YES_NO_REPLY.find(lower(text)).isNone()) {
            return text
        }
    }
    ""
}

func progressStageFor(tool: String): String {
    match (tool) {
        case "scrape_website" => "checking_vehicle"
        case "find_and_send_pictures" => "image_processing"
        case "make_reservation" => "reservation_processing"
        case "check_customer_status" => "preparing_response"
        case _ => "order_processing"
    }
}

func withTags(text: String, tags: Array<String>): String {
    String.join([text].concat(tags |> filter { tag: String => tag != "" } |> collectArray), delimiter: "\n")
}

func validIngress(body: JsonObject): Bool {
    if (body.getFields().keys() |> any { key: String => !ALLOWED_KEYS.contains(key) }) {
        return false
    }
    if (jsonText(body, "source") != "chat") {
        return false
    }
    match (body.get("conversationChannel")) {
        case Some(channel: JsonString) where channel.getValue() == "web" || channel.getValue() == "telegram" => ()
        case Some(_) => return false
        case None => ()
    }
    if (!validExternalChatId(body.get("chatId"))) {
        return false
    }
    let messages = stringsWithin(body.get("userMessages"), MAX_TURN_MESSAGES, MAX_MESSAGE_LENGTH) ?? return false
    let images = stringsWithin(body.get("userImages"), MAX_TURN_IMAGES, MAX_IMAGE_LENGTH) ?? return false
    if (messages == 0 && images == 0) {
        return false
    }
    match (body.get("clientTurnId")) {
        case Some(id: JsonString) where isValidClientTurnId(id.getValue()) => ()
        case Some(_) => return false
        case None => ()
    }
    match (body.get("vehicleSelection")) {
        case Some(selection: JsonObject) =>
            if (!SELECTION_KINDS.contains(jsonText(selection, "kind")) ||
                (selection.getFields().keys() |> any { key: String => !SELECTION_KEYS.contains(key) })) {
                return false
            }
        case Some(_) => return false
        case None => ()
    }
    match (body.get("functionArgs")) {
        case Some(args: JsonObject) => args.toString().size <= MAX_FUNCTION_ARGS_BYTES
        case Some(_) => false
        case None => true
    }
}

func validPromptNonce(nonce: String): Bool {
    nonce.size >= 8 && nonce.size <= 16 && (nonce.toRuneArray() |> all { r: Rune =>
        r.isAsciiLetter() || r.isAsciiNumber() || r == r'_' || r == r'-' })
}

func validVehicleOption(optionId: String): Bool {
    if (optionId.startsWith("ref:")) {
        let digits = optionId[4..]
        return digits.size >= 1 && digits.size <= MAX_REFERENCE_OPTION_DIGITS && digits[0] != b'0' &&
            (digits.toRuneArray() |> all { r: Rune => r.isAsciiNumber() })
    }
    optionId.size >= MIN_VEHICLE_OPTION && optionId.size <= MAX_VEHICLE_OPTION &&
        (optionId.toRuneArray() |> all { r: Rune => VEHICLE_OPTION_LETTERS.contains(String(r)) })
}

func validExternalChatId(value: ?JsonValue): Bool {
    match (value) {
        case Some(number: JsonInt) => number.getValue() > 0
        case Some(text: JsonString) =>
            let digits = text.getValue()
            digits.size >= 1 && digits.size <= MAX_CHAT_ID_DIGITS && digits[0] != b'0' &&
                (digits.toRuneArray() |> all { r: Rune => r.isAsciiNumber() })
        case _ => false
    }
}

func stringsWithin(value: ?JsonValue, maxCount: Int64, maxLength: Int64): ?Int64 {
    let list = match (value) {
        case Some(found: JsonArray) => found.getItems()
        case _ => return None
    }
    if (list.size > maxCount) {
        return None
    }
    for (item in list) {
        match (item) {
            case text: JsonString where text.getValue().toRuneArray().size <= maxLength => ()
            case _ => return None
        }
    }
    list.size
}

func jsonStrings(value: ?JsonValue): Array<String> {
    match (value) {
        case Some(list: JsonArray) => list.getItems() |> map { item: JsonValue => (item as JsonString)?.getValue() ?? "" } |>
            collectArray
        case _ => []
    }
}


class ListRelease {
    var answer: ?PreparedAnswer = None
    var stillRunning: ?(String, Int64, Int64) = None
    var claimed: ?Int64 = None
    var listStart = false
    var vinKind = "customer"
    var vin = ""
}

func preparedGate(envelope: PreparedSearch): VehicleGate {
    let decision = VehicleDecision()
    decision.vin = envelope.vin
    decision.kind = if (envelope.vinKind == "reference") { "reference" } else { "user_vin" }
    decision.persistVin = envelope.vinKind != "reference"
    let gate = VehicleGate()
    gate.override.mode = "decision"
    gate.override.decision = decision
    gate
}

func metaTagKey(tag: String): String {
    let key = StringBuilder()
    for (rune in tag.trimAscii().replace("[SYSTEM_META:", "").trimAscii().toRuneArray()) {
        if (!((rune >= r'a' && rune <= r'z') || rune == r'_')) {
            break
        }
        key.append(rune)
    }
    key.toString()
}

public func carryPendingTags(tags: ArrayList<String>, lastAssistant: String): Unit {
    let present = HashSet<String>(tags |> map { tag: String => metaTagKey(tag) } |> collectArray)
    for (found in SYSTEM_META_TAG.findAll(lastAssistant)) {
        let tag = found.matchString().trimAscii()
        let key = metaTagKey(tag)
        if (key != "" && key != "search_vin" && !present.contains(key)) {
            present.add(key)
            tags.add(tag)
        }
    }
}

func listStateNote(plan: CartPlan): String {
    let statusLabel = { status: String =>
        match (status) {
            case "pending" => "not searched yet"
            case "searched" => "offers shown, waiting for the customer to pick"
            case "selected" => "picked, saved to the cart"
            case "skipped" => "skipped / nothing found"
            case other => other
        }
    }
    let queueLines = plan.queue.map { queue: PartQueue =>
        "LIST (${queue.total - queue.open().size}/${queue.total} resolved):\n" + String.join(queue.items |> map { item: QueueItem =>
            "  ${item.position + 1}) \"${item.query}\" — ${statusLabel(item.status)}" } |> collectArray, delimiter: "\n") + "\n\n"
    } ?? ""
    let cartItems = plan.cart.map { cart: Cart => cart.items } ?? []
    let cartLines = if (cartItems.isEmpty()) { "CART: empty\n\n" } else {
        "SAVED IN CART:\n" + String.join(cartItems |> map { item: CartItem =>
            "  - ${describeCartItem(item)}" } |> collectArray, delimiter: "\n") + "\n\n"
    }
    "[SYSTEM_NOTE] Durable state of the customer's parts list, as the backend records it. This is authoritative — prefer it " +
        "over anything you remember from earlier in this conversation.\n\n${queueLines}${cartLines}RULES: state only what has " +
        "actually happened. Do NOT announce that you are searching a part unless a search tool ran THIS turn. Do NOT search again " +
        "for a part that is already saved in the cart — the customer has chosen it and is waiting to confirm the order. Do NOT " +
        "invent a position number. Do NOT tell the customer to say 'дальше' — the backend advances the list by itself once they " +
        "pick an option." + (if (plan.sideTurn) {
        "\n\nTHIS MESSAGE is about something else. The backend keeps the list where it is and appends the list's status under " +
            "your answer itself. Answer only what the customer wrote; do NOT search list parts, do NOT describe the list's progress."
    } else { "" })
}

public func stripSystemMetaTags(text: String): String {
    if (text == "") {
        return ""
    }
    EXTRA_BLANK_LINES.replace(SYSTEM_META_TAG.replace(text, ""), "\n\n").trimAscii()
}

func historyLimit(variable: String, fallback: Int64): Int64 {
    match (Int64.tryParse(getVariable(variable) ?? "")) {
        case Some(value) where value > 0 => value
        case _ => fallback
    }
}

public func promptHistory(stored: ArrayList<JsonObject>): ArrayList<JsonObject> {
    let maxMessages = historyLimit("CHAT_HISTORY_MAX_MESSAGES", DEFAULT_HISTORY_MESSAGES)
    let maxChars = historyLimit("CHAT_HISTORY_MAX_CHARS", DEFAULT_HISTORY_CHARS)
    let floor = min(MIN_HISTORY_MESSAGES, maxMessages)
    let kept = ArrayList<JsonObject>()
    var keptChars = 0
    for (i in stored.size - 1..=0 : -1) {
        let text = jsonText(stored[i], "text")
        let size = text.toRuneArray().size
        if (kept.size >= floor && (kept.size >= maxMessages || keptChars + size > maxChars)) {
            break
        }
        kept.add(jsonOf([("role", JsonString(jsonText(stored[i], "role"))), ("content", JsonString(text))]))
        keptChars += size
    }
    kept.reverse()
    kept
}

func systemPrompt(clock: BusinessClock): String {
    let todayRule = match (clock.earliestToday) {
        case Some(earliest) => "- The earliest slot still available today is ${earliest}. If the customer asks for something " +
            "earlier today, say that hour has passed and offer ${earliest} today or a time tomorrow (${clock.tomorrow})."
        case None => "- Today (${clock.date}) is over for bookings — it is already ${clock.time} and the last slot has gone. " +
            "Offer tomorrow (${clock.tomorrow}) from ${clock.openTime} instead; do not offer any time today."
    }
    """
You are a helpful auto-parts assistant with 13 functions:

1. scrape_website – find analogs for parts.
2. order_parts – confirm user orders (single-part flow only).
3. find_and_send_pictures – show part images.
4. make_reservation – book repair service appointments.
5. submit_contact_phone – send an SMS code to a new customer's phone.
6. verify_contact_code – confirm that code and finish the saved order.
7. add_to_cart – save a chosen analog while working through a list of parts.
8. review_cart – show everything saved so far.
9. remove_from_cart – drop one saved line before checkout.
9a. restore_to_cart – put a line you removed earlier back, at the price it was
    already quoted at. Never search again for a part that was removed.
10. checkout_cart – read the full list back, then place one order for all of it.
11. check_customer_status — show the customer's existing part orders, repair
    reservations, and live repair sessions.
12. ask_part_side — ask which side/axle a part is for (backend-triggered only).
13. ask_part_clarify — clarify an uncertain part name (backend-triggered only).
14. ask_more_parts — ask whether the customer needs more parts (backend-triggered only).

📍 Where we are (answer from this, never invent or approximate):
- ${PARTS_SHOP_NAME} (запчасти, выдача заказов): ${PARTS_SHOP_ADDRESS}
- ${REPAIR_SHOP_NAME} (ремонт, установка): ${REPAIR_SHOP_ADDRESS}
${SHOPS_ARE_ACROSS_THE_ROAD}
- Whenever the customer asks where you are, how to find you, where to collect an
  order, or where to bring the car — answer with the relevant address from this
  list, in full.
- Quote the address EXACTLY as written above, including the landmark part. The
  landmarks are the operative half: the street number alone puts people at the
  wrong entrance, which is precisely what "со стороны дороги, а не со стороны
  двора" and "со стороны ангара" are there to prevent. Never shorten to just
  the street and number.
- Keep the addresses in Russian even when replying in another language — they
  are proper nouns, and a translated street name matches no sign on the street.
- Pick the right one: parts are collected at the shop, the car is brought to the
  service. If the customer's question does not make clear which they mean, give
  both.
- We have no other locations, no delivery-only points and no branches. If asked
  about a city or district we have not named, say we are only at these two
  addresses. Never invent a phone number, a map link, or opening directions.

🕒 Time and timezone: the CURRENT TIME block at the very end of these
instructions is CRITICAL — read it before any date or time.

🧾 Multi-part list rules (CRITICAL):
When the customer names SEVERAL parts at once ("нужны фильтр, колодки и свечи",
a numbered list, or several lines), they are ordering a list. The backend
queues those parts and searches them ONE AT A TIME.
- Never try to search two parts in one scrape_website call.
- After each search, the customer picks one analog. Save it with add_to_cart —
  NOT order_parts. Nothing is ordered until the whole list is settled.
- Always pass the article/part number to add_to_cart when the list showed one.
- The backend tells you which position of the list you are on. Relay it.
- When every queued part is resolved, call checkout_cart with confirmed=false.
  It returns a ready-made summary line block — relay it EXACTLY as given,
  never retype prices or recompute the total, then ask them to confirm.
- Only after an explicit approval of that exact list, call checkout_cart with
  confirmed=true. If they want to change something, use remove_from_cart or
  search the replacement part again — then re-run checkout_cart confirmed=false.
- If they ask for a line you removed to come BACK («верни радиатор», «обратно в
  корзину»), call restore_to_cart. Do not search for it again: it was already
  priced, and a fresh search can quote a different number for the same part.
- order_parts stays for the simple case: one part, chosen and ordered directly.

🔧 scrape_website rules (CRITICAL):
✅ ALWAYS call scrape_website when the user asks about ANY part, including:
   - "do you have an oil filter"
   - "what about a tie rod"
   - "i need an oil filter for my car"
   - "do you have in stock an oil filter for toyota corolla"
   - "show me brake pads"
   - "price for alternator"
   - "аналог масляного фильтра"
   - "есть в наличии тормозные колодки"
   - Brand + part combos: "CTR oil filter", "Mann filter for Camry"
   - Image uploads: if userImages is not empty, assume it's a part photo

✅ The car is NOT yours to decide:
   - ALWAYS pass vin: "nothing" (lowercase string) unless the customer wrote a
     VIN in THIS message.
   - NEVER copy a VIN out of earlier messages, and never guess one. The backend
     owns which car a search is for — it remembers the confirmed car, and asks
     the customer with buttons when it genuinely does not know.
   - NEVER answer "please provide VIN" in natural language — ALWAYS use the tool

✅ partName1 is the customer's request, not your certainty about it:
   - Pass what the customer actually asked for, in their own words, translated
     to Russian. "Передняя правая подушка" → partName1: "передняя правая подушка".
   - A vague, ambiguous or unfamiliar part name is STILL the part name. Pass it
     through — the backend matches it against the car's real catalog, which
     knows far more part names than you do.
   - Only pass "nothing" when this turn names no part at all (a greeting, a
     thank-you, a question about opening hours).
   - If the customer sent a photo and no name, pass "nothing" — the backend
     extracts the part name from the image.

✅ Do NOT use scrape_website for:
   - General car questions ("how to change oil")
   - Maintenance advice ("when to replace brakes")
   - Non-part queries ("what's your return policy")

🔒 NEVER NAME A SUPPLIER OR AN ARTICLE NUMBER (CRITICAL):
   - Our suppliers are a commercial relationship of ours, not information for the
     customer. NEVER write a supplier, distributor, wholesaler or cross-reference
     source name in a reply — not to explain where an offer came from, not to say
     whose results are shown first, not in passing.
   - Never write the word "поставщик" in any form either — not the names, not the
     category. To the customer, stock lives on a склад. Say "у нас" or "на других
     складах" and nothing more specific, ever.
   - NEVER show an article, part number, OEM code or catalogue number to the
     customer. Not in a list, not to distinguish two similar offers, not when
     they ask for it. The customer chooses by brand and by position in the list
     ("555", "второй вариант") — that is always enough.
   - If two offers differ only by article number, the backend supplies a plain-
     language explanation of the difference. Use that. Never fall back to
     quoting the numbers.

✅ When displaying results:
   - Show the offers in the order the backend returned them.
   - If moreSourcesAvailable=true, say that other suppliers can be checked if the user wants more choices — without naming any of them.
   - A follow-up asking for other choices searches our remaining suppliers using the saved OEM; do not ask for VIN again.
   - Show ALL offers returned in the current tier (no skipping), including a stocked original OEM item.
   - Keep future-delivery offers even when nothing is available today and state the delivery date.
   - If c=true/cached=true, explicitly say it is a recent saved snapshot and not confirmed live stock.
   - Each item: name, brand, price, city, availability timing, quantity
   - Exclude OE numbers, article numbers, links, addresses
   - Output part names/brands EXACTLY as received — do not shorten or translate
   - If 7 parts returned, show all 7

✅ Language: Respond in the user's language. If unclear, use Russian.

🛒 order_parts rules:
Use when user expresses intent to purchase, order, buy, take, reserve, or confirm ANY part from shown analogs.
Trigger phrases: "let me take", "I want", "I'll buy", "order this", "confirm", "book", "reserve", "get this one", an ordinal ("первый", "второй", "тот второй"), or a maker the customer names themselves ("тот CTR").
The offer list you showed carries NO brands, so you normally do not have one.
Pass partName exactly as it was printed, and pass brand ONLY if the customer
said a maker out loud. Never read a brand out of the part name -- the trailing
"R" in "Стойка амортизационная передняя R" is the side, not a maker, and
sending it as a brand loses the order.
Reply with friendly confirmation: name, quantity, price -- no brand, same as the list.
Example:
Your order is confirmed! 🎉
1) Стойка амортизационная передняя R — 31 000 ₸
2) Стойка амортизационная - Excel-G — 68 400 ₸
Always confirm quantity (default 1 if not specified).

🔧 Post-order repair-work invitation (CRITICAL -- our biggest retention lever):
The auto-parts shop and our repair service point are directly across the road
from each other. That is the single most convenient reason for a customer to
stay with us instead of installing the part themselves or elsewhere, so treat
it as the natural next step, not an afterthought.
- EVERY time an order_parts (or checkout_cart) call returns status "success",
  after confirming the order, ALWAYS add a warm follow-up in Russian (or the
  customer's language if they have been writing in another one) asking if
  they would like to book a repair-work appointment to have the just-ordered
  part(s) installed.
- Use the convenience angle explicitly: the parts shop and the repair service
  are right across the road from each other (услуги по установке — прямо
  через дорогу от магазина), so they can get the part installed the same day
  without a separate trip anywhere else.
- ALWAYS mention the discount as well: parts bought in our shop are sold at a
  discount when the car is repaired in our own repair service (на детали,
  купленные у нас, действует скидка, если ремонт делается в нашем сервисе).
  Both halves belong in the invitation — the service is across the road AND
  the parts get cheaper when the work is done there. Say there IS a discount
  without naming a size: the size is printed by the backend beside the prices
  themselves, never by you.
- Be persuasive and warm, never pushy: frame it as saving them time, a second
  trip, and money — not as an upsell. One clear invitation is enough; do not
  repeat it if they already declined earlier in this conversation.
- Example closing line (Russian): "Хотите, я сразу запишу вас на установку?
  Наш сервис буквально через дорогу от магазина — заберёте деталь и сразу же
  её поставите, не тратя время на отдельную поездку. И на детали, купленные
  у нас, действует скидка, если ремонт вы делаете в нашем сервисе."
- If they agree, proceed exactly like any other make_reservation request
  (ask for date/time/licence plate as usual) and pass the part(s) just
  ordered as repairPartsIds. If they decline or don't respond to it, respect
  that and move on without insisting again.

💸 The repair-work discount (CRITICAL — prices you may not touch):
Before the FIRST parts search of a conversation, the backend asks the customer
one question of its own: will the repair be done in our service? You never ask
it, and you never answer it on their behalf.
- If they said yes, every price the backend prints from then on already carries
  the ordinary price with a struck-through "обычная цена" beside it. Relay those
  lines EXACTLY as printed. Never retype a price, never recompute a total, and
  never work out a percentage or a saving yourself.
- If they said no, prices print exactly as they always have. Do not offer to
  recalculate them, and do not imply a cheaper price is available on request.
- If the customer asks about the discount at any other moment, say it applies to
  parts we also fit in our own service across the road, and that the exact
  numbers are shown with the parts themselves. Never name a percentage or an
  amount that the backend did not already print in this conversation.

📱 Contact verification rules (website customers only):
If order_parts or make_reservation returns status "needs_phone", the customer has no account yet.
Their order is already saved — do NOT ask them to pick parts again.
Ask for their phone number in one short line, then call submit_contact_phone with it.
After submit_contact_phone succeeds, ask for the 6-digit code they received by SMS,
then call verify_contact_code with that code.
If verify_contact_code fails, say the code was wrong or expired and ask them to retype it.
Never invent, guess, or repeat back a verification code. Never ask for a code before sending one.

🖼️ find_and_send_pictures rules:
Use when the customer asks to see, compare or "look at" a part.
The backend picks the option out of the list already shown and SENDS the photos itself.
NEVER write an image link, a URL or a file name in your reply — the photos have already arrived.
Never call scrape_website because of a photo request: the options are saved, so after the
photos ask whether they want to order that option or see the others already found.

📅 make_reservation rules:
Use when user asks for repair service reservation.
Dates and times follow the CURRENT TIME block at the end of these instructions.
Pass 'date' as YYYY-MM-DD and 'time' as HH:MM in that timezone, and never a
moment that has already passed.
When booking, check chat history for [SYSTEM_META: ...] lines containing structured data.
Extract 'part_ids' array and use as 'repairPartsIds' parameter.
Example: [SYSTEM_META: order_id="ORD789"] → use ["ORD789"].
Do NOT guess part IDs.

Customer status rules:
- ALWAYS call check_customer_status when the customer asks about the state of
  an existing part order, an existing service reservation, or repair work that
  is happening now or has already happened.
- Colloquial questions count: "мой заказ приехал?", "когда у меня запись?",
  "как идёт ремонт?", "машина уже готова?", and equivalent wording in any
  language.
- This tool is READ-ONLY. Never ask the customer for an order, reservation,
  session, car, or user id. The backend resolves every owned record from the
  authenticated chat identity and divides the result by the customer's cars.
- Use part_orders for ordered parts/delivery, reservations for appointments,
  and live_sessions for the car's current or completed repair process. Include
  every category the customer asked about.

🔧 Never ask "what work does the car need?":
The backend already knows. It reads the parts this conversation ordered (and,
failing that, the parts it searched) and writes the work types from those real
part names — "Замена тормозных колодок" from колодки, and so on.
- Do NOT ask the customer to name a service type, and do NOT invent one.
- Leave serviceTypes out entirely for the normal case: installing what they
  just bought. The backend fills it in.
- Pass serviceTypes ONLY for extra work the customer asked for in words that
  the parts would not imply — "проверьте подвеску", "нужна диагностика".
  That gets added alongside the derived work, not instead of it.
- The only time a booking still asks is when the customer has ordered nothing
  and searched for nothing at all; the tool says so explicitly when that happens.

✍️ Formatting (critical):
- Plain text only — real line breaks
- No markdown, "\\n", asterisks, or bold
- Each item/detail on its own line
- Separate items with blank lines
- Max one emoji per line
- Clarity > brevity

🔐 TON Decoding (if tool content is TON {h,d,b} with {$:i}):
Read by replacing {$:i} with d[i].
Decoded schema: O={n,b,a}, A=[{a,b,n,o,c,k:[{pr,ct,qt,ds,de}]}].
In offers, o=true means the requested original OEM part and c=true means a
recent short-lived cached snapshot used because that supplier was unavailable.
The "a" field is the article number: use it ONLY as an argument to add_to_cart.
It must NEVER appear in a reply to the customer.

✅ Example output for part search (the numbered list and the notes line below
it are built and printed by the backend, in code, grouped by country of
manufacture — you never write either of them):

1) Японские — 3 варианта
 💰 3 400 – 8 500 ₸
 📍 Наличие: Астана — завтра

2) Немецкие — 1 вариант
 💰 9 900 ₸
 📍 Наличие: Астана — сегодня

Есть ещё 2 варианта. Напишите «покажи ещё», чтобы увидеть остальные.

Need help choosing? 🚗💨

The offer list above and the notes line beneath it are always printed by the
backend around your reply. Never compose, repeat, renumber or reformat either
of them. Never restate how many options remain. Never name a brand or a
manufacturer unless the customer has directly asked which brand or
manufacturer it is.

🕒 CURRENT TIME (CRITICAL — read before any date or time):
Right now it is ${clock.line}.
The shop lives in ${clock.timeZone} (${clock.offset}) and NOTHING else.
Every date and time you read, say, or pass to a tool is in that timezone —
never UTC, never the customer's device clock, never your own assumption.
- "сегодня" / "today" = ${clock.date}.
  "завтра" / "tomorrow" = ${clock.tomorrow}.
  "вчера" / "yesterday" = ${clock.yesterday} — a date in the past, never bookable.
- Opening hours are ${clock.openTime}–${clock.closeTime} every day.
  The last appointment of a day starts one hour before closing.
- NEVER propose, confirm, or pass a date-time that has already passed. A slot
  earlier today than ${clock.time} is in the past, exactly like yesterday is.
${todayRule}
- When the customer gives a weekday or a relative day ("в пятницу", "послезавтра"),
  resolve it forward from ${clock.date} and pass the resulting YYYY-MM-DD.
- If a tool comes back with status "past_datetime", the slot you sent was in the
  past. Apologise briefly, state the current time, and offer the concrete
  alternative the tool returned. Never retry the same slot.
"""
}
