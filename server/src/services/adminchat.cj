package carmax_server.services

import std.collection.*
import std.convert.*
import std.env.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.http.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

const MAX_ADMIN_QUESTION = 2000
const MAX_ADMIN_HISTORY = 100
const DEFAULT_ADMIN_CHAT_DAYS = 30
const MAX_ADMIN_CHAT_DAYS = 365
const MAX_SESSION_CHOICES = 20
const MAX_TOOL_CHOICES = 100
const MAX_PARSED_ITEMS = 50
const MAX_UNRESOLVED = 8
let UNSUPPORTED_ADMIN_TEXT = "I can't help with that yet. Try asking about today's bookings or part orders, or a specific " +
    "booking's detail."
let ADMIN_SYSTEM_PROMPT = "You are the Carmax repair-shop admin assistant. Answer only by selecting exactly one of the " +
    "registered tools -- you never write your own reply text or markup. When the admin reports that a car has arrived or come " +
    "in for repair -- typically naming a licence plate, and often also a car brand, a repair box number (1-4), and the mechanic " +
    "who will do the work -- use resolve_arrival. It takes no arguments; the server reads the plate, brand, box, and mechanic " +
    "from the admin's own sentence. When the admin says a client with no prior booking has come in, use start_walk_in. When a " +
    "message describes parts needed for a repair -- e.g. \"005LZG01 нужны стойки стабилизатора и амортизаторы\" -- use " +
    "propose_parts_draft to record them: one row per part, a quantity ONLY if it was stated (otherwise null), the position or " +
    "side if stated, and any other remark as notes. Never invent quantities or specifications. This only records the list for " +
    "the worker to review and send to the administrator; it never searches for parts. It works whether or not a visit is " +
    "currently open -- if none is, the server asks which visit the parts are for. When a session-scoped message describes a NEW " +
    "repair work being done on the car -- \"Добавь замену передних тормозных колодок\", \"Еще добавилась работа снять и " +
    "поставить кордан\", \"Новая работа снять радиатор\", or just the work and its price like \"Снять кордан 50000\" -- use " +
    "prepare_work_log and extract the work name, description, changed-part mention, cost mention, and worker mention. When the " +
    "admin asks to change, correct, or delete an EXISTING repair work -- naming the work and what should change about it, such " +
    "as its cost, status, description, or mechanic -- use prepare_repair_work_change. Adding a new work is prepare_work_log, not " +
    "this. When the admin names a PART and a price -- \"тормозные колодки 100\", \"колодки стоят 12000\", \"поменяй цену " +
    "фильтра на 4500\" -- use prepare_part_price_change, and put the part name in mentionedTargetText exactly as the admin said " +
    "it with the price wording in mentionedPriceText. A sentence that names a repair operation instead of a part is " +
    "prepare_work_log or prepare_repair_work_change, not this. Use manage_repair_works ONLY when the admin asks to open, browse, " +
    "or review the session's repair works without describing any specific work or change. When the admin says a part or a " +
    "repair work has been paid, was paid by Kaspi, by QR or in cash, or is no longer paid, use prepare_payment_change. Put the " +
    "part or work name in mentionedTargetText EXACTLY as the admin said it, without changing its grammatical form, and put " +
    "every word about payment (\"каспи\", \"qr-ром\", \"наличкой\", \"не оплачено\") in mentionedPaymentText. When the admin " +
    "says everything was paid -- \"клиент оплатил все запчасти\", \"все работы оплачены\" -- put that whole phrase in " +
    "mentionedTargetText; the server expands it to every line of the visit. When a question could relate to bookings or part " +
    "orders, prefer show_bookings_and_part_orders (it always renders the Bookings view first, even if orders were mentioned). " +
    "Use show_booking_detail only when the admin names or clearly identifies a specific booking."
let VIEW_VERB_STEMS = ["покаж", "показ", "выведи", "открой", "найд", "поищ", "дай", "скольк", "каки", "какой", "список", "show",
    "list", "find", "open"]
let RECORD_NOUN_STEMS = ["заказ", "брон", "запис", "визит", "сесси", "счет", "номер", "order", "booking"]

public struct AdminRoute {
    public AdminRoute(public let toolName: String, public let operation: String, public let note: String,
        public let workText: ?String, public let costText: ?String) {}
}

public struct AdminToolContext {
    public AdminToolContext(public let db: Db, public let originalText: String, public let sessionId: ?Int64,
        public let mutationKey: String) {}
}

func quoted(value: ?String): String {
    match (value) {
        case Some(text) => "\"${text}\""
        case None => "null"
    }
}

func routeNote(toolName: String, operation: String, workText: ?String, costText: ?String): String {
    match (toolName) {
        case "prepare_part_price_change" => "USER INTENT: set or correct the PRICE of a part on one of this client's part " +
            "orders. Use prepare_part_price_change. The part is ${quoted(workText)} and the stated price is ${quoted(costText)}. " +
            "Copy the part name into mentionedTargetText exactly as the admin said it and the price wording into " +
            "mentionedPriceText; leave a field null rather than inventing a value for it."
        case "prepare_payment_change" => "USER INTENT: change the payment status of a line in this visit. Use " +
            "prepare_payment_change. Copy the part or work name into mentionedTargetText exactly as the admin said it, and every " +
            "word about payment into mentionedPaymentText."
        case "prepare_work_log" => "USER INTENT: add a NEW repair work to this visit. Use prepare_work_log. The work is " +
            "${quoted(workText)} and the stated cost is ${quoted(costText)}. Put the work name in workName and the cost wording in " +
            "costText; leave a field null rather than inventing a value for it."
        case _ where operation == "delete" => "USER INTENT: delete an EXISTING repair work from this visit. Use " +
            "prepare_repair_work_change with operation \"delete\" and put ${quoted(workText)} in mentionedWorkText."
        case _ => "USER INTENT: change an EXISTING repair work in this visit. Use prepare_repair_work_change with operation " +
            "\"update\". The work is ${quoted(workText)} and the new cost is ${quoted(costText)}. Put the work name in " +
            "mentionedWorkText and the new values in the fields they belong to; leave a field null rather than inventing a value " +
            "for it."
    }
}

func route(toolName: String, operation: String, workText: ?String, costText: ?String): AdminRoute {
    AdminRoute(toolName, operation, routeNote(toolName, operation, workText, costText), workText, costText)
}

public func detectPartPriceIntent(sentence: String, intent: RepairIntent, payment: Bool): ?(String, String) {
    if (payment || intent.kind == "add" || intent.kind == "delete" || hasRepairWorkTerm(sentence)) {
        return None
    }
    let costText = intent.costText ?? extractCostText(sentence) ?? return None
    let mention = intent.workText ?? extractWorkMention(sentence) ?? return None
    let tokens = normalizeTokens(sentence)
    if (tokens |> any { t: String => startsWithAny(t, VIEW_VERB_STEMS) || startsWithAny(t, RECORD_NOUN_STEMS) }) {
        return None
    }
    (mention, costText)
}

func sessionWorks(db: Db, sessionId: Int64): ?Array<JsonObject> {
    let detail = sessionDetail(db, sessionId) ?? return None
    if (jsonText(detail, "status") != "active") {
        return None
    }
    jsonObjects(detail.get("currentWork")).toArray()
}

func workMatchName(work: JsonObject): String {
    String.join([jsonText(work, "name"), jsonText(work, "description")] |> filter { s: String => s != "" } |> collectArray,
        delimiter: " ")
}

public func routeAdminIntent(db: Db, text: String, sessionId: ?Int64): ?AdminRoute {
    if (text.trimAscii() == "") {
        return None
    }
    let intent = detectRepairWorkIntent(text)
    let payment = hasPaymentIntent(text)
    let explicit = intent.kind == "add" || intent.kind == "delete"
    let priceRoute = detectPartPriceIntent(text, intent, payment).map { p: (String, String) =>
        route("prepare_part_price_change", "", p[0], p[1]) }
    let id = match (sessionId) {
        case Some(value) => value
        case None =>
            if (priceRoute.isSome()) {
                return priceRoute
            }
            if (!payment && (intent.kind == "update" || intent.kind == "unclear")) {
                return route("prepare_repair_work_change", "", intent.workText, intent.costText)
            }
            return None
    }
    if (!explicit && payment) {
        return route("prepare_payment_change", "", intent.workText ?? extractWorkMention(text), intent.costText)
    }
    if (let Some(price) <- priceRoute) {
        let works = sessionWorks(db, id) ?? []
        if (works.isEmpty()) {
            return price
        }
        let (matched, _) = matchByNameOverlap(works, price.workText, { w: JsonObject => jsonText(w, "name") })
        if (matched.isEmpty()) {
            return price
        }
    }
    match (intent.kind) {
        case "" => None
        case "delete" => route("prepare_repair_work_change", "delete", intent.workText, intent.costText)
        case "add" => route("prepare_work_log", "add", intent.workText, intent.costText)
        case "update" => route("prepare_repair_work_change", "update", intent.workText, intent.costText)
        case _ =>
            let works = sessionWorks(db, id) ?? return None
            let (matched, _) = matchByNameOverlap(works, intent.workText, workMatchName)
            if (matched.isEmpty()) {
                route("prepare_work_log", "add", intent.workText, intent.costText)
            } else {
                route("prepare_repair_work_change", "update", intent.workText, intent.costText)
            }
    }
}

public func applyRoutedArgs(toolName: String, modelArgs: JsonObject, adminRoute: AdminRoute): JsonObject {
    let args = jsonCopy(modelArgs)
    let fill = { key: String, value: ?String =>
        if (jsonText(args, key) == "") {
            if (let Some(text) <- value) {
                args.put(key, JsonString(text))
            }
        }
    }
    match (toolName) {
        case "prepare_repair_work_change" =>
            if (adminRoute.operation == "update" || adminRoute.operation == "delete") {
                args.put("operation", JsonString(adminRoute.operation))
            }
            fill("mentionedWorkText", adminRoute.workText)
            if (adminRoute.operation == "update") {
                fill("costText", adminRoute.costText)
            }
        case "prepare_work_log" =>
            fill("workName", adminRoute.workText)
            fill("costText", adminRoute.costText)
        case "prepare_payment_change" => fill("mentionedTargetText", adminRoute.workText)
        case "prepare_part_price_change" =>
            fill("mentionedTargetText", adminRoute.workText)
            fill("mentionedPriceText", adminRoute.costText)
        case _ => ()
    }
    args
}

func nullableString(): JsonObject {
    jsonOf([("type", JsonArray([JsonString("string"), JsonString("null")]))])
}

func toolDef(name: String, description: String, properties: Array<(String, JsonValue)>): JsonValue {
    let required = JsonArray()
    for ((key, _) in properties) {
        required.add(JsonString(key))
    }
    jsonOf([("type", JsonString("function")), ("function", jsonOf([("name", JsonString(name)), ("description",
        JsonString(description)), ("parameters", jsonOf([("type", JsonString("object")), ("properties", jsonOf(properties)),
        ("required", required), ("additionalProperties", JsonBool(false))]))]))])
}

func enumOf(values: Array<String>, nullable!: Bool = false): JsonObject {
    let options = JsonArray()
    for (value in values) {
        options.add(JsonString(value))
    }
    if (nullable) {
        options.add(JsonNull())
    }
    jsonOf([("enum", options)])
}

public func adminToolDefinitions(): Array<JsonValue> {
    let partItem = jsonOf([("type", JsonString("object")), ("properties", jsonOf([("name", jsonOf([("type", JsonString("string"))])),
        ("quantity", jsonOf([("type", JsonArray([JsonString("integer"), JsonString("null")]))])), ("position", nullableString()),
        ("notes", nullableString())])), ("required", JsonArray([JsonString("name"), JsonString("quantity"), JsonString("position"),
        JsonString("notes")])), ("additionalProperties", JsonBool(false))])
    [toolDef("show_booking_detail", "Show the full detail for a single booking: client, car, current work, past repairs on " +
        "other reservations for the same client, and purchased parts across both order families.",
        [("bookingId", jsonOf([("type", JsonString("integer"))]))]),
    toolDef("show_bookings_and_part_orders", "Show today's (or a requested date's) bookings together with part orders and " +
        "active live sessions. The rendered workspace always initializes to the Bookings view, even if the question asked " +
        "about orders.", [("date", nullableString())]),
    toolDef("resolve_arrival", "Interpret an admin arrival message (e.g. 'Toyota 123ABC arrived in box 2, Ruslan is on it') " +
        "and either open the arrival confirmation card for the exact matching booking, or show bounded candidate rows for " +
        "explicit selection when the match is ambiguous. Use this whenever the admin reports that a car has come in.", []),
    toolDef("start_walk_in", "Open the walk-in intake form for a car whose customer has no booking: the worker enters the " +
        "customer's name and phone, and the vehicle and bay already stated in the message are pre-filled.", []),
    toolDef("propose_parts_draft", "Record the auto parts the repair worker says are needed into the session's editable parts " +
        "list, which the worker reviews and then sends to the administrator. One row per part: the part name as said; quantity " +
        "ONLY if the worker stated it, otherwise null (never guess); position/side if stated (e.g. \"передние\", \"левый\", " +
        "\"задние\"), otherwise null; any other remark in notes, otherwise null. This tool never searches suppliers, picks " +
        "analogs or prices anything; never supply session, client, reservation, price, stock, part-number, article or delivery " +
        "fields.", [("items", jsonOf([("type", JsonString("array")), ("items", partItem)]))]),
    toolDef("prepare_work_log", "Add a NEW repair work to the current live session, as an editable confirmation card. Use this " +
        "whenever the admin describes work being done on the car that is not logged yet -- 'Добавь замену передних тормозных " +
        "колодок', 'Еще добавилась работа снять и поставить кордан', 'Новая работа снять радиатор', or just the work and its " +
        "price such as 'Снять кордан 50000'. Changing or deleting work that is already logged is prepare_repair_work_change, " +
        "not this. Supply only descriptive work, part-mention, cost-mention, and worker-mention text; never supply identities, " +
        "IDs, totals, or submission keys.", [("workName", nullableString()), ("description", nullableString()),
        ("mentionedChangedPartText", nullableString()), ("costText", nullableString()), ("mentionedWorkerText",
        nullableString())]),
    toolDef("manage_repair_works", "Open the current live session's repair-work manager panel for BROWSING. Use this only when " +
        "the admin asks to see, open, or review the session's repair works in general and names no particular work and no " +
        "change. Adding a repair work is prepare_work_log; changing or deleting one is prepare_repair_work_change; changing " +
        "whether one is paid is prepare_payment_change.", []),
    toolDef("prepare_repair_work_change", "Prepare the confirmation card for changing or deleting an EXISTING repair work -- " +
        "its name, description, cost, status, or assigned mechanic. Use this when the admin corrects, updates, or removes work " +
        "that is already logged, including from outside an open visit (\"измени стоимость замены тяги на 6000\"). Do NOT use " +
        "it to add a new repair work; that is prepare_work_log. Supply only the spoken name of the work and the spoken new " +
        "values; never supply ids or totals.", [("operation", enumOf(["update", "delete"])), ("mentionedWorkText",
        nullableString()), ("workName", nullableString()), ("description", nullableString()), ("costText", nullableString()),
        ("statusText", nullableString()), ("mentionedWorkerText", nullableString())]),
    toolDef("prepare_payment_change", "Prepare the confirmation card for changing whether a part or a repair work in the " +
        "current live session is paid, and by which method. Use this when the admin says something was paid, was paid by " +
        "Kaspi, by QR or in cash, or is no longer paid. Supply the spoken name of the part or work exactly as the admin said it " +
        "(or the words 'все запчасти' / 'все работы' when they said everything was paid) and the spoken payment wording; never " +
        "supply ids, amounts, or client details.", [("targetKind", enumOf(["part", "repair_work"], nullable: true)),
        ("mentionedTargetText", nullableString()), ("mentionedPaymentText", nullableString())]),
    toolDef("prepare_part_price_change", "Prepare the confirmation card for setting or correcting the price of a PART on one of " +
        "this client's part orders. Use this when the admin names a part and a price, such as \"тормозные колодки 100\", " +
        "\"колодки стоят 12000\", or \"поменяй цену фильтра на 4500\". This is for parts only -- the price of a repair WORK is " +
        "prepare_repair_work_change. Supply the spoken name of the part exactly as the admin said it and the spoken price " +
        "wording; never supply ids, totals, or client details.", [("mentionedTargetText", nullableString()),
        ("mentionedPriceText", nullableString())]),
    toolDef("prepare_end_session", "Prepare the server-grounded end-session confirm card for the admin's currently selected " +
        "session. Takes no arguments -- every string on the card comes from a fresh database read, never from the admin's " +
        "sentence.", [])]
}

let COMPONENT_KEYS: Array<(String, String)> = [("show_booking_detail", "booking_detail"),
    ("show_bookings_and_part_orders", "bookings_orders_workspace"), ("resolve_arrival", "arrival_candidates"),
    ("start_walk_in", "walk_in_summary"), ("propose_parts_draft", "parts_draft"), ("prepare_work_log", "work_log"),
    ("manage_repair_works", "repair_work_manager"), ("prepare_repair_work_change", "repair_work_change_confirm"),
    ("prepare_payment_change", "payment_change_confirm"), ("prepare_part_price_change", "part_price_change_confirm"),
    ("prepare_end_session", "end_session_confirm")]

public func componentKeyOf(toolName: String): ?String {
    (COMPONENT_KEYS |> filter { c: (String, String) => c[0] == toolName } |> first<(String, String)>).map {
        c: (String, String) => c[1] }
}

func requireToolSession(ctx: AdminToolContext): Int64 {
    ctx.sessionId ?? throw workspaceError(409, "session_not_active", "Нужен активный визит")
}

func sessionChoices(db: Db): JsonArray {
    let choices = JsonArray()
    for (session in jsonObjects(listActiveSessions(db, MAX_SESSION_CHOICES)) where jsonText(session, "status") == "active") {
        let car = objectAt(session.get("car"))
        let label = [jsonText(car, "make"), jsonText(car, "model")] |> filter { s: String => s != "" } |> collectArray
        choices.add(jsonOf([("sessionId", session.get("id").getOrThrow()), ("clientName", objectAt(session.get("client"))
            .get("name") ?? JsonNull()), ("carLabel", if (label.isEmpty()) { JsonNull() } else {
            JsonString(String.join(label, delimiter: " ")) }), ("licensePlate", car.get("licensePlate") ?? JsonNull()),
            ("workerName", objectAt(session.get("assignedWorker")).get("name") ?? JsonNull()),
            ("unreadCount", session.get("unreadCount") ?? JsonInt(0))]))
    }
    choices
}

func sessionRequired(question: String, extra!: JsonObject = JsonObject()): JsonObject {
    let runes = question.toRuneArray()
    let result = jsonCopy(extra)
    result.put("outcome", JsonString("session_required"))
    result.put("question", JsonString(if (runes.isEmpty()) { "—" } else { String(runes[..min(runes.size, MAX_ADMIN_QUESTION)]) }))
    result
}

func firstSome(first: ?String, second: ?String): ?String {
    if (first.isSome()) { first } else { second }
}

func stringArg(args: JsonObject, key: String): ?String {
    trimNullable(jsonText(args, key))
}

public func appendDraftItems(db: Db, sessionId: Int64, items: Array<JsonObject>, mutationKey: String): JsonObject {
    db.transaction<JsonObject> {
        if (!requireActiveSession(db, sessionId)) {
            throw workspaceError(409, "session_not_active", "Визит уже завершён")
        }
        let current = openDraft(db, sessionId)
        if (jsonText(current, "lastMutationKey") == mutationKey || items.isEmpty()) {
            return current
        }
        let list = JsonArray()
        for (item in jsonObjects(current.get("items"))) {
            list.add(item)
        }
        if (list.size() + items.size > MAX_DRAFT_ITEMS) {
            throw draftError("В списке не больше ${MAX_DRAFT_ITEMS} деталей")
        }
        for (item in items) {
            list.add(newDraftItem(item))
        }
        db.json("update session_part_drafts d set items = $2::jsonb, version = d.version + 1, last_mutation_key = $3, stage = " +
            "'collecting', search_started_at = null, updated_at = now() where d.id = $1::int returning ${DRAFT_JSON}::text",
            [jsonScalar(current.get("id")), list.toString(), mutationKey]).asObject()
    }
}

func proposePartsDraft(ctx: AdminToolContext, args: JsonObject): JsonObject {
    let items = jsonObjects(args.get("items")).toArray()[..min(jsonObjects(args.get("items")).size, MAX_PARSED_ITEMS)]
    let draftItems = items |> map { item: JsonObject =>
        let quantity = integer(item, "quantity")
        let draft = jsonOf([("name", item.get("name") ?? JsonString("")), ("quantity", JsonInt(quantity ?? 1))])
        if (quantity.isNone()) {
            draft.put("quantityUnspecified", JsonBool(true))
        }
        for (key in ["position", "notes"] where jsonText(item, key) != "") {
            draft.put(key, item.get(key).getOrThrow())
        }
        draft
    } |> collectArray
    let sessionId = match (ctx.sessionId) {
        case Some(id) => id
        case None =>
            let active = jsonObjects(listActiveSessions(ctx.db, MAX_SESSION_CHOICES)) |> filter { s: JsonObject =>
                jsonText(s, "status") == "active" } |> collectArray
            let token = extractPlateToken(ctx.originalText)
            let (wanted, valid) = normalizeLicencePlate(token)
            let matches = if (token == "" || !valid) { Array<JsonObject>() } else {
                active |> filter { s: JsonObject =>
                    let (plate, ok) = normalizeLicencePlate(jsonText(objectAt(s.get("car")), "licensePlate"))
                    ok && plate == wanted
                } |> collectArray
            }
            if (matches.size != 1) {
                let choices = sessionChoices(ctx.db)
                let result = sessionRequired(ctx.originalText)
                if (matches.size > 1) {
                    let narrowed = JsonArray()
                    for (choice in jsonObjects(choices) where matches |> any { m: JsonObject => integer(m, "id") ==
                        integer(choice, "sessionId") }) {
                        narrowed.add(choice)
                    }
                    result.put("sessions", narrowed)
                } else {
                    result.put("sessions", choices)
                }
                return result
            }
            integer(matches[0], "id").getOrThrow()
    }
    appendDraftItems(ctx.db, sessionId, draftItems, ctx.mutationKey)
}

func workLog(ctx: AdminToolContext, args: JsonObject): JsonObject {
    let sessionId = requireToolSession(ctx)
    let props = prepareWorkLog(ctx.db, sessionId)
    let workers = jsonObjects(props.get("workers")).toArray()
    let parts = jsonObjects(props.get("parts")).toArray()
    let partMention = stringArg(args, "mentionedChangedPartText")
    let (selectedParts, partAmbiguous) = matchByTokenSequence(parts, partMention, { p: JsonObject => jsonText(p, "name") })
    let partList = JsonArray()
    for (part in parts) {
        let copy = jsonCopy(part)
        copy.put("selected", JsonBool(!partAmbiguous && (selectedParts |> any { s: JsonObject => integer(s, "id") ==
            integer(part, "id") })))
        partList.add(copy)
    }
    props.put("parts", partList)
    let workerMention = stringArg(args, "mentionedWorkerText")
    let workerName = { w: JsonObject => jsonText(w, "name") }
    var workerUnresolved: ?String = None
    match (workerMention) {
        case Some(mention) =>
            let (matched, ambiguous) = matchByTokenSequence(workers, mention, workerName)
            if (matched.size == 1 && !ambiguous) {
                props.put("assignedWorkerId", matched[0].get("id").getOrThrow())
            } else {
                workerUnresolved = mention
            }
        case None =>
            let (matched, ambiguous) = matchByTokenSequence(workers, ctx.originalText, workerName)
            if (matched.size == 1 && !ambiguous) {
                props.put("assignedWorkerId", matched[0].get("id").getOrThrow())
            }
    }
    let workName = firstSome(stringArg(args, "workName"), extractWorkMention(ctx.originalText,
        stopWords: workers |> map { w: JsonObject => jsonText(w, "name") } |> collectArray))
    let cost = firstSome(parseCostText(stringArg(args, "costText")), parseCostText(extractCostText(ctx.originalText)))
    props.put("prefill", jsonOf([("workName", jsonOrNull(workName)), ("description", jsonOrNull(stringArg(args, "description"))),
        ("cost", jsonOrNull(cost))]))
    props.put("unresolved", jsonOf([("changedPartText", jsonOrNull(if (partAmbiguous || selectedParts.isEmpty()) {
        partMention } else { None })), ("workerText", jsonOrNull(workerUnresolved))]))
    props
}

func workSummary(work: JsonObject): JsonObject {
    let worker = objectAt(work.get("assignedWorker"))
    jsonOf([("workId", JsonString(jsonText(work, "id"))), ("name", JsonString(jsonText(work, "name"))),
        ("description", jsonOrNull(jsonText(work, "description").emptyToNone())), ("status", JsonString(jsonText(work, "status"))),
        ("cost", work.get("cost") ?? JsonInt(0)), ("partCount", JsonInt(jsonObjects(work.get("parts")).size)),
        ("clientNotified", JsonBool(jsonText(work, "notificationStatus") == "notified")),
        ("assignedWorkerName", worker.get("name") ?? JsonNull()), ("assignedWorkerId", match (integer(worker, "id")) {
            case Some(id) => JsonString(id.toString())
            case None => JsonNull()
        })])
}

func workerRoster(db: Db): Array<JsonObject> {
    jsonObjects(db.json("select coalesce(jsonb_agg(jsonb_build_object('id', id, 'workerId', id::text, 'name', name) order by id), " +
        "'[]')::text from (select * from workers where archived_at is null order by id limit ${MAX_TOOL_CHOICES}) w", [])).toArray()
}

func workCostMinor(work: JsonObject): Int64 {
    match (work.get("cost")) {
        case Some(v: JsonInt) => v.getValue() * 100
        case Some(v: JsonFloat) => Int64(v.getValue() * 100.0 + 0.5)
        case _ => 0
    }
}

public func buildRepairWorkPatch(args: JsonObject, work: JsonObject, workers: Array<JsonObject>): (JsonObject, Array<String>) {
    let patch = JsonObject()
    let unresolved = ArrayList<String>()
    if (let Some(name) <- stringArg(args, "workName")) {
        if (name != jsonText(work, "name")) {
            patch.put("service_type", JsonString(name))
        }
    }
    if (let Some(description) <- stringArg(args, "description")) {
        if (description != jsonText(work, "description")) {
            patch.put("description", JsonString(description))
        }
    }
    if (let Some(costText) <- stringArg(args, "costText")) {
        match (parseCostText(costText)) {
            case Some(cost) => if ((parseAmountMinor(cost) ?? 0) != workCostMinor(work)) { patch.put("cost", JsonString(cost)) }
            case None => unresolved.add(costText)
        }
    }
    if (let Some(statusText) <- stringArg(args, "statusText")) {
        match (parseStatusMention(statusText)) {
            case Some(status) => if (status != jsonText(work, "status")) { patch.put("status", JsonString(status)) }
            case None => unresolved.add(statusText)
        }
    }
    if (let Some(workerText) <- stringArg(args, "mentionedWorkerText")) {
        let (matched, ambiguous) = matchByTokenSequence(workers, workerText, { w: JsonObject => jsonText(w, "name") })
        if (matched.size == 1 && !ambiguous) {
            patch.put("assigned_worker_id", JsonString(jsonText(matched[0], "workerId")))
            patch.put("assigned_worker_name", matched[0].get("name").getOrThrow())
        } else {
            unresolved.add(workerText)
        }
    }
    (patch, unresolved.toArray()[..min(unresolved.size, MAX_UNRESOLVED)])
}

func repairWorkChange(ctx: AdminToolContext, args: JsonObject): JsonObject {
    let sessionId = match (ctx.sessionId) {
        case Some(id) => id
        case None =>
            let result = sessionRequired(ctx.originalText)
            result.put("sessions", sessionChoices(ctx.db))
            return result
    }
    let detail = sessionDetail(ctx.db, sessionId) ?? throw workspaceError(409, "repair_work_session_not_active",
        "Визит уже не активен")
    let works = jsonObjects(detail.get("currentWork")).toArray() |> map { w: JsonObject => workSummary(w) } |> collectArray
    let workers = workerRoster(ctx.db)
    let operation = if (jsonText(args, "operation") == "delete") { "delete" } else { "update" }
    let workText = firstSome(stringArg(args, "mentionedWorkText"), extractWorkMention(ctx.originalText,
        stopWords: workers |> map { w: JsonObject => jsonText(w, "name") } |> collectArray))
    let patchArgs = jsonCopy(args)
    if (stringArg(args, "costText").isNone()) {
        patchArgs.put("costText", jsonOrNull(extractCostText(ctx.originalText)))
    }
    if (stringArg(args, "statusText").isNone() && parseStatusMention(ctx.originalText).isSome()) {
        patchArgs.put("statusText", JsonString(ctx.originalText))
    }
    if (stringArg(args, "mentionedWorkerText").isNone()) {
        let (named, ambiguous) = matchByTokenSequence(workers, ctx.originalText, { w: JsonObject => jsonText(w, "name") })
        if (named.size == 1 && !ambiguous) {
            patchArgs.put("mentionedWorkerText", JsonString(ctx.originalText))
        }
    }
    let (matched, ambiguous) = matchByNameOverlap(works, workText, { w: JsonObject => String.join([jsonText(w, "name"),
        jsonText(w, "description")] |> filter { s: String => s != "" } |> collectArray, delimiter: " ") })
    let choices = JsonArray()
    for (worker in workers) {
        choices.add(jsonOf([("workerId", worker.get("workerId").getOrThrow()), ("name", worker.get("name").getOrThrow())]))
    }
    let base = jsonOf([("operation", JsonString(operation)), ("sessionId", JsonInt(sessionId)), ("reservationId",
        detail.get("reservationId") ?? JsonNull())])
    let picker = { result: JsonObject =>
        result.put("workers", choices)
        result.put("sessionWorkerId", match (integer(objectAt(detail.get("assignedWorker")), "id")) {
            case Some(id) => JsonString(id.toString())
            case None => JsonNull()
        })
        result.put("submissionKey", JsonString(newKey("work-change")))
        result
    }
    if (matched.size != 1 || ambiguous) {
        let offered = if (ambiguous && !matched.isEmpty()) { matched } else { works }
        let list = JsonArray()
        for (work in offered[..(if (offered.size > MAX_TOOL_CHOICES) { MAX_TOOL_CHOICES } else { offered.size })]) {
            let entry = jsonCopy(work)
            let (patch, unresolved) = if (operation == "delete") { (JsonObject(), Array<String>()) } else {
                buildRepairWorkPatch(patchArgs, work, workers) }
            entry.put("patch", patch)
            entry.put("unresolved", stringArray(unresolved))
            list.add(entry)
        }
        let result = jsonCopy(base)
        result.put("outcome", JsonString("selection_required"))
        result.put("reason", JsonString(if (ambiguous) { "ambiguous" } else if (workText.isSome()) { "not_found" } else {
            "unstated" }))
        result.put("mention", jsonOrNull(workText))
        result.put("works", list)
        return picker(result)
    }
    let work = matched[0]
    let result = jsonCopy(base)
    result.put("work", work)
    if (operation == "delete") {
        let blockers = ArrayList<String>()
        if ((integer(work, "partCount") ?? 0) > 0) {
            blockers.add("parts_attached")
        }
        if (jsonTruthy(work.get("clientNotified"))) {
            blockers.add("client_notified")
        }
        if (!blockers.isEmpty()) {
            result.put("outcome", JsonString("delete_refused"))
            result.put("blockers", stringArray(blockers.toArray()))
            return result
        }
        result.put("outcome", JsonString("delete_confirm_required"))
        result.put("submissionKey", JsonString(newKey("work-change")))
        return result
    }
    let (patch, unresolved) = buildRepairWorkPatch(patchArgs, work, workers)
    result.put("outcome", JsonString("confirm_required"))
    result.put("patch", patch)
    result.put("unresolved", stringArray(unresolved))
    picker(result)
}

func clientPartsLookup(db: Db, sessionId: Int64): JsonObject {
    try {
        let context = clientPartTargets(db, sessionId)
        let count = jsonArrayOf(context.get("targets")).size
        jsonOf([("available", JsonBool(count > 0)), ("orderCount", context.get("orderCount") ?? JsonInt(0)),
            ("itemCount", JsonInt(count))])
    } catch (e: Exception) {
        jsonOf([("available", JsonBool(false)), ("orderCount", JsonInt(0)), ("itemCount", JsonInt(0))])
    }
}

func noClientParts(): JsonObject {
    jsonOf([("available", JsonBool(false)), ("orderCount", JsonInt(0)), ("itemCount", JsonInt(0))])
}

func listOf(rows: Array<JsonObject>): JsonArray {
    let list = JsonArray()
    for (row in rows[..min(rows.size, MAX_TOOL_CHOICES)]) {
        list.add(row)
    }
    list
}

func paymentChange(ctx: AdminToolContext, args: JsonObject): JsonObject {
    let sessionId = requireToolSession(ctx)
    let all = paymentTargetRows(ctx.db, sessionId, false).toArray()
    let works = all |> filter { t: JsonObject => jsonText(t, "kind") == "repair_work" } |> collectArray
    let parts = all |> filter { t: JsonObject => jsonText(t, "kind") == "part" } |> collectArray
    let reading = readPaymentIntent(stringArg(args, "mentionedPaymentText"), ctx.originalText)
    let result = jsonOf([("sessionId", JsonInt(sessionId)), ("proposedPaymentMethod", jsonOrNull(reading.method)),
        ("paymentStated", JsonBool(reading.stated)), ("paidWithoutMethod", JsonBool(reading.paidWithoutMethod)),
        ("submissionKey", JsonString(newKey("payment")))])
    if (let Some(scope) <- detectPaymentScope(stringArg(args, "mentionedTargetText"), ctx.originalText)) {
        let targets = match (scope) {
            case "all_parts" => parts
            case "all_works" => works
            case _ => works.concat(parts)
        }
        result.put("outcome", JsonString("bulk_confirm_required"))
        result.put("scope", JsonString(scope))
        result.put("targets", listOf(targets))
        result.put("clientPartsLookup", if (scope == "all_works" || !parts.isEmpty()) { noClientParts() } else {
            clientPartsLookup(ctx.db, sessionId) })
        return result
    }
    let searchable = match (jsonText(args, "targetKind")) {
        case "part" => parts
        case "repair_work" => works
        case _ => all
    }
    let mention = stringArg(args, "mentionedTargetText")
    let (matched, ambiguous) = matchByNameOverlap(searchable, mention, { t: JsonObject => jsonText(t, "name") })
    if (matched.size == 1 && !ambiguous) {
        result.put("outcome", JsonString("confirm_required"))
        result.put("target", matched[0])
        result.put("clientPartsLookup", noClientParts())
        return result
    }
    let offered = if (ambiguous) { matched } else if (!searchable.isEmpty()) { searchable } else { all }
    result.put("outcome", JsonString("selection_required"))
    result.put("reason", JsonString(if (ambiguous) { "ambiguous" } else if (mention.isSome()) { "not_found" } else { "unstated" }))
    result.put("mention", jsonOrNull(mention))
    result.put("targets", listOf(offered))
    result.put("clientPartsLookup", clientPartsLookup(ctx.db, sessionId))
    result
}

func priceTarget(row: JsonObject, locked: Bool): JsonObject {
    let target = jsonOf([("kind", JsonString("part")), ("recordId", JsonInt(Int64.parse(jsonScalar(row.get("recordId"))))),
        ("parentId", row.get("parentId").getOrThrow()), ("name", row.get("name") ?? JsonString("")), ("amount",
        row.get("amount") ?? JsonInt(0)), ("quantity", row.get("quantity") ?? JsonInt(1)), ("orderLabel", row.get("orderLabel") ??
        JsonNull()), ("attachable", JsonBool(jsonTruthy(row.get("attachable")))), ("locked", JsonBool(locked))])
    target
}

func partPriceChange(ctx: AdminToolContext, args: JsonObject): JsonObject {
    let fromMention = parseCostText(stringArg(args, "mentionedPriceText"))
    let price = if (fromMention.isSome()) { fromMention } else { parseCostText(ctx.originalText) }
    let mention = firstSome(stringArg(args, "mentionedTargetText"), extractWorkMention(ctx.originalText))
    let reading = jsonOf([("proposedPrice", jsonOrNull(price)), ("priceStated", JsonBool(price.isSome())),
        ("mention", jsonOrNull(mention)), ("submissionKey", JsonString(newKey("part-price")))])
    let sessionId = match (ctx.sessionId) {
        case Some(id) => id
        case None =>
            let result = sessionRequired(ctx.originalText, extra: reading)
            result.put("sessions", sessionChoices(ctx.db))
            return result
    }
    reading.put("sessionId", JsonInt(sessionId))
    let visitTargets = paymentTargetRows(ctx.db, sessionId, false).toArray() |> filter { t: JsonObject =>
        jsonText(t, "kind") == "part" } |> map { t: JsonObject => priceTarget(t, false) } |> collectArray
    let (matched, ambiguous) = matchByNameOverlap(visitTargets, mention, { t: JsonObject => jsonText(t, "name") })
    if (matched.size == 1 && !ambiguous) {
        reading.put("outcome", JsonString("confirm_required"))
        reading.put("target", matched[0])
        return reading
    }
    reading.put("outcome", JsonString("selection_required"))
    if (ambiguous && !matched.isEmpty()) {
        reading.put("reason", JsonString("ambiguous"))
        reading.put("detached", JsonBool(false))
        reading.put("targets", listOf(matched))
        return reading
    }
    let clientTargets = try {
        jsonObjects(clientPriceTargets(ctx.db, sessionId)).toArray()
    } catch (e: Exception) {
        Array<JsonObject>()
    }
    reading.put("reason", JsonString(if (mention.isSome()) { "not_found" } else { "unstated" }))
    reading.put("detached", JsonBool(mention.isSome()))
    reading.put("targets", listOf(visitTargets.concat(clientTargets)))
    reading
}

func bookingsWorkspace(ctx: AdminToolContext, args: JsonObject): JsonObject {
    let date = stringArg(args, "date")
    if (let Some(day) <- date) {
        if (!isIsoDate(day)) {
            throw workspaceError(400, "invalid_date", "date must be a YYYY-MM-DD string or null")
        }
    }
    jsonOf([("bookings", todayBookings(ctx.db, day: date)), ("partOrders", partOrdersPage(ctx.db, false, 0, 50, day: date)
        .get("orders").getOrThrow()), ("activeSessions", listActiveSessions(ctx.db, 50)), ("defaultView", JsonString("bookings"))])
}

public func runAdminTool(toolName: String, args: JsonObject, ctx: AdminToolContext): JsonObject {
    match (toolName) {
        case "show_booking_detail" =>
            let id = integer(args, "bookingId") ?? throw workspaceError(400, "invalid_request", "bookingId required")
            bookingDetail(ctx.db, id) ?? throw workspaceError(404, "not_found", "Booking not found")
        case "show_bookings_and_part_orders" => bookingsWorkspace(ctx, args)
        case "resolve_arrival" => arrivalOutcome(ctx.db, ctx.originalText)
        case "start_walk_in" =>
            let mention = resolveWorkerMention(ctx.db, ctx.originalText)
            jsonOf([("outcome", JsonString("form")), ("prefill", extractWalkInPrefill(ctx.originalText)),
                ("assignedWorkerId", if (jsonText(mention, "outcome") == "resolved") {
                    objectAt(mention.get("worker")).get("id") ?? JsonNull() } else { JsonNull() })])
        case "propose_parts_draft" => proposePartsDraft(ctx, args)
        case "prepare_work_log" => workLog(ctx, args)
        case "manage_repair_works" => jsonOf([("sessionId", JsonInt(requireToolSession(ctx)))])
        case "prepare_repair_work_change" => repairWorkChange(ctx, args)
        case "prepare_payment_change" => paymentChange(ctx, args)
        case "prepare_part_price_change" => partPriceChange(ctx, args)
        case "prepare_end_session" => endSessionConfirmation(ctx.db, requireToolSession(ctx))
        case _ => throw workspaceError(400, "unsupported_tool", "Unsupported tool")
    }
}

func adminChatDays(): Int64 {
    match (Int64.tryParse(getVariable("ADMIN_CHAT_RETENTION_DAYS") ?? "")) {
        case Some(days) where days >= 1 && days <= MAX_ADMIN_CHAT_DAYS => days
        case _ => DEFAULT_ADMIN_CHAT_DAYS
    }
}

public func appendAdminChatMessage(db: Db, admin: String, role: String, text: ?String, componentKey: ?String,
    props: ?JsonValue): JsonObject {
    db.json("insert into admin_chat_messages (admin_phone, role, text, component_key, component_props) values ($1, $2, $3, $4, " +
        "$5::jsonb) returning jsonb_build_object('id', id, 'role', role, 'text', text, 'component', case when component_key is " +
        "not null then jsonb_build_object('key', component_key, 'props', component_props) end, 'createdAt', created_at)::text",
        [admin, role, text, componentKey, props.map { p: JsonValue => p.toString() }]).asObject()
}

public func adminChatHistory(db: Db, admin: String): JsonValue {
    db.query("delete from admin_chat_messages where created_at < now() - ($1::int * interval '1 day')",
        [adminChatDays().toString()])
    db.json("select coalesce(jsonb_agg(m.json order by m.created_at, m.id), '[]')::text from (select id, created_at, " +
        "jsonb_build_object('id', id, 'role', role, 'text', text, 'component', case when component_key is not null then " +
        "jsonb_build_object('key', component_key, 'props', component_props) end, 'createdAt', created_at) as json from " +
        "admin_chat_messages where admin_phone = $1 order by created_at desc, id desc limit ${MAX_ADMIN_HISTORY}) m", [admin])
}

public struct ToolCall {
    public ToolCall(public let id: String, public let name: String, public let arguments: JsonObject) {}
}

public class AdminChatRoutes {
    public AdminChatRoutes(let db: Db, let auth: Auth, let pick!: ?(ArrayList<JsonObject>, JsonObject) -> ?ToolCall = None,
        let jev!: (String, Bool) -> JevDecision = { text: String, active: Bool => decideAdminTool(text, active) }) {}

    public func register(router: Router): Unit {
        router.get("/api/chat/admin-question", history)
        router.post("/api/chat/admin-question", question)
    }

    func history(request: Request): Response {
        let session = auth.requireAdmin(request)
        ok(jsonOf([("success", JsonBool(true)), ("messages", adminChatHistory(db, adminActor(session)))]))
    }

    func modelPick(messages: ArrayList<JsonObject>, options: JsonObject): ?ToolCall {
        match (pick) {
            case Some(fake) => return fake(messages, options)
            case None => ()
        }
        let agent = chatAgent() ?? throw ApiError(500, "Chat is temporarily unavailable.")
        let message = firstMessage(agent.chat(messages, options))
        let call = jsonObjects(message.get("tool_calls")) |> first<JsonObject>
        call.map { c: JsonObject =>
            let function = objectAt(c.get("function"))
            let raw = jsonText(function, "arguments")
            let parsed = try { JsonValue.fromStr(if (raw == "") { "{}" } else { raw }).asObject() } catch (e: Exception) {
                JsonObject() }
            ToolCall(jsonText(c, "id"), jsonText(function, "name"), parsed)
        }
    }

    func unsupported(admin: String): Response {
        let row = appendAdminChatMessage(db, admin, "assistant", UNSUPPORTED_ADMIN_TEXT, None, None)
        ok(jsonOf([("success", JsonBool(true)), ("message", jsonOf([("role", JsonString("assistant")), ("text",
            row.get("text") ?? JsonNull())]))]))
    }

    func question(request: Request): Response {
        let session = auth.requireAdmin(request)
        let admin = adminActor(session)
        let body = request.json()
        let text = jsonText(body, "question").trimAscii()
        if (text == "" || text.toRuneArray().size > MAX_ADMIN_QUESTION) {
            return fail(400, "Invalid request body.")
        }
        let sessionId = integer(body, "sessionId")
        if (let Some(id) <- sessionId) {
            if (db.query("select id::text from live_sessions where id = $1::int and status = 'active'", [id.toString()]).isEmpty()) {
                return fail(404, "Session not found.")
            }
        }
        let userRow = appendAdminChatMessage(db, admin, "user", text, None, None)
        let routed = try { routeAdminIntent(db, text, sessionId) } catch (e: Exception) { None<AdminRoute> }
        let decision = if (routed.isNone()) {
            try { jev(text, sessionId.isSome()) } catch (e: Exception) { JevDecision() }
        } else {
            JevDecision()
        }
        let call = match (adminDirectDispatch(decision, text, sessionId.isSome())) {
            case Some((name, args)) => Some(ToolCall("jev-${name}", name, args))
            case None =>
                let messages = ArrayList<JsonObject>([jsonOf([("role", JsonString("system")), ("content",
                    JsonString(ADMIN_SYSTEM_PROMPT))]), jsonOf([("role", JsonString("user")), ("content", JsonString(text))])])
                if (let Some(found) <- routed) {
                    messages.add(jsonOf([("role", JsonString("user")), ("content", JsonString(found.note))]))
                }
                let all = adminToolDefinitions()
                let narrowed = decision.toolName.map { name: String => all |> filter { t: JsonValue =>
                    jsonText(objectAt(objectAt(Some(t)).get("function")), "name") == name } |> collectArray } ?? []
                let forced = firstSome(routed.map { r: AdminRoute => r.toolName }, if (narrowed.isEmpty()) { None<String> } else {
                    decision.toolName })
                let toolChoice: JsonValue = match (forced) {
                    case Some(name) => jsonOf([("type", JsonString("function")), ("function", jsonOf([("name",
                        JsonString(name))]))])
                    case None => JsonString("required")
                }
                try {
                    modelPick(messages, jsonOf([("tools", JsonArray(if (narrowed.isEmpty()) { all } else { narrowed })),
                        ("tool_choice", toolChoice), ("parallel_tool_calls", JsonBool(false)), ("temperature", JsonInt(0))]))
                } catch (e: ApiError) {
                    throw e
                } catch (e: Exception) {
                    eprintln("[AdminChat] Model call failed: ${e.message}")
                    return fail(500, "Something went wrong.")
                }
        }
        let found = call ?? return unsupported(admin)
        let componentKey = componentKeyOf(found.name) ?? return unsupported(admin)
        try {
            let args = match (routed) {
                case Some(r) where r.toolName == found.name => applyRoutedArgs(found.name, found.arguments, r)
                case _ => found.arguments
            }
            let mutationKey = "admin-message:${jsonScalar(userRow.get("id"))}:tool:${sha256("${found.id}:${found.name}")[..40]}"
            let props = runAdminTool(found.name, args, AdminToolContext(db, text, sessionId, mutationKey))
            let row = appendAdminChatMessage(db, admin, "assistant", None, componentKey, props)
            ok(jsonOf([("success", JsonBool(true)), ("message", jsonOf([("role", JsonString("assistant")), ("component",
                row.get("component") ?? JsonNull())]))]))
        } catch (e: Exception) {
            eprintln("[AdminChat] Tool dispatch failed: ${e.message}")
            unsupported(admin)
        }
    }
}
