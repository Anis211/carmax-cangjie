package carmax_server.services

import std.collection.*
import stdx.crypto.crypto.*
import stdx.crypto.digest.*
import stdx.encoding.hex.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.models.*
import carmax_server.storage.*
import carmax_server.util.*

const OTP_TTL = "5 minutes"
const OTP_MAX_ATTEMPTS = 5
const OTP_RESEND_COOLDOWN = "60 seconds"
const OTP_MAX_CODES_PER_HOUR = 5
const OTP_DIGITS = 6
const OTP_RANGE: UInt32 = 1_000_000
const SESSION_TTL = "7 days"
const TOKEN_BYTES: Int32 = 32
const MIN_ADMIN_KEY_BYTES = 16
const MAX_ADMIN_KEY_LENGTH = 512
const MAX_ADMIN_KEY_FAILURES = 5
const NAME_MIN_LENGTH = 2
const NAME_MAX_LENGTH = 80

const INVALID_PHONE = "Enter a valid phone number."
const INVALID_CODE = "Incorrect verification code."
const EXPIRED_CODE = "This verification code has expired."
const NO_CODE = "Request a new verification code to continue."
const TOO_MANY_ATTEMPTS = "Too many attempts. Please request another code."
const RESEND_COOLDOWN = "Please wait before requesting another verification code."
const RATE_LIMITED = "Too many attempts. Please try again in a few minutes."
const UNAUTHENTICATED = "You need to sign in to access this page."

public class Session {
    Session(public let user: User, public let admin: Bool, let tokenHash: String, let adminKeyFailures: Int64) {}
}

public class Auth {
    let db: Db
    let users: PgRepository<User>
    let adminPhones: Array<String>
    let adminKey: ?String
    let random = SecureRandom()

    public init(db: Db, adminPhones: String, adminKey: ?String) {
        this.db = db
        this.users = PgRepository<User>(db)
        this.adminPhones = adminPhones.split(",").map { phone => normalizePhone(phone) ?? "" }
        this.adminKey = match (adminKey) {
            case Some(key) where key.size >= MIN_ADMIN_KEY_BYTES => key
            case _ => None
        }
    }

    public func register(router: Router): Unit {
        router.post("/api/auth/send-code", sendCode)
        router.post("/api/auth/verify-code", verifyCode)
        router.get("/api/auth/me", me)
        router.post("/api/auth/logout", logout)
        router.post("/api/auth/admin-key", elevate)
    }

    public func session(request: Request): ?Session {
        let token = request.bearerToken() ?? return None
        let tokenHash = sha256(token)
        let found = db.json("select json_build_object('user', row_to_json(u), 'admin', s.admin, " +
            "'failures', s.admin_key_failures)::text from auth_sessions s join users u on u.id = s.user_id " +
            "where s.token_hash = $1 and s.expires_at > now()", [tokenHash])
        if (found is JsonNull) {
            return None
        }
        let row = found.asObject()
        Session(User(row.get("user").getOrThrow().asObject()), row.get("admin").getOrThrow().asBool().getValue(),
            tokenHash, row.get("failures").getOrThrow().asInt().getValue())
    }

    public func requireUser(request: Request): User {
        (session(request) ?? throw ApiError(401, UNAUTHENTICATED)).user
    }

    public func isAdminPhone(phone: String): Bool {
        phone != "" && adminPhones.contains(phone)
    }

    func sendCode(request: Request): Response {
        let phone = normalizePhone(text(request.json(), "phone")) ?? throw ApiError(400, INVALID_PHONE)
        let window = db.json("select json_build_object(" +
            "'cooldown', coalesce(ceil(extract(epoch from max(created_at) + interval '${OTP_RESEND_COOLDOWN}' - now())), 0)::int, " +
            "'sent', count(*), 'reopens', coalesce(ceil(extract(epoch from min(created_at) + interval '1 hour' - now())), 0)::int" +
            ")::text from otp_codes where phone = $1 and created_at > now() - interval '1 hour'", [phone]).asObject()
        let cooldown = window.get("cooldown").getOrThrow().asInt().getValue()
        if (cooldown > 0) {
            throw ApiError(429, RESEND_COOLDOWN, data: jsonOf([("retry_after_seconds", JsonInt(cooldown))]))
        }
        if (window.get("sent").getOrThrow().asInt().getValue() >= OTP_MAX_CODES_PER_HOUR) {
            throw ApiError(429, RATE_LIMITED, data: jsonOf([("retry_after_seconds", window.get("reopens").getOrThrow())]))
        }
        let code = (random.nextUInt32() % OTP_RANGE).toString().padStart(OTP_DIGITS, padding: "0")
        db.query("delete from otp_codes where expires_at < now() - interval '1 day'", [])
        let expiresAt = db.json("insert into otp_codes (phone, code_hash, expires_at) " +
            "values ($1, $2, now() + interval '${OTP_TTL}') returning to_json(expires_at)::text",
            [phone, sha256("${phone}:${code}")])
        println("verification code for ${phone}: ${code}")
        ok(jsonOf([("channel", JsonString("phone")), ("sent_to", JsonString(maskPhone(phone))),
            ("expires_at", expiresAt)]))
    }

    func verifyCode(request: Request): Response {
        let body = request.json()
        let phone = normalizePhone(text(body, "phone")) ?? throw ApiError(400, INVALID_PHONE)
        let code = text(body, "code")
        if (code.size != OTP_DIGITS || !(code.toRuneArray() |> all { c: Rune => c.isAsciiNumber() })) {
            throw ApiError(400, INVALID_CODE)
        }
        let attempt = db.json("with latest as (select id from otp_codes where phone = $1 and consumed_at is null " +
            "order by id desc limit 1) update otp_codes o set attempts = o.attempts + " +
            "case when o.code_hash = $2 then 0 else 1 end from latest where o.id = latest.id " +
            "and o.expires_at > now() and o.attempts < ${OTP_MAX_ATTEMPTS} returning json_build_object(" +
            "'id', o.id, 'valid', o.code_hash = $2, 'attempts', o.attempts)::text", [phone, sha256("${phone}:${code}")])
        if (attempt is JsonNull) {
            throw ApiError(400, explainMissingCode(phone))
        }
        let result = attempt.asObject()
        if (!result.get("valid").getOrThrow().asBool().getValue()) {
            let remaining = OTP_MAX_ATTEMPTS - result.get("attempts").getOrThrow().asInt().getValue()
            if (remaining <= 0) {
                throw ApiError(400, TOO_MANY_ATTEMPTS)
            }
            throw ApiError(400, INVALID_CODE, data: jsonOf([("attempts_remaining", JsonInt(remaining))]))
        }
        let existing = users.findBy("phone", phone)
        let created = existing.isEmpty()
        let user = if (created) { createUser(phone, text(body, "name")) } else { existing[0] }
        db.query("update otp_codes set consumed_at = now() where id = $1",
            [result.get("id").getOrThrow().asInt().getValue().toString()])
        let token = toHexString(random.nextBytes(TOKEN_BYTES))
        db.query("insert into auth_sessions (token_hash, user_id, expires_at) " +
            "values ($1, $2, now() + interval '${SESSION_TTL}')", [sha256(token), user.id.toString()])
        let admin = isAdminPhone(phone)
        ok(jsonOf([("token", JsonString(token)), ("role", JsonString(if (admin) { "admin" } else { "customer" })),
            ("admin_key_required", JsonBool(admin)), ("created", JsonBool(created)), ("user", publicUser(user))]))
    }

    func explainMissingCode(phone: String): String {
        let latest = db.json("select json_build_object('expired', expires_at <= now())::text from otp_codes " +
            "where phone = $1 and consumed_at is null order by id desc limit 1", [phone])
        if (latest is JsonNull) {
            NO_CODE
        } else if (latest.asObject().get("expired").getOrThrow().asBool().getValue()) {
            EXPIRED_CODE
        } else {
            TOO_MANY_ATTEMPTS
        }
    }

    func createUser(phone: String, rawName: String): User {
        let name = validName(rawName, data: jsonOf([("field", JsonString("name")), ("code_still_valid", JsonBool(true))]))
        let draft = User()
        draft.phone = phone
        draft.name = name
        draft.isVerified = true
        draft.chatSource = "website"
        draft.chatExternalId = "web:${phone}"
        users.insert(draft)
    }

    func me(request: Request): Response {
        match (session(request)) {
            case Some(current) => ok(jsonOf([("authenticated", JsonBool(true)), ("user", publicUser(current.user)),
                ("is_admin", JsonBool(isAdminPhone(current.user.phone))), ("admin_elevated", JsonBool(current.admin))]))
            case None => ok(jsonOf([("authenticated", JsonBool(false)), ("user", JsonNull())]))
        }
    }

    func logout(request: Request): Response {
        if (let Some(current) <- session(request)) {
            if (request.body != "" && (request.json().get("everywhere").map { v => v.toString() == "true" } ?? false)) {
                db.query("delete from auth_sessions where user_id = $1", [current.user.id.toString()])
            } else {
                db.query("delete from auth_sessions where token_hash = $1", [current.tokenHash])
            }
        }
        ok()
    }

    func elevate(request: Request): Response {
        let current = session(request) ?? throw ApiError(401, "Authentication required")
        if (!isAdminPhone(current.user.phone)) {
            throw ApiError(403, "Forbidden")
        }
        if (current.admin) {
            return ok()
        }
        let key = text(request.json(), "key")
        if (key.size == 0 || key.size > MAX_ADMIN_KEY_LENGTH) {
            throw ApiError(400, "Admin key is required")
        }
        let expected = adminKey ?? throw ApiError(503, "Authorization unavailable")
        if (current.adminKeyFailures >= MAX_ADMIN_KEY_FAILURES) {
            throw ApiError(429, "Too many attempts. Sign in again.")
        }
        if (!constantTimeEquals(sha256(key), sha256(expected))) {
            db.query("update auth_sessions set admin_key_failures = admin_key_failures + 1 where token_hash = $1",
                [current.tokenHash])
            throw ApiError(401, "Invalid admin key")
        }
        db.query("update auth_sessions set admin = true where token_hash = $1", [current.tokenHash])
        ok()
    }
}

public func publicUser(user: User): JsonValue {
    jsonOf([("id", JsonInt(user.id)), ("name", JsonString(user.name)), ("phone", JsonString(user.phone)),
        ("email", user.email.map { e => JsonString(e) } ?? JsonNull()), ("phone_verified", JsonBool(user.isVerified))])
}

func sha256(text: String): String {
    let digest = SHA256()
    digest.write(text.toArray())
    toHexString(digest.finish())
}

func constantTimeEquals(left: String, right: String): Bool {
    let a = left.toArray()
    let b = right.toArray()
    var difference = a.size ^ b.size
    for (i in 0..min(a.size, b.size)) {
        difference |= Int64(a[i] ^ b[i])
    }
    difference == 0
}

public func validName(raw: String, data!: JsonObject = jsonOf([("field", JsonString("name"))])): String {
    let name = normalizeName(raw)
    let length = name.toRuneArray().size
    if (length < NAME_MIN_LENGTH || length > NAME_MAX_LENGTH) {
        throw ApiError(400, "Please enter your name (${NAME_MIN_LENGTH} to ${NAME_MAX_LENGTH} characters).", data: data)
    }
    name
}

public func normalizeName(input: String): String {
    let result = StringBuilder()
    var pendingSpace = false
    for (c in input.toRuneArray()) {
        if (c.isAsciiWhiteSpace()) {
            pendingSpace = result.size > 0
        } else {
            if (pendingSpace) {
                result.append(r' ')
                pendingSpace = false
            }
            result.append(c)
        }
    }
    result.toString()
}

public func maskPhone(phone: String): String {
    if (phone.size <= 4) {
        return "*" * phone.size
    }
    "${phone[0..2]}${"*" * max(0, phone.size - 6)}${phone[phone.size - 4..]}"
}

func text(body: JsonObject, key: String): String {
    match (body.get(key)) {
        case Some(v) where v is JsonString => v.asString().getValue()
        case _ => ""
    }
}
