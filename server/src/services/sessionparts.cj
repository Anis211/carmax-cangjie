package carmax_server.services

import std.collection.*
import std.convert.*
import stdx.encoding.hex.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

const MAX_DRAFT_ITEMS = 50
const MAX_DRAFT_PART_NAME = 200
const MAX_DRAFT_POSITION = 80
const MAX_DRAFT_NOTES = 300
const MAX_LOCAL_ID = 64
let REPAIR_DRAFT_STAGE = "collecting"
let SOURCING_MOVED_MESSAGE = "Подбор и поиск запчастей выполняет администратор. Отправьте список через «Отправить администратору»."
let ACTION_STAGES: Array<(String, Array<String>)> = [("add", ["collecting", "naming", "search_confirm", "searching", "curating"]),
    ("edit", ["collecting", "naming"]), ("remove", ["collecting", "naming", "curating", "review"]),
    ("set_stage", ["collecting", "naming", "search_confirm", "searching", "curating", "review"])]
let PART_DECISIONS: Array<(String, String, String, String)> = [
    ("mark_reusable", "keep_old", "reusable", "part_marked_reusable"),
    ("note_manual_sourcing", "no_match", "manual_sourcing", "part_manual_sourcing_noted")]
let SEARCH_DECISIONS = ["search_analogs", "search_again"]

let DRAFT_JSON = "jsonb_build_object('id', d.id, 'sessionId', d.session_id, 'status', d.status, 'items', d.items, 'version', " +
    "d.version, 'lastMutationKey', d.last_mutation_key, 'deliveryStatus', d.delivery_status, 'deliveryError', " +
    "d.delivery_error, 'stage', d.stage, 'searchStartedAt', d.search_started_at, 'partOrderId', d.part_order_id, 'canSend', " +
    "d.status = 'draft' and jsonb_array_length(d.items) > 0, 'createdAt', d.created_at, 'updatedAt', d.updated_at)"

public func sourcingMoved(): ApiError {
    workspaceError(410, "parts_sourcing_moved_to_admin", SOURCING_MOVED_MESSAGE)
}

public struct DraftChange {
    public DraftChange(public let outcome: String, public let draft: JsonObject, public let reason!: String = "") {}
}

func draftError(message: String): ApiError {
    workspaceError(400, "invalid_request", message)
}

func draftName(value: ?JsonValue): String {
    let name = jsonScalar(value)
    let length = name.toRuneArray().size
    if (length < 1 || length > MAX_DRAFT_PART_NAME) {
        throw draftError("Название детали: от 1 до ${MAX_DRAFT_PART_NAME} символов")
    }
    name
}

func draftQuantity(value: ?JsonValue): Int64 {
    match (value) {
        case Some(found: JsonInt) where found.getValue() >= 1 && found.getValue() <= MAX_PART_QUANTITY => found.getValue()
        case _ => throw draftError("Количество: от 1 до ${MAX_PART_QUANTITY}")
    }
}

func draftOptional(value: ?JsonValue, maxLength: Int64): ?String {
    let text = normalizeName(jsonScalar(value))
    if (text.toRuneArray().size > maxLength) {
        throw draftError("Текст длиннее ${maxLength} символов")
    }
    if (text == "") { None } else { text }
}

func withOptional(item: JsonObject, key: String, value: ?String): JsonObject {
    match (value) {
        case Some(text) =>
            item.put(key, JsonString(text))
            item
        case None => without(item, [key])
    }
}

public func newDraftItem(input: JsonObject): JsonObject {
    let allowed = ["name", "quantity", "position", "notes", "quantityUnspecified"]
    if (input.getFields().keys() |> any { key: String => !allowed.contains(key) }) {
        throw draftError("Неверные поля детали")
    }
    let item = jsonOf([("localId", JsonString(toHexString(mediaNames.nextBytes(MEDIA_NAME_BYTES)))),
        ("name", JsonString(draftName(input.get("name")))), ("quantity", JsonInt(draftQuantity(input.get("quantity"))))])
    let full = withOptional(withOptional(item, "position", draftOptional(input.get("position"), MAX_DRAFT_POSITION)), "notes",
        draftOptional(input.get("notes"), MAX_DRAFT_NOTES))
    if (jsonTruthy(input.get("quantityUnspecified"))) {
        full.put("quantityUnspecified", JsonBool(true))
    }
    full
}

public func editDraftItem(current: JsonObject, patch: JsonObject): JsonObject {
    let allowed = ["name", "quantity", "position", "notes", "quantityUnspecified"]
    let keys = patch.getFields().keys()
    if (keys.size == 0 || (keys |> any { key: String => !allowed.contains(key) })) {
        throw draftError("Неверные поля детали")
    }
    let clearQuantity = match (patch.get("quantityUnspecified")) {
        case Some(found: JsonBool) where found.getValue() => true
        case None => false
        case _ => throw draftError("Неверные поля детали")
    }
    if (clearQuantity && patch.get("quantity").isSome()) {
        throw draftError("Нельзя одновременно задать и сбросить количество")
    }
    var item = jsonCopy(current)
    if (let Some(name) <- patch.get("name")) {
        item.put("name", JsonString(draftName(name)))
    }
    if (let Some(quantity) <- patch.get("quantity")) {
        item = without(item, ["quantityUnspecified"])
        item.put("quantity", JsonInt(draftQuantity(quantity)))
    }
    if (clearQuantity) {
        item.put("quantity", JsonInt(1))
        item.put("quantityUnspecified", JsonBool(true))
    }
    if (let Some(position) <- patch.get("position")) {
        item = withOptional(item, "position", draftOptional(position, MAX_DRAFT_POSITION))
    }
    if (let Some(notes) <- patch.get("notes")) {
        item = withOptional(item, "notes", draftOptional(notes, MAX_DRAFT_NOTES))
    }
    item
}

func requireActiveSession(db: Db, sessionId: Int64): Bool {
    !db.query("select id::text from live_sessions where id = $1::int and status = 'active' for update",
        [sessionId.toString()]).isEmpty()
}

func openDraft(db: Db, sessionId: Int64): JsonObject {
    db.query("insert into session_part_drafts (session_id) values ($1::int) on conflict (session_id) where status = 'draft' " +
        "do nothing", [sessionId.toString()])
    db.json("select ${DRAFT_JSON}::text from session_part_drafts d where d.session_id = $1::int and d.status = 'draft'",
        [sessionId.toString()]).asObject()
}

public func loadPartDraft(db: Db, sessionId: Int64): ?JsonObject {
    db.transaction<?JsonObject> {
        if (requireActiveSession(db, sessionId)) { openDraft(db, sessionId) } else { None }
    }
}

func stageAllows(action: String, stage: String): Bool {
    for ((name, stages) in ACTION_STAGES) {
        if (name == action) {
            return stages.contains(stage)
        }
    }
    false
}

func itemIndex(items: Array<JsonObject>, localId: String): ?Int64 {
    for (i in 0..items.size) {
        if (jsonText(items[i], "localId") == localId) {
            return i
        }
    }
    None
}

func nextItems(items: Array<JsonObject>, kind: String, action: JsonObject): ?Array<JsonObject> {
    match (kind) {
        case "add" =>
            if (items.size >= MAX_DRAFT_ITEMS) {
                throw draftError("В списке не больше ${MAX_DRAFT_ITEMS} деталей")
            }
            items.concat([newDraftItem(objectAt(action.get("item")))])
        case "edit" =>
            let index = itemIndex(items, jsonText(action, "localId")) ?? return None
            let next = items.clone()
            next[index] = editDraftItem(items[index], objectAt(action.get("patch")))
            next
        case "remove" =>
            let index = itemIndex(items, jsonText(action, "localId")) ?? return None
            items[..index].concat(items[index + 1..])
        case _ => items
    }
}

public func mutatePartDraft(db: Db, sessionId: Int64, draftId: Int64, expectedVersion: Int64, mutationKey: String,
    action: JsonObject): DraftChange {
    let kind = jsonText(action, "type")
    if (kind == "set_stage" && jsonText(action, "stage") != REPAIR_DRAFT_STAGE || !stageAllows(kind, REPAIR_DRAFT_STAGE)) {
        throw sourcingMoved()
    }
    db.transaction<DraftChange> {
        if (!requireActiveSession(db, sessionId)) {
            return DraftChange("not_found", JsonObject(), reason: "session_not_found")
        }
        let current = openDraft(db, sessionId)
        if (integer(current, "id") != Some(draftId)) {
            return DraftChange("not_found", JsonObject(), reason: "draft_not_found")
        }
        if (jsonText(current, "lastMutationKey") == mutationKey) {
            return DraftChange("replayed", current)
        }
        if (integer(current, "version") != Some(expectedVersion)) {
            return DraftChange("stale", current, reason: "stale_version")
        }
        let stage = jsonText(current, "stage")
        let items = jsonObjects(current.get("items")).toArray()
        let localId = jsonText(action, "localId")
        let pendingTarget = (kind == "edit" || kind == "remove") && (items |> any { item: JsonObject =>
            jsonText(item, "localId") == localId && jsonTruthy(item.get("pending")) })
        if (!pendingTarget && !stageAllows(kind, stage)) {
            return DraftChange("wrong_stage", current, reason: "action_not_allowed_at_${stage}")
        }
        let next = nextItems(items, kind, action) ?? return DraftChange("not_found", current, reason: "item_not_found")
        let list = JsonArray()
        for (item in next) {
            list.add(item)
        }
        let updated = db.json("update session_part_drafts d set items = $3::jsonb, version = d.version + 1, " +
            "last_mutation_key = $4, stage = coalesce($5, d.stage), search_started_at = case when $5::text is null then " +
            "d.search_started_at end, updated_at = now() where d.id = $1::int and d.version = $2::int and d.status = 'draft' " +
            "returning ${DRAFT_JSON}::text", [draftId.toString(), expectedVersion.toString(), list.toString(), mutationKey,
            if (kind == "set_stage") { REPAIR_DRAFT_STAGE } else { None }])
        match (updated) {
            case found: JsonObject => DraftChange("updated", found)
            case _ => DraftChange("stale", openDraft(db, sessionId), reason: "stale_version")
        }
    }
}

public func draftMutationKey(sessionId: Int64, body: JsonObject): String {
    "direct:${sessionId}:${jsonScalar(body.get("draftId"))}:${jsonScalar(body.get("expectedVersion"))}:" +
        sha256(body.toString())[..32]
}

public func readDraftCheckLog(db: Db, sessionId: Int64, draftId: Int64, localId: String): ?JsonValue {
    let rows = db.query("select coalesce(analog_check_log -> $3::text, 'null'::jsonb)::text from session_part_drafts " +
        "where id = $1::int and session_id = $2::int", [draftId.toString(), sessionId.toString(), localId])
    if (rows.isEmpty()) {
        return None
    }
    JsonValue.fromStr(rows[0] ?? "null")
}

public func decideSessionPart(db: Db, events: Events, sessionId: Int64, itemId: Int64, action: String,
    mutationKey: String): JsonObject {
    if (SEARCH_DECISIONS.contains(action)) {
        throw sourcingMoved()
    }
    let decision = PART_DECISIONS |> filter { d: (String, String, String, String) => d[0] == action } |>
        first<(String, String, String, String)>
    let (_, from, to, eventType) = decision ?? throw workspaceError(400, "invalid_request", "Invalid request")
    if (!isSubmissionKey(mutationKey)) {
        throw workspaceError(400, "invalid_request", "Invalid request")
    }
    let result = db.transaction<JsonObject> {
        if (!requireActiveSession(db, sessionId)) {
            throw workspaceError(404, "not_found", "Not found")
        }
        let proposal = objectAt(db.json("select jsonb_build_object('status', p.status, 'draftId', p.draft_id, 'name', " +
            "p.part_name, 'user', s.user_id)::text from session_part_proposals p join live_sessions s on s.id = p.session_id " +
            "where p.id = $1::int and p.session_id = $2::int for update of p", [itemId.toString(), sessionId.toString()]))
        let status = jsonText(proposal, "status")
        if (status == "") {
            throw workspaceError(404, "not_found", "Not found")
        }
        if (status == to) {
            return jsonOf([("status", JsonString("replayed"))])
        }
        if (status != from) {
            throw workspaceError(409, "decision_rejected", "Решение не подходит к текущему состоянию детали",
                details: jsonOf([("currentStatus", JsonString(status))]))
        }
        appendSessionEvent(db, sessionId, "admin", eventType, jsonOf([("proposalId", proposal.get("draftId").getOrThrow()),
            ("itemId", JsonInt(itemId)), ("partName", JsonString(jsonText(proposal, "name")))]),
            externalEventId: "parts-admin:${mutationKey}")
        db.query("update session_part_proposals set status = $2, decision_pending_at = null, pending_reason = null, " +
            "updated_at = now() where id = $1::int", [itemId.toString(), to])
        jsonOf([("status", JsonString("applied")), ("user", proposal.get("user") ?? JsonNull()),
            ("partName", JsonString(jsonText(proposal, "name")))])
    }
    var notified = false
    if (jsonText(result, "status") == "applied" && action == "mark_reusable") {
        if (let Some(userId) <- integer(result, "user")) {
            let partName = jsonText(result, "partName")
            notified = notifyCustomer(db, events, userId, CustomerNotification("live_session", sessionId,
                "part_reusable_${itemId}", "Старая деталь подходит",
                "Мастер проверил старую деталь «${partName}»: её можно использовать дальше, покупать новую не нужно.", "sessions"))
        }
    }
    jsonOf([("status", result.get("status").getOrThrow()), ("action", JsonString(action)), ("sessionId", JsonInt(sessionId)),
        ("itemId", JsonInt(itemId)), ("clientNotified", JsonBool(notified))])
}

public class SessionPartsRoutes {
    public SessionPartsRoutes(let db: Db, let auth: Auth, let events: Events) {}

    public func register(router: Router): Unit {
        router.get("/api/admin/sessions/:id/parts/draft", draft)
        router.patch("/api/admin/sessions/:id/parts/draft", mutate)
        router.post("/api/admin/sessions/:id/parts/decisions", decide)
        router.get("/api/admin/sessions/:id/parts/check-log", checkLog)
        router.post("/api/admin/sessions/:id/parts/curate", moved)
        router.post("/api/admin/sessions/:id/parts/send", moved)
        router.post("/api/admin/sessions/:id/parts/must-buy/send", moved)
    }

    func sessionId(request: Request): Int64 {
        auth.requireAdmin(request)
        positiveId(request.param("id")) ?? throw workspaceError(400, "invalid_request", "Invalid request")
    }

    func moved(request: Request): Response {
        auth.requireAdmin(request)
        throw sourcingMoved()
    }

    func draft(request: Request): Response {
        let found = loadPartDraft(db, sessionId(request)) ?? throw workspaceError(404, "not_found", "Not found")
        ok(jsonOf([("draft", found)]))
    }

    func mutate(request: Request): Response {
        let id = sessionId(request)
        let body = request.json()
        let draftId = integer(body, "draftId") ?? throw workspaceError(400, "invalid_request", "Invalid request")
        let version = integer(body, "expectedVersion") ?? throw workspaceError(400, "invalid_request", "Invalid request")
        let action = jsonCopy(body)
        action.put("type", body.get("action") ?? JsonString(""))
        let change = mutatePartDraft(db, id, draftId, version, draftMutationKey(id, body), action)
        match (change.outcome) {
            case "not_found" => throw workspaceError(404, "not_found", "Not found")
            case "stale" | "wrong_stage" =>
                ok(jsonOf([("outcome", JsonString(change.outcome)), ("reason", JsonString(change.reason)),
                    ("draft", change.draft)]), status: 409)
            case _ =>
                events.publish("session.updated", id)
                ok(jsonOf([("draft", change.draft)]))
        }
    }

    func decide(request: Request): Response {
        let id = sessionId(request)
        let body = request.json()
        let itemId = integer(body, "itemId") ?? throw workspaceError(400, "invalid_request", "Invalid request")
        let result = decideSessionPart(db, events, id, itemId, jsonText(body, "action"), jsonText(body, "mutationKey"))
        events.publish("session.updated", id)
        ok(result)
    }

    func checkLog(request: Request): Response {
        let id = sessionId(request)
        let draftId = positiveId(request.query("draftId") ?? "") ?? throw workspaceError(400, "invalid_request", "Invalid request")
        let localId = request.query("localId") ?? ""
        if (localId == "" || localId.size > MAX_LOCAL_ID) {
            throw workspaceError(400, "invalid_request", "Invalid request")
        }
        let log = readDraftCheckLog(db, id, draftId, localId) ?? throw workspaceError(404, "not_found", "Not found")
        ok(jsonOf([("log", log)]))
    }
}
