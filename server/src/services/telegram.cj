package carmax_server.services

import std.collection.*
import std.convert.*
import std.env.*
import std.sync.*
import std.time.*
import stdx.encoding.base64.*
import stdx.encoding.hex.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.integrations.*
import carmax_server.storage.*
import carmax_server.util.*

public const TELEGRAM_WEBHOOK_PATH = "/bot-webhooks/telegram-webhook"
public const TELEGRAM_SECRET_HEADER = "x-telegram-bot-api-secret-token"
const TELEGRAM_API_BASE = "https://api.telegram.org"
const MIN_TELEGRAM_SECRET_BYTES = 16
const TELEGRAM_CALL_SECONDS = 10
const TELEGRAM_FILE_SECONDS = 30
public const MAX_TELEGRAM_FILE_BYTES = 20971520
const MAX_HISTORY_TEXT = 8000
const LINK_TOKEN_TTL_MINUTES = 10
const LINK_TOKEN_BYTES: Int32 = 32
const LINK_TOKEN_LENGTH = 43
public const LINK_START_PREFIX = "acc_"
const HISTORY_PAGE = 40
const MAX_HISTORY_PAGE = 100
const MAX_BUTTON_LABELS = 40
const MAX_BOT_ID_DIGITS = 20
const MIN_TOKEN_SECRET = 20
let SEND_METHODS = ["sendMessage", "sendPhoto", "sendDocument", "sendVoice", "sendAudio", "sendVideo", "sendMediaGroup"]
let EDIT_METHODS = ["editMessageText", "editMessageCaption", "editMessageReplyMarkup"]
let SESSION_MEDIA_TYPES = HashMap<String, Array<String>>([("photo", ["image/jpeg", "image/png", "image/webp"]),
    ("voice", ["audio/ogg", "application/ogg", "audio/x-ogg", "audio/opus", "audio/mpeg", "audio/mp4"])])
const MAX_MEDIA_STREAMS_PER_ADMIN = 2
let sessionMediaRequests = FixedWindowLimiter(30, Duration.minute)
let LINK_MESSAGES = HashMap<String, String>([
    ("invalid", "Ссылка для подключения недействительна. Откройте личный кабинет Carmax и нажмите «Подключить Telegram» ещё раз."),
    ("used", "Эта ссылка уже использована. Если нужно подключить Telegram снова, создайте новую ссылку в личном кабинете Carmax."),
    ("expired", "Срок действия ссылки истёк. Откройте личный кабинет Carmax и нажмите «Подключить Telegram» ещё раз."),
    ("identity_taken", "Этот Telegram уже подключён к другому аккаунту Carmax. Сначала отключите его в том аккаунте, затем " +
        "повторите подключение."),
    ("account_taken", "К этому аккаунту Carmax уже подключён другой Telegram. Отключите его в личном кабинете, затем повторите " +
        "подключение."),
    ("linked", "✅ Telegram подключён. Ваша переписка с Maxibot теперь видна в личном кабинете Carmax."),
    ("already", "✅ Этот Telegram уже подключён к вашему аккаунту Carmax."),
    ("cancelled", "Подключение отменено. Ничего не изменилось.")])

public class TelegramError <: Exception {
    public TelegramError(public let code: String, public let description!: String = "") {
        super(code)
    }
}

public type TelegramSend = (String, String) -> WebReply

public func telegramToken(): String {
    (getVariable("TELEGRAM_BOT_TOKEN") ?? "").trimAscii()
}

public func telegramBotId(): ?Int64 {
    let token = telegramToken()
    let colon = token.indexOf(":") ?? return None
    let digits = token[..colon]
    let secret = token[colon + 1..]
    if (digits.size == 0 || digits.size > MAX_BOT_ID_DIGITS || secret.size < MIN_TOKEN_SECRET ||
        !(digits.toRuneArray() |> all { c: Rune => c.isAsciiNumber() }) ||
        !(secret.toRuneArray() |> all { c: Rune => c.isAsciiLetter() || c.isAsciiNumber() || c == r'_' || c == r'-' })) {
        return None
    }
    Int64.tryParse(digits).flatMap { id: Int64 => if (id > 0) { id } else { None } }
}

public func telegramSecretValid(provided: String): Bool {
    let secret = getVariable("TELEGRAM_WEBHOOK_SECRET") ?? ""
    secret.size >= MIN_TELEGRAM_SECRET_BYTES && provided != "" && constantTimeEquals(sha256(provided), sha256(secret))
}

func defaultTelegramSend(url: String, body: String): WebReply {
    post(url, "application/json", body, timeout: Duration.second * TELEGRAM_CALL_SECONDS)
}

public class TelegramApi {
    public TelegramApi(let db: Db, let send!: TelegramSend = defaultTelegramSend,
        let fetch!: (String, Int64) -> WebBytes = { url: String, maxBytes: Int64 =>
            getBytes(url, [], maxBytes, Duration.second * TELEGRAM_FILE_SECONDS) }) {}

    public func call(method: String, payload: JsonObject): JsonValue {
        let token = telegramToken()
        if (token == "") {
            throw TelegramError("TELEGRAM_BOT_TOKEN_MISSING")
        }
        let reply = try {
            send("${TELEGRAM_API_BASE}/bot${token}/${method}", payload.toString())
        } catch (e: Exception) {
            recordBotCall(db, method, payload, None)
            throw TelegramError("TELEGRAM_TRANSPORT_FAILED")
        }
        let parsed = try { objectAt(JsonValue.fromStr(reply.body)) } catch (e: Exception) { JsonObject() }
        if (!reply.ok || !jsonTruthy(parsed.get("ok"))) {
            recordBotCall(db, method, payload, None)
            throw TelegramError("TELEGRAM_HTTP_${reply.status}", description: jsonText(parsed, "description"))
        }
        let result = parsed.get("result") ?? JsonNull()
        recordBotCall(db, method, payload, result)
        result
    }

    public func file(fileId: String, maxBytes: Int64): WebBytes {
        let meta = objectAt(call("getFile", jsonOf([("file_id", JsonString(fileId))])))
        let path = jsonText(meta, "file_path")
        if (path == "" || path.contains("..")) {
            throw TelegramError("TELEGRAM_FILE_UNAVAILABLE")
        }
        let bytes = fetch("${TELEGRAM_API_BASE}/file/bot${telegramToken()}/${path}", maxBytes + 1)
        if (bytes.status < 200 || bytes.status >= 300 || bytes.bytes.isEmpty()) {
            throw TelegramError("TELEGRAM_FILE_UNAVAILABLE")
        }
        if (bytes.bytes.size > maxBytes) {
            throw TelegramError("TELEGRAM_FILE_TOO_LARGE")
        }
        bytes
    }

    public func tryCall(method: String, payload: JsonObject): ?JsonValue {
        try {
            call(method, payload)
        } catch (e: TelegramError) {
            eprintln("[Telegram] ${method} failed: ${e.code} ${e.description}")
            None
        }
    }
}

func clipHistory(text: String): String {
    let runes = text.toRuneArray()
    if (runes.size > MAX_HISTORY_TEXT) { "${String(runes[..MAX_HISTORY_TEXT - 1])}…" } else { text }
}

public func telegramHtmlToPlain(html: String): String {
    let out = StringBuilder()
    var inTag = false
    for (c in html.replace("<br>", "\n").replace("<br/>", "\n").toRuneArray()) {
        if (c == r'<') {
            inTag = true
        } else if (c == r'>' && inTag) {
            inTag = false
        } else if (!inTag) {
            out.append(c)
        }
    }
    out.toString().replace("&lt;", "<").replace("&gt;", ">").replace("&quot;", "\"").replace("&#39;", "'").replace("&amp;", "&")
}

func redactStart(text: String): String {
    if (!text.startsWith("/start")) {
        return text
    }
    let space = text.indexOf(" ") ?? return text
    text[..space]
}

func buttonLabels(markup: ?JsonValue): JsonValue {
    let labels = JsonArray()
    for (row in jsonArrayOf(objectAt(markup).get("inline_keyboard"))) {
        for (button in jsonArrayOf(Some(row)) where labels.size() < MAX_BUTTON_LABELS) {
            let label = jsonText(objectAt(Some(button)), "text").trimAscii()
            if (label != "") {
                labels.add(JsonString(label))
            }
        }
    }
    if (labels.size() == 0) { JsonNull() } else { labels }
}

func fileRef(kind: String, file: JsonObject, extra: Array<(String, JsonValue)>): JsonValue {
    if (jsonText(file, "file_id") == "") {
        return JsonNull()
    }
    let ref = jsonOf([("kind", JsonString(kind)), ("fileId", file.get("file_id").getOrThrow()), ("size", file.get("file_size") ??
        JsonNull())])
    for ((key, value) in extra) {
        ref.put(key, value)
    }
    ref
}

func messageContent(message: JsonObject): (String, String, JsonValue) {
    let caption = clipHistory(jsonText(message, "caption"))
    if (let Some(text) <- message.get("text")) {
        return ("text", clipHistory(redactStart(jsonScalar(Some(text)))), JsonNull())
    }
    let photos = jsonObjects(message.get("photo"))
    if (photos.size > 0) {
        let largest = photos[photos.size - 1]
        return ("photo", caption, fileRef("photo", largest, [("width", largest.get("width") ?? JsonNull()), ("height",
            largest.get("height") ?? JsonNull()), ("mimeType", JsonString("image/jpeg"))]))
    }
    for (kind in ["document", "voice", "audio", "video"]) {
        if (let Some(found: JsonObject) <- message.get(kind)) {
            return (kind, caption, fileRef(kind, found, [("mimeType", found.get("mime_type") ?? (if (kind == "voice") {
                JsonString("audio/ogg") } else { JsonNull() })), ("fileName", found.get("file_name") ?? JsonNull()), ("duration",
                found.get("duration") ?? JsonNull())]))
        }
    }
    if (let Some(sticker: JsonObject) <- message.get("sticker")) {
        return ("sticker", jsonText(sticker, "emoji"), JsonNull())
    }
    if (let Some(contact: JsonObject) <- message.get("contact")) {
        let digits = digitsOf(jsonText(contact, "phone_number"))
        return ("contact", if (digits.size >= 4) { "Контакт: •••${digits[digits.size - 4..]}" } else { "Контакт" }, JsonNull())
    }
    if (message.get("location").isSome()) {
        return ("location", "Геопозиция", JsonNull())
    }
    ("unsupported", caption, JsonNull())
}

func messageRow(botId: Int64, message: JsonObject, edited: Bool): ?JsonObject {
    let chat = objectAt(message.get("chat"))
    let chatId = integer(chat, "id") ?? return None
    let messageId = integer(message, "message_id") ?? return None
    let from = objectAt(message.get("from"))
    let fromBot = jsonTruthy(from.get("is_bot"))
    if (jsonText(chat, "type") != "private" || chatId <= 0 || (!fromBot && integer(from, "id") != Some(chatId))) {
        return None
    }
    let (kind, text, attachment) = messageContent(message)
    let sentAt = integer(message, "date") ?? 0
    Some(jsonOf([("botId", JsonInt(botId)), ("chatId", JsonInt(chatId)), ("userId", if (fromBot) { JsonNull() } else {
        JsonInt(chatId) }), ("messageId", JsonInt(messageId)), ("key", JsonString("m:${botId}:${chatId}:${messageId}")),
        ("direction", JsonString(if (fromBot) { "outbound" } else { "inbound" })), ("type", JsonString(kind)),
        ("text", jsonOrNull(text.emptyToNone())), ("attachment", attachment), ("buttons", buttonLabels(message.get("reply_markup"))),
        ("status", if (fromBot) { JsonString("sent") } else { JsonNull() }), ("sentAt", JsonInt(sentAt)), ("edited", JsonBool(edited))]))
}

func storeRow(db: Db, row: JsonObject, edited: Bool): Bool {
    let params: Array<?String> = [jsonScalar(row.get("botId")).emptyToNone(), jsonScalar(row.get("chatId")),
        jsonScalar(row.get("userId")).emptyToNone(), jsonScalar(row.get("messageId")).emptyToNone(), jsonText(row, "key"),
        jsonText(row, "direction"), jsonText(row, "type"), jsonText(row, "text").emptyToNone(),
        row.get("attachment").flatMap { v: JsonValue => if (v is JsonNull) { None } else { v.toString() } },
        row.get("buttons").flatMap { v: JsonValue => if (v is JsonNull) { None } else { v.toString() } },
        jsonText(row, "status").emptyToNone(), jsonScalar(row.get("sentAt"))]
    let conflict = if (edited) {
        "do update set message_type = excluded.message_type, text = excluded.text, attachment = excluded.attachment, buttons = " +
            "excluded.buttons, edited_at = now()"
    } else {
        "do nothing"
    }
    !db.query("insert into telegram_messages (bot_id, telegram_chat_id, telegram_user_id, telegram_message_id, external_key, " +
        "direction, message_type, text, attachment, buttons, delivery_status, sent_at, edited_at) values ($1::bigint, $2::bigint, " +
        "$3::bigint, $4::bigint, $5, $6, $7, $8, $9::jsonb, $10::jsonb, $11, case when $12::bigint > 0 then to_timestamp(" +
        "$12::bigint) else now() end, case when ${edited} then now() end) on conflict (external_key) ${conflict} returning id::text",
        params).isEmpty()
}

public func recordTelegramUpdate(db: Db, botId: Int64, update: JsonObject): Bool {
    let updateId = integer(update, "update_id") ?? return true
    if (db.query("insert into telegram_updates (bot_id, update_id) values ($1::bigint, $2::bigint) on conflict do nothing " +
        "returning update_id::text", [botId.toString(), updateId.toString()]).isEmpty()) {
        return false
    }
    try {
        if (let Some(message: JsonObject) <- update.get("message")) {
            if (let Some(row) <- messageRow(botId, message, false)) {
                storeRow(db, row, false)
            }
        } else if (let Some(message: JsonObject) <- update.get("edited_message")) {
            if (let Some(row) <- messageRow(botId, message, true)) {
                storeRow(db, row, true)
            }
        } else if (let Some(callback: JsonObject) <- update.get("callback_query")) {
            storeCallback(db, botId, callback)
        }
    } catch (e: Exception) {
        eprintln("[TelegramHistory] inbound write failed: ${e.message}")
    }
    true
}

func storeCallback(db: Db, botId: Int64, callback: JsonObject): Unit {
    let message = objectAt(callback.get("message"))
    let chat = objectAt(message.get("chat"))
    let chatId = match (integer(chat, "id")) {
        case Some(id) => id
        case None => return
    }
    let from = objectAt(callback.get("from"))
    if (jsonText(chat, "type") != "private" || integer(from, "id") != Some(chatId) || jsonTruthy(from.get("is_bot"))) {
        return
    }
    let data = jsonText(callback, "data")
    var pressed = "Нажата кнопка"
    for (row in jsonArrayOf(objectAt(message.get("reply_markup")).get("inline_keyboard"))) {
        for (button in jsonArrayOf(Some(row)) where jsonText(objectAt(Some(button)), "callback_data") == data) {
            pressed = jsonText(objectAt(Some(button)), "text")
        }
    }
    storeRow(db, jsonOf([("botId", JsonInt(botId)), ("chatId", JsonInt(chatId)), ("userId", JsonInt(chatId)), ("messageId",
        JsonNull()), ("key", JsonString("cb:${botId}:${jsonText(callback, "id")}")), ("direction", JsonString("inbound")),
        ("type", JsonString("button")), ("text", JsonString(clipHistory(pressed))), ("attachment", JsonNull()), ("buttons",
        JsonNull()), ("status", JsonNull()), ("sentAt", JsonInt(0))]), false)
}

public func recordBotCall(db: Db, method: String, payload: JsonObject, result: ?JsonValue): Unit {
    let botId = match (telegramBotId()) {
        case Some(id) => id
        case None => return
    }
    try {
        let chatId = integer(payload, "chat_id") ?? Int64.tryParse(jsonText(payload, "chat_id")) ?? 0
        if (SEND_METHODS.contains(method)) {
            match (result) {
                case Some(list: JsonArray) =>
                    for (item in list.getItems()) {
                        messageRow(botId, objectAt(Some(item)), false).map { row: JsonObject => storeRow(db, row, false) }
                    }
                case Some(found: JsonObject) => messageRow(botId, found, false).map { row: JsonObject => storeRow(db, row, false) }
                case _ where chatId > 0 =>
                    let text = jsonText(payload, "text").emptyToNone() ?? jsonText(payload, "caption")
                    storeRow(db, jsonOf([("botId", JsonInt(botId)), ("chatId", JsonInt(chatId)), ("userId", JsonNull()),
                        ("messageId", JsonNull()), ("key", JsonString("x:${botId}:${newKey("failed")}")), ("direction",
                        JsonString("outbound")), ("type", JsonString(if (method == "sendMessage") { "text" } else { "photo" })),
                        ("text", JsonString(clipHistory(telegramHtmlToPlain(text)))), ("attachment", JsonNull()), ("buttons",
                        JsonNull()), ("status", JsonString("failed")), ("sentAt", JsonInt(0))]), false)
                case _ => ()
            }
        } else if (EDIT_METHODS.contains(method)) {
            if (let Some(found: JsonObject) <- result) {
                messageRow(botId, found, true).map { row: JsonObject => storeRow(db, row, true) }
            }
        } else if (method == "deleteMessage" && result.isSome() && chatId > 0) {
            db.query("update telegram_messages set deleted_at = coalesce(deleted_at, now()) where external_key = $1",
                ["m:${botId}:${chatId}:${jsonScalar(payload.get("message_id"))}"])
        }
    } catch (e: Exception) {
        eprintln("[TelegramHistory] ${method} write failed: ${e.message}")
    }
}

public func telegramCustomer(db: Db, telegramUserId: Int64): ?Int64 {
    let found = db.query("select coalesce((select l.user_id from telegram_account_links l where l.telegram_user_id = $1::bigint " +
        "and l.unlinked_at is null order by l.id desc limit 1), (select u.id from users u where u.chat_source = 'telegram' and " +
        "u.chat_external_id = $1::text limit 1))::text", [telegramUserId.toString()])
    found.get(0).flatMap { v: ?String => v }.flatMap { v: String => Int64.tryParse(v) }
}

public func telegramChatOf(db: Db, userId: Int64): ?Int64 {
    let found = db.query("select coalesce((select l.telegram_chat_id from telegram_account_links l where l.user_id = $1::int and " +
        "l.unlinked_at is null order by l.id desc limit 1), (select u.chat_external_id::bigint from users u where u.id = $1::int " +
        "and u.chat_source = 'telegram' and u.chat_external_id ~ '^[1-9][0-9]{0,18}$'))::text", [userId.toString()])
    found.get(0).flatMap { v: ?String => v }.flatMap { v: String => Int64.tryParse(v) }
}

func linkTokenHash(token: String): String {
    sha256("tglink:${token}")
}

public func createLinkToken(db: Db, userId: Int64): (String, String) {
    let token = toBase64String(mediaNames.nextBytes(LINK_TOKEN_BYTES)).replace("+", "-").replace("/", "_").replace("=", "")
    let expires = db.transaction<String> {
        db.query("update telegram_link_tokens set consumed_at = now(), outcome = 'superseded' where user_id = $1::int and " +
            "consumed_at is null", [userId.toString()])
        db.query("insert into telegram_link_tokens (token_hash, user_id, expires_at) values ($1, $2::int, now() + interval " +
            "'${LINK_TOKEN_TTL_MINUTES} minutes') returning to_char(expires_at at time zone 'UTC', " +
            "'YYYY-MM-DD\"T\"HH24:MI:SS\"Z\"')", [linkTokenHash(token), userId.toString()])[0].getOrThrow()
    }
    ("${LINK_START_PREFIX}${token}", expires)
}

public func parseLinkStart(text: String): ?String {
    let trimmed = text.trimAscii()
    if (!trimmed.startsWith("/start")) {
        return None
    }
    let parts = trimmed.split(" ", removeEmpty: true)
    if (parts.size != 2 || !parts[1].startsWith(LINK_START_PREFIX)) {
        return None
    }
    let token = parts[1][LINK_START_PREFIX.size..]
    if (token.size != LINK_TOKEN_LENGTH ||
        !(token.toRuneArray() |> all { c: Rune => c.isAsciiLetter() || c.isAsciiNumber() || c == r'_' || c == r'-' })) {
        return None
    }
    token
}

func lockedToken(db: Db, column: String, value: String): JsonObject {
    objectAt(db.json("select jsonb_build_object('id', id, 'userId', user_id, 'claimedBy', claimed_by_telegram_user_id, 'state', " +
        "case when consumed_at is not null then 'used' when expires_at <= now() then 'expired' end)::text from " +
        "telegram_link_tokens where ${column} = $1 for update", [value]))
}

public func claimLinkToken(db: Db, token: String, telegramUserId: Int64): JsonObject {
    db.transaction<JsonObject> {
        let row = lockedToken(db, "token_hash", linkTokenHash(token))
        let id = integer(row, "id") ?? return jsonOf([("ok", JsonBool(false)), ("reason", JsonString("invalid"))])
        let state = jsonText(row, "state")
        if (state == "expired") {
            db.query("update telegram_link_tokens set consumed_at = now(), outcome = 'expired' where id = $1::int", [id.toString()])
        }
        if (state != "") {
            return jsonOf([("ok", JsonBool(false)), ("reason", JsonString(state))])
        }
        match (integer(row, "claimedBy")) {
            case Some(other) where other != telegramUserId => return jsonOf([("ok", JsonBool(false)), ("reason", JsonString("invalid"))])
            case None => db.query("update telegram_link_tokens set claimed_by_telegram_user_id = $2::bigint, claimed_at = now() " +
                "where id = $1::int", [id.toString(), telegramUserId.toString()])
            case _ => ()
        }
        let account = objectAt(db.json("select jsonb_build_object('name', name, 'phone', phone)::text from users where id = $1::int",
            [jsonScalar(row.get("userId"))]))
        let digits = digitsOf(jsonText(account, "phone"))
        let masked = if (digits.size >= 4) { "+${digits[..1]} ••• ••• ${digits[digits.size - 4..digits.size - 2]} " +
            "${digits[digits.size - 2..]}" } else { "" }
        let label = [jsonText(account, "name").trimAscii(), masked] |> filter { s: String => s != "" } |> collectArray
        jsonOf([("ok", JsonBool(true)), ("tokenId", JsonInt(id)), ("accountLabel", JsonString(if (label.isEmpty()) {
            "ваш аккаунт" } else { String.join(label, delimiter: ", ") }))])
    }
}

public func confirmLink(db: Db, tokenId: Int64, botId: Int64, telegramUserId: Int64, chatId: Int64, firstName: String): JsonObject {
    let refused = { reason: String => jsonOf([("ok", JsonBool(false)), ("reason", JsonString(reason))]) }
    if (telegramUserId != chatId || telegramUserId <= 0) {
        return refused("invalid")
    }
    db.transaction<JsonObject> {
        let row = lockedToken(db, "id::text", tokenId.toString())
        if (integer(row, "id").isNone()) {
            return refused("invalid")
        }
        if (jsonText(row, "state") != "") {
            return refused(jsonText(row, "state"))
        }
        if (integer(row, "claimedBy") != Some(telegramUserId)) {
            return refused("invalid")
        }
        let userId = integer(row, "userId").getOrThrow()
        db.query("select pg_advisory_xact_lock(hashtext($1))::text", ["tglink:${botId}:${telegramUserId}"])
        db.query("select pg_advisory_xact_lock(hashtext($1))::text", ["tglink-acct:${botId}:${userId}"])
        let consume = { outcome: String => db.query("update telegram_link_tokens set consumed_at = now(), outcome = $2 where " +
            "id = $1::int", [tokenId.toString(), outcome]) }
        let active = jsonObjects(db.json("select coalesce(jsonb_agg(jsonb_build_object('user', user_id, 'telegram', " +
            "telegram_user_id)), '[]')::text from telegram_account_links where bot_id = $1::bigint and unlinked_at is null and " +
            "(telegram_user_id = $2::bigint or user_id = $3::int)", [botId.toString(), telegramUserId.toString(),
            userId.toString()]))
        if (active |> any { l: JsonObject => integer(l, "user") == Some(userId) && integer(l, "telegram") == Some(telegramUserId) }) {
            consume("linked")
            return jsonOf([("ok", JsonBool(true)), ("userId", JsonInt(userId)), ("already", JsonBool(true))])
        }
        if (active |> any { l: JsonObject => integer(l, "telegram") == Some(telegramUserId) }) {
            consume("conflict")
            return refused("identity_taken")
        }
        if (!active.isEmpty()) {
            consume("conflict")
            return refused("account_taken")
        }
        db.query("insert into telegram_account_links (user_id, bot_id, telegram_user_id, telegram_chat_id, telegram_first_name) " +
            "values ($1::int, $2::bigint, $3::bigint, $4::bigint, left($5, 64))", [userId.toString(), botId.toString(),
            telegramUserId.toString(), chatId.toString(), firstName.emptyToNone()])
        consume("linked")
        jsonOf([("ok", JsonBool(true)), ("userId", JsonInt(userId)), ("already", JsonBool(false))])
    }
}

public func cancelLinkToken(db: Db, tokenId: Int64, telegramUserId: Int64): Bool {
    db.transaction<Bool> {
        let row = lockedToken(db, "id::text", tokenId.toString())
        if (integer(row, "id").isNone() || jsonText(row, "state") != "" || integer(row, "claimedBy") != Some(telegramUserId)) {
            return false
        }
        db.query("update telegram_link_tokens set consumed_at = now(), outcome = 'cancelled' where id = $1::int", [tokenId.toString()])
        true
    }
}

public func activeTelegramLink(db: Db, userId: Int64, botId: Int64): ?JsonObject {
    match (db.json("select to_jsonb(l)::text from telegram_account_links l where l.user_id = $1::int and l.bot_id = $2::bigint and " +
        "l.unlinked_at is null order by l.id desc limit 1", [userId.toString(), botId.toString()])) {
        case found: JsonObject => found
        case _ => None
    }
}

public func unlinkTelegram(db: Db, userId: Int64, botId: Int64): Bool {
    let updated = db.query("update telegram_account_links set unlinked_at = now(), unlink_reason = 'customer' where user_id = " +
        "$1::int and bot_id = $2::bigint and unlinked_at is null returning id::text", [userId.toString(), botId.toString()])
    db.query("update telegram_link_tokens set consumed_at = now(), outcome = 'superseded' where user_id = $1::int and " +
        "consumed_at is null", [userId.toString()])
    !updated.isEmpty()
}

func callbackParts(data: String): ?(String, Int64) {
    let parts = data.split(":")
    if (parts.size != 3 || parts[0] != "tlk" || (parts[1] != "y" && parts[1] != "n")) {
        return None
    }
    positiveId(parts[2]).map { id: Int64 => (parts[1], id) }
}

public func isAccountLinkUpdate(update: JsonObject): Bool {
    match (update.get("message")) {
        case Some(message: JsonObject) => parseLinkStart(jsonText(message, "text")).isSome()
        case _ => callbackParts(jsonText(objectAt(objectAt(Some(update)).get("callback_query")), "data")).isSome()
    }
}

public func handleAccountLinkUpdate(db: Db, api: TelegramApi, events: Events, update: JsonObject): String {
    let botId = telegramBotId() ?? return "unconfigured"
    if (let Some(message: JsonObject) <- update.get("message")) {
        let chatId = integer(objectAt(message.get("chat")), "id") ?? 0
        let from = objectAt(message.get("from"))
        if (jsonText(objectAt(message.get("chat")), "type") != "private" || jsonTruthy(from.get("is_bot")) ||
            integer(from, "id") != Some(chatId)) {
            return "not_private"
        }
        let claim = claimLinkToken(db, parseLinkStart(jsonText(message, "text")).getOrThrow(), chatId)
        if (!jsonTruthy(claim.get("ok"))) {
            api.tryCall("sendMessage", jsonOf([("chat_id", JsonInt(chatId)), ("text", JsonString(LINK_MESSAGES.get(jsonText(claim,
                "reason")) ?? LINK_MESSAGES["invalid"]))]))
            return "claim_${jsonText(claim, "reason")}"
        }
        let tokenId = jsonScalar(claim.get("tokenId"))
        api.tryCall("sendMessage", jsonOf([("chat_id", JsonInt(chatId)), ("text", JsonString("Подключить этот Telegram к аккаунту " +
            "Carmax (${jsonText(claim, "accountLabel")})?\n\nПосле подключения ваша переписка с Maxibot будет видна в этом " +
            "аккаунте. Отключить можно в любой момент в личном кабинете.")), ("reply_markup", inlineKeyboard([[("✅ Подключить",
            "tlk:y:${tokenId}"), ("Отмена", "tlk:n:${tokenId}")]]))]))
        return "confirmation_requested"
    }
    let callback = objectAt(update.get("callback_query"))
    let (decision, tokenId) = callbackParts(jsonText(callback, "data")).getOrThrow()
    let message = objectAt(callback.get("message"))
    let chatId = integer(objectAt(message.get("chat")), "id") ?? 0
    let fromId = integer(objectAt(callback.get("from")), "id") ?? -1
    api.tryCall("answerCallbackQuery", jsonOf([("callback_query_id", callback.get("id") ?? JsonString(""))]))
    if (fromId != chatId) {
        return "not_private"
    }
    let settle = { text: String =>
        let edited = integer(message, "message_id").flatMap { id: Int64 => api.tryCall("editMessageText", jsonOf([("chat_id",
            JsonInt(chatId)), ("message_id", JsonInt(id)), ("text", JsonString(text)), ("reply_markup", inlineKeyboard([]))])) }
        if (edited.isNone()) {
            api.tryCall("sendMessage", jsonOf([("chat_id", JsonInt(chatId)), ("text", JsonString(text))]))
        }
    }
    if (decision == "n") {
        let cancelled = cancelLinkToken(db, tokenId, fromId)
        settle(LINK_MESSAGES[if (cancelled) { "cancelled" } else { "used" }])
        return if (cancelled) { "cancelled" } else { "cancel_refused" }
    }
    let result = confirmLink(db, tokenId, botId, fromId, chatId, jsonText(objectAt(callback.get("from")), "first_name"))
    if (!jsonTruthy(result.get("ok"))) {
        settle(LINK_MESSAGES.get(jsonText(result, "reason")) ?? LINK_MESSAGES["invalid"])
        return "confirm_${jsonText(result, "reason")}"
    }
    let already = jsonTruthy(result.get("already"))
    settle(LINK_MESSAGES[if (already) { "already" } else { "linked" }])
    events.publish("customer.updated", integer(result, "userId") ?? 0)
    if (already) { "already_linked" } else { "linked" }
}

public func inlineKeyboard(rows: Array<Array<(String, String)>>): JsonObject {
    let keyboard = JsonArray()
    for (row in rows) {
        let buttons = JsonArray()
        for ((label, data) in row) {
            buttons.add(jsonOf([("text", JsonString(label)), ("callback_data", JsonString(data))]))
        }
        keyboard.add(buttons)
    }
    jsonOf([("inline_keyboard", keyboard)])
}

let HISTORY_JSON = "jsonb_build_object('id', m.id, 'role', case when m.direction = 'inbound' then 'customer' else 'bot' end, " +
    "'type', m.message_type, 'text', coalesce(m.text, ''), 'attachment', case when m.attachment ? 'kind' then " +
    "m.attachment || jsonb_build_object('url', '/api/account/telegram/attachments/' || m.id) end, 'buttons', " +
    "coalesce(m.buttons, '[]'), 'status', case when m.direction = 'outbound' then coalesce(m.delivery_status, 'sent') end, " +
    "'sentAt', m.sent_at, 'editedAt', m.edited_at)"

public func telegramHistory(db: Db, userId: Int64, botId: Int64, before: ?Int64, after: ?Int64, limit: Int64): ?JsonObject {
    let link = activeTelegramLink(db, userId, botId) ?? return None
    let size = if (limit > 0) { min(limit, MAX_HISTORY_PAGE) } else { HISTORY_PAGE }
    let chat = jsonScalar(link.get("telegram_chat_id"))
    let rows = jsonObjects(db.json("select coalesce(jsonb_agg(x.json order by x.id), '[]')::text from (select m.id, ${HISTORY_JSON} " +
        "as json from telegram_messages m where m.telegram_chat_id = $1::bigint and m.bot_id = $2::bigint and m.deleted_at is null " +
        "and ($3::int is null or m.id < $3::int) and ($4::int is null or m.id > $4::int) order by case when $4::int is null then " +
        "-m.id else m.id end limit ${size + 1}) x", [chat, botId.toString(), before.map { v: Int64 => v.toString() },
        after.map { v: Int64 => v.toString() }]))
    let more = rows.size > size
    let page = JsonArray()
    let kept = if (more) { if (after.isSome()) { rows.toArray()[..size] } else { rows.toArray()[1..] } } else { rows.toArray() }
    for (row in kept) {
        page.add(row)
    }
    let unread = db.query("select count(*)::text from telegram_messages where telegram_chat_id = $1::bigint and bot_id = " +
        "$2::bigint and deleted_at is null and direction = 'outbound' and id > $3::int", [chat, botId.toString(),
        jsonScalar(link.get("last_read_message_id"))])[0] ?? "0"
    Some(jsonOf([("messages", page), ("hasMoreBefore", if (after.isSome()) { JsonNull() } else { JsonBool(more) }),
        ("hasMoreAfter", if (after.isSome()) { JsonBool(more) } else { JsonNull() }), ("unread", JsonInt(Int64.parse(unread)))]))
}

public class TelegramAccountRoutes {
    let linkLimiter = FixedWindowLimiter(6, Duration.minute * 10)
    let mediaLock = Mutex()
    let mediaStreams = HashMap<Int64, Int64>()

    public TelegramAccountRoutes(let db: Db, let auth: Auth, let api: TelegramApi) {}

    public func register(router: Router): Unit {
        router.get("/api/account/telegram", status)
        router.post("/api/account/telegram", link)
        router.delete("/api/account/telegram", unlink)
        router.get("/api/account/telegram/messages", messages)
        router.post("/api/account/telegram/messages", markRead)
        router.get("/api/account/telegram/attachments/:id", attachment)
        router.get("/api/admin/sessions/:id/media/:eventId", sessionMedia)
        router.post("/api/chat/send-message", sendChatMessage)
    }

    func sendChatMessage(request: Request): Response {
        auth.requireAdmin(request)
        let body = request.json()
        let message = jsonText(body, "message").trimAscii()
        let chatId = integer(body, "chatId") ?? Int64.tryParse(jsonText(body, "chatId")) ?? 0
        if (chatId <= 0 || message == "") {
            return fail(400, "User ID and a Text Message is required")
        }
        try {
            api.call("sendMessage", jsonOf([("chat_id", JsonInt(chatId)), ("text", JsonString(strikeToHtml(message))),
                ("parse_mode", JsonString("HTML"))]))
        } catch (e: TelegramError) {
            return fail(502, "Telegram did not accept the message")
        }
        db.query("insert into chat_messages (chat_id, text, role) select id, $2, 'assistant' from chats where source = 'website' " +
            "and external_id = $1", ["${TELEGRAM_CHAT_PREFIX}${chatId}", message])
        ok(jsonOf([("message", JsonString("Message was Sent!"))]))
    }

    func sessionMedia(request: Request): Response {
        let admin = auth.requireAdmin(request).user.id
        if (let Some(retry) <- sessionMediaRequests.check("media:${admin}")) {
            return fail(429, "Too many requests", data: jsonOf([("retry_after_seconds", JsonInt(retry))]))
        }
        let sessionId = positiveId(request.param("id")) ?? return fail(404, "Not found")
        let eventId = positiveId(request.param("eventId")) ?? return fail(404, "Not found")
        let event = objectAt(db.json("select jsonb_build_object('type', type, 'fileId', payload->>'fileId')::text from " +
            "session_events where id = $1::int and session_id = $2::int", [eventId.toString(), sessionId.toString()]))
        let allowed = SESSION_MEDIA_TYPES.get(jsonText(event, "type")) ?? return fail(404, "Not found")
        let fileId = jsonText(event, "fileId")
        if (fileId == "") {
            return fail(404, "Not found")
        }
        var acquired = false
        synchronized(mediaLock) {
            let active = mediaStreams.get(admin) ?? 0
            if (active < MAX_MEDIA_STREAMS_PER_ADMIN) {
                mediaStreams[admin] = active + 1
                acquired = true
            }
        }
        if (!acquired) {
            return fail(429, "Too many concurrent media requests", data: jsonOf([("retry_after_seconds", JsonInt(1))]))
        }
        try {
            let file = api.file(fileId, MAX_TELEGRAM_FILE_BYTES)
            let mimeType = file.contentType.split(";")[0].trimAscii().toAsciiLower()
            if (!allowed.contains(mimeType)) {
                return fail(502, "Media unavailable")
            }
            Response(200, file.bytes, [("Content-Type", mimeType), ("X-Content-Type-Options", "nosniff"),
                ("Cache-Control", "private, no-store")])
        } catch (e: TelegramError) {
            fail(502, "Media unavailable")
        } finally {
            synchronized(mediaLock) {
                let active = (mediaStreams.get(admin) ?? 1) - 1
                if (active <= 0) {
                    mediaStreams.remove(admin)
                } else {
                    mediaStreams[admin] = active
                }
            }
        }
    }

    func botUsername(): ?String {
        let configured = (getVariable("TELEGRAM_BOT_USERNAME") ?? "").replace("@", "").trimAscii()
        if (configured.size >= 5) {
            return configured
        }
        api.tryCall("getMe", JsonObject()).map { me: JsonValue => jsonText(objectAt(Some(me)), "username") }.flatMap {
            name: String => name.emptyToNone() }
    }

    func status(request: Request): Response {
        let user = auth.requireUser(request)
        let botId = telegramBotId() ?? return ok(jsonOf([("configured", JsonBool(false)), ("status", JsonString("unavailable"))]))
        match (activeTelegramLink(db, user.id, botId)) {
            case Some(found) =>
                let history = telegramHistory(db, user.id, botId, None, None, 1)
                ok(jsonOf([("configured", JsonBool(true)), ("status", JsonString("linked")), ("linkedAt", found.get("linked_at") ??
                    JsonNull()), ("name", found.get("telegram_first_name") ?? JsonNull()), ("unread", history.flatMap {
                    h: JsonObject => h.get("unread") } ?? JsonInt(0)), ("botUrl", jsonOrNull(botUsername().map { name: String =>
                    "https://t.me/${name}" }))]))
            case None => ok(jsonOf([("configured", JsonBool(true)), ("status", JsonString("not_linked"))]))
        }
    }

    func link(request: Request): Response {
        let user = auth.requireUser(request)
        let botId = telegramBotId() ?? return fail(503, "Telegram не настроен на сервере")
        if (let Some(retry) <- linkLimiter.check("acct:${user.id}")) {
            return fail(429, "Слишком много попыток. Попробуйте позже.", data: jsonOf([("retry_after_seconds", JsonInt(retry))]))
        }
        if (activeTelegramLink(db, user.id, botId).isSome()) {
            return fail(409, "Telegram уже подключён", data: jsonOf([("code", JsonString("already_linked"))]))
        }
        let username = botUsername() ?? return fail(503, "Не удалось связаться с Telegram. Попробуйте позже.")
        let (payload, expires) = createLinkToken(db, user.id)
        ok(jsonOf([("url", JsonString("https://t.me/${username}?start=${payload}")), ("expiresAt", JsonString(expires))]))
    }

    func unlink(request: Request): Response {
        let user = auth.requireUser(request)
        let botId = telegramBotId() ?? return fail(503, "Telegram не настроен на сервере")
        ok(jsonOf([("configured", JsonBool(true)), ("status", JsonString("not_linked")), ("unlinked", JsonBool(unlinkTelegram(db,
            user.id, botId)))]))
    }

    func messages(request: Request): Response {
        let user = auth.requireUser(request)
        let botId = telegramBotId() ?? return fail(404, "Telegram не подключён")
        let cursor = { name: String => request.query(name).flatMap { v: String => positiveId(v) } }
        let page = telegramHistory(db, user.id, botId, cursor("before"), cursor("after"), Int64.tryParse(request.query("limit") ??
            "") ?? HISTORY_PAGE) ?? return fail(404, "Telegram не подключён")
        ok(page)
    }

    func markRead(request: Request): Response {
        let user = auth.requireUser(request)
        let botId = telegramBotId() ?? return fail(404, "Telegram не подключён")
        let through = integer(request.json(), "readUpTo") ?? return fail(400, "Некорректный запрос")
        let updated = db.query("update telegram_account_links set last_read_message_id = greatest(last_read_message_id, $3::int) " +
            "where user_id = $1::int and bot_id = $2::bigint and unlinked_at is null returning id::text", [user.id.toString(),
            botId.toString(), through.toString()])
        if (updated.isEmpty()) { fail(404, "Telegram не подключён") } else { ok() }
    }

    func attachment(request: Request): Response {
        let user = auth.requireUser(request)
        let botId = telegramBotId() ?? return fail(404, "Вложение не найдено")
        let link = activeTelegramLink(db, user.id, botId) ?? return fail(404, "Вложение не найдено")
        let row = objectAt(db.json("select attachment::text from telegram_messages where id = $1::int and telegram_chat_id = " +
            "$2::bigint and bot_id = $3::bigint and deleted_at is null", [jsonScalar(Some(JsonString(request.param("id")))),
            jsonScalar(link.get("telegram_chat_id")), botId.toString()]))
        let fileId = jsonText(row, "fileId")
        if (fileId == "" || positiveId(request.param("id")).isNone()) {
            return fail(404, "Вложение не найдено")
        }
        let file = try { api.file(fileId, MAX_TELEGRAM_FILE_BYTES) } catch (e: TelegramError) {
            return fail(502, "Telegram не отдал файл. Попробуйте позже.")
        }
        let declared = jsonText(row, "mimeType").toAsciiLower()
        let inline = ["image/jpeg", "image/png", "image/webp", "audio/ogg", "audio/mpeg", "audio/mp4", "video/mp4"].contains(declared)
        Response(200, file.bytes, [("Content-Type", if (inline) { declared } else { "application/octet-stream" }),
            ("X-Content-Type-Options", "nosniff"), ("Cache-Control", "private, no-store")])
    }
}
