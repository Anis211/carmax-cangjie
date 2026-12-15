package carmax_server.services

import std.collection.*
import std.convert.*
import std.math.*
import stdx.crypto.crypto.*
import stdx.crypto.digest.*
import stdx.encoding.hex.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.integrations.*
import carmax_server.models.*
import carmax_server.storage.*
import carmax_server.util.*

const OTP_TTL = "5 minutes"
const OTP_MAX_ATTEMPTS = 5
const OTP_DIGITS = 6
const OTP_RANGE: UInt32 = 1_000_000
const SESSION_TTL = "7 days"
const TOKEN_BYTES: Int32 = 32
const MIN_ADMIN_KEY_BYTES = 16
const MAX_ADMIN_KEY_LENGTH = 512
const NAME_MIN_LENGTH = 2
const NAME_MAX_LENGTH = 80
const COOLDOWN_SECONDS = 60
const QUOTA_WINDOW_SECONDS = 900
const QUOTA_RETENTION = "1 day"
public const PHONE = "phone"
public const EMAIL = "email"
const WEBSITE = "website"
let ACCOUNT_OWNED = [("cars", "user_id"), ("reservations", "client_id"),
    ("part_orders", "user_id"), ("live_sessions", "user_id"), ("notifications", "user_id"), ("auth_sessions", "user_id")]

const NAME_REQUIRED = "Please enter your name."
const NAME_LENGTH = "Please enter your name (2 to 80 characters)."
const INVALID_EMAIL = "Enter a valid email address."
const INVALID_PHONE = "Enter a valid phone number."
const CONTACT_REQUIRED = "Enter a phone number or an email address."
const EMAIL_TAKEN = "An account with this email already exists."
const PHONE_TAKEN = "An account with this phone number already exists."
const INVALID_CODE = "Incorrect verification code."
const EXPIRED_CODE = "This verification code has expired."
const NO_CODE = "Request a new verification code to continue."
const TOO_MANY_ATTEMPTS = "Too many attempts. Please request another code."
const RESEND_COOLDOWN = "Please wait before requesting another verification code."
const RATE_LIMITED = "Too many attempts. Please try again in a few minutes."
const DELIVERY_FAILED = "We could not send your verification code right now. Please try again shortly."
const UNAUTHENTICATED = "You need to sign in to access this page."
const INVALID_CREDENTIALS = "Неверный логин или пароль"
const PASSWORD_SETUP_REQUIRED = "Придумайте пароль, чтобы завершить вход."
const PASSWORD_PURPOSE = "password"

public struct QuotaPolicy {
    QuotaPolicy(public let maxRequests: Int64, public let intervalSeconds: Int64) {}
}

public func quotaPolicies(action: String): (QuotaPolicy, QuotaPolicy) {
    match (action) {
        case "send" => (QuotaPolicy(3, 60), QuotaPolicy(10, 5))
        case "verify" => (QuotaPolicy(10, 0), QuotaPolicy(30, 0))
        case "admin_key" => (QuotaPolicy(5, 0), QuotaPolicy(20, 0))
        case "sign_in" => (QuotaPolicy(10, 0), QuotaPolicy(30, 0))
        case _ => throw IllegalArgumentException("unknown quota action ${action}")
    }
}

public struct Identifier {
    Identifier(public let channel: String, public let value: String, public let masked: String) {}

    public prop column: String {
        get() { if (channel == EMAIL) { "email" } else { "phone" } }
    }

    public prop verifiedColumn: String {
        get() { if (channel == EMAIL) { "email_verified" } else { "is_verified" } }
    }
}

public func resolveIdentifier(raw: String, channel: String): Identifier {
    let input = raw.trimAscii()
    if (input == "") {
        throw ApiError(400, CONTACT_REQUIRED, data: field("phone"))
    }
    if (channel == EMAIL || (channel != PHONE && input.contains("@"))) {
        let email = normalizeEmail(input) ?? throw ApiError(400, INVALID_EMAIL, data: field("email"))
        return Identifier(EMAIL, email, maskEmail(email))
    }
    match (normalizePhone(input)) {
        case Some(phone) => Identifier(PHONE, phone, maskPhone(phone))
        case None where channel == PHONE => throw ApiError(400, INVALID_PHONE, data: field("phone"))
        case None => throw ApiError(400, CONTACT_REQUIRED, data: field("phone"))
    }
}

func field(name: String): JsonObject {
    jsonOf([("field", JsonString(name))])
}

public class Session {
    Session(public let user: User, public let admin: Bool, let tokenHash: String) {}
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
        router.post("/api/auth/sign-in", signIn)
        router.post("/api/auth/verify-code", verifyCode)
        router.post("/api/auth/worker-activate", activateWorker)
        router.get("/api/auth/me", me)
        router.post("/api/auth/logout", logout)
        router.post("/api/auth/admin-key", elevate)
        router.post("/api/account/verify-contact", verifyContact)
    }

    public func session(request: Request): ?Session {
        let token = request.bearerToken() ?? return None
        let tokenHash = sha256(token)
        let found = db.json("select json_build_object('user', row_to_json(u), 'admin', s.admin)::text " +
            "from auth_sessions s join users u on u.id = s.user_id " +
            "where s.token_hash = $1 and s.expires_at > now()", [tokenHash])
        if (found is JsonNull) {
            return None
        }
        let row = found.asObject()
        Session(User(row.get("user").getOrThrow().asObject()), row.get("admin").getOrThrow().asBool().getValue(),
            tokenHash)
    }

    public func requireUser(request: Request): User {
        (session(request) ?? throw ApiError(401, UNAUTHENTICATED)).user
    }

    public func requireAdmin(request: Request): Session {
        let current = session(request) ?? throw ApiError(401, "Authentication required")
        if (!current.admin) {
            throw ApiError(403, "Admin key required")
        }
        current
    }

    public func adminLoginPhones(): Array<String> {
        adminPhones |> filter { phone: String => phone != "" } |> collectArray
    }

    public func isAdminPhone(phone: ?String): Bool {
        match (phone) {
            case Some(value) => value != "" && adminPhones.contains(value)
            case None => false
        }
    }

    func identifierOf(body: JsonObject): Identifier {
        let raw = [text(body, "identifier"), text(body, "phone"), text(body, "email")] |> filter { v: String => v != "" }
            |> first
        resolveIdentifier(raw ?? "", text(body, "channel"))
    }

    func consumeQuota(action: String, key: String, ip: String): Unit {
        let (byKey, byIp) = quotaPolicies(action)
        let entries = [("live:${action}:key:${sha256(key)}", byKey), ("live:${action}:ip:${sha256(ip)}", byIp)]
        let retry = db.transaction<Int64> {
            db.query("delete from otp_request_limits where updated_at < now() - interval '${QUOTA_RETENTION}'", [])
            var wait = 0
            for ((name, policy) in entries) {
                db.query("insert into otp_request_limits (key) values ($1) on conflict do nothing", [name])
                let row = db.json("select json_build_object('expired', now() - window_started_at >= " +
                    "interval '${QUOTA_WINDOW_SECONDS} seconds' or window_started_at > now(), 'count', request_count, " +
                    "'since_last', extract(epoch from now() - last_requested_at), 'window_left', " +
                    "${QUOTA_WINDOW_SECONDS} - extract(epoch from now() - window_started_at))::text " +
                    "from otp_request_limits where key = $1", [name]).asObject()
                wait = max(wait, quotaWait(row, policy))
            }
            if (wait == 0) {
                for ((name, _) in entries) {
                    db.query("update otp_request_limits set window_started_at = case when now() - window_started_at >= " +
                        "interval '${QUOTA_WINDOW_SECONDS} seconds' or window_started_at > now() then now() " +
                        "else window_started_at end, request_count = case when now() - window_started_at >= " +
                        "interval '${QUOTA_WINDOW_SECONDS} seconds' or window_started_at > now() then 1 " +
                        "else request_count + 1 end, last_requested_at = now(), updated_at = now() where key = $1",
                        [name])
                }
            }
            wait
        }
        if (retry > 0) {
            throw ApiError(429, if (action == "send" && retry <= COOLDOWN_SECONDS) { RESEND_COOLDOWN } else {
                RATE_LIMITED
            }, data: jsonOf([("retry_after_seconds", JsonInt(retry))]))
        }
    }

    func sendCode(request: Request): Response {
        let identifier = identifierOf(request.json())
        let issued = issueCode(identifier, request.ip)
        ok(jsonOf([("channel", JsonString(identifier.channel)), ("sent_to", JsonString(identifier.masked)),
            ("expires_at", issued.get("expires_at").getOrThrow())]))
    }

    func signIn(request: Request): Response {
        let body = request.json()
        let identifier = try { identifierOf(body) } catch (_: ApiError) { throw ApiError(401, INVALID_CREDENTIALS) }
        consumeQuota("sign_in", identifier.value, request.ip)
        let password = text(body, "password")
        let account = findAccount(identifier)
        let matched = passwordMatches(password, account.flatMap { user: User => passwordHashOf(user.id) })
        if (password == "" || !matched) {
            throw ApiError(401, INVALID_CREDENTIALS)
        }
        let issued = issueCode(identifier, request.ip, purpose: PASSWORD_PURPOSE, accountId: account.map { user: User => user.id })
        ok(jsonOf([("channel", JsonString(identifier.channel)), ("sent_to", JsonString(identifier.masked)),
            ("expires_at", issued.get("expires_at").getOrThrow())]))
    }

    func passwordHashOf(userId: Int64): ?String {
        match (db.json("select to_jsonb(password_hash)::text from user_passwords where user_id = $1::int", [userId.toString()])) {
            case hash: JsonString => hash.getValue()
            case _ => None
        }
    }

    func setPassword(userId: Int64, password: String): Unit {
        db.query("insert into user_passwords (user_id, password_hash) values ($1::int, $2) on conflict (user_id) do update " +
            "set password_hash = excluded.password_hash, updated_at = now()", [userId.toString(), hashPassword(password)])
        ()
    }

    func requirePassword(body: JsonObject, phone: String, email: String, hasPassword: Bool): String {
        let password = text(body, "newPassword")
        let setup = jsonOf([("field", JsonString("password")), ("code_still_valid", JsonBool(true)),
            ("password_setup", JsonString(if (hasPassword) { "reset" } else { "create" }))])
        if (password == "") {
            throw ApiError(400, PASSWORD_SETUP_REQUIRED, data: setup)
        }
        if (let Some(problem) <- validatePassword(password, phone: phone, email: email)) {
            throw ApiError(400, problem, data: setup)
        }
        password
    }

    public func issueCode(identifier: Identifier, ip: String, purpose!: String = "", accountId!: ?Int64 = None): JsonObject {
        consumeQuota("send", identifier.value, ip)
        let code = (random.nextUInt32() % OTP_RANGE).toString().padStart(OTP_DIGITS, padding: "0")
        let issued = db.transaction<JsonObject> {
            db.query("delete from otp_codes where phone = $1", [identifier.value])
            db.json("insert into otp_codes (phone, channel, code_hash, expires_at, purpose, account_id) values ($1, $2, $3, " +
                "now() + interval '${OTP_TTL}', nullif($4, ''), $5::int) returning json_build_object('id', id, 'expires_at', " +
                "expires_at)::text", [identifier.value, identifier.channel, sha256("${identifier.value}:${code}"), purpose,
                accountId.map { id: Int64 => id.toString() }]).asObject()
        }
        try {
            if (identifier.channel == EMAIL) {
                sendVerificationEmail(identifier.value, code)
            } else {
                sendVerificationSms(identifier.value, code)
            }
        } catch (e: Exception) {
            db.query("delete from otp_codes where id = $1", [issued.get("id").getOrThrow().toString()])
            eprintln("verification delivery to ${identifier.masked} failed: ${e.message}")
            throw ApiError(502, DELIVERY_FAILED)
        }
        db.query("delete from otp_codes where expires_at < now() - interval '${OTP_TTL}'", [])
        issued
    }

    func checkCode(identifier: Identifier, code: String, ip: String): String {
        checkedCode(identifier, code, ip)[0]
    }

    func checkedCode(identifier: Identifier, code: String, ip: String): (String, String, ?Int64) {
        if (code.size != OTP_DIGITS || !(code.toRuneArray() |> all { c: Rune => c.isAsciiNumber() })) {
            throw ApiError(400, INVALID_CODE)
        }
        consumeQuota("verify", identifier.value, ip)
        let (otpId, failure, remaining, granted) = db.transaction<(String, String, Int64, JsonObject)> {
            let latest = db.json("select json_build_object('id', id, 'expired', expires_at <= now(), " +
                "'attempts', attempts, 'valid', code_hash = $2, 'purpose', purpose, 'account_id', account_id)::text " +
                "from otp_codes where phone = $1 order by expires_at desc, id desc limit 1",
                [identifier.value, sha256("${identifier.value}:${code}")])
            if (latest is JsonNull) {
                return ("", NO_CODE, 0, JsonObject())
            }
            let row = latest.asObject()
            let id = row.get("id").getOrThrow().toString()
            let attempts = row.get("attempts").getOrThrow().asInt().getValue()
            if (row.get("expired").getOrThrow().asBool().getValue() || attempts >= OTP_MAX_ATTEMPTS) {
                db.query("delete from otp_codes where id = $1", [id])
                return ("", if (attempts >= OTP_MAX_ATTEMPTS) { TOO_MANY_ATTEMPTS } else { EXPIRED_CODE }, 0, JsonObject())
            }
            if (row.get("valid").getOrThrow().asBool().getValue()) {
                return (id, "", 0, row)
            }
            if (attempts + 1 >= OTP_MAX_ATTEMPTS) {
                db.query("delete from otp_codes where id = $1", [id])
                return ("", TOO_MANY_ATTEMPTS, 0, JsonObject())
            }
            db.query("update otp_codes set attempts = attempts + 1 where id = $1", [id])
            ("", INVALID_CODE, OTP_MAX_ATTEMPTS - attempts - 1, JsonObject())
        }
        if (failure == INVALID_CODE) {
            throw ApiError(400, INVALID_CODE, data: jsonOf([("attempts_remaining", JsonInt(remaining))]))
        }
        if (failure != "") {
            throw ApiError(400, failure)
        }
        (otpId, jsonText(granted, "purpose"), Int64.tryParse(jsonScalar(granted.get("account_id"))))
    }

    func finalize(otpId: String): Unit {
        db.query("delete from otp_codes where id = $1", [otpId])
    }

    func findAccount(identifier: Identifier): ?User {
        let found = users.findBy(identifier.column, identifier.value)
        if (found.isEmpty()) { None } else { found[0] }
    }

    func verifyCode(request: Request): Response {
        let body = request.json()
        let identifier = identifierOf(body)
        let newPassword = text(body, "newPassword")
        if (newPassword != "" && body.get("newPasswordConfirm").isSome() && text(body, "newPasswordConfirm") != newPassword) {
            throw ApiError(400, PASSWORD_MISMATCH, data: jsonOf([("field", JsonString("password")),
                ("code_still_valid", JsonBool(true))]))
        }
        let (otpId, purpose, codeAccount) = checkedCode(identifier, text(body, "code"), request.ip)
        let (user, created) = match (findAccount(identifier)) {
            case Some(existing) =>
                let hasPassword = passwordHashOf(existing.id).isSome()
                if (!(hasPassword && purpose == PASSWORD_PURPOSE && codeAccount == Some(existing.id))) {
                    let password = requirePassword(body, existing.phone ?? "", existing.email ?? "", hasPassword)
                    setPassword(existing.id, password)
                }
                (existing, false)
            case None =>
                let name = validName(text(body, "name"), message: NAME_REQUIRED,
                    data: jsonOf([("field", JsonString("name")), ("code_still_valid", JsonBool(true))]))
                let password = requirePassword(body, if (identifier.channel == PHONE) { identifier.value } else { "" },
                    if (identifier.channel == EMAIL) { identifier.value } else { "" }, false)
                let user = createUser(identifier, name)
                setPassword(user.id, password)
                (user, true)
        }
        finalize(otpId)
        let token = startSession(user)
        let admin = isAdminPhone(user.phone)
        let role = if (admin) { "admin" } else if (activeWorkerFor(db, user.id).isSome()) { "worker" } else { "customer" }
        ok(jsonOf([("token", JsonString(token)), ("role", JsonString(role)), ("admin_key_required", JsonBool(admin)),
            ("created", JsonBool(created)), ("user", publicUser(user))]))
    }

    func startSession(user: User): String {
        let token = toHexString(random.nextBytes(TOKEN_BYTES))
        db.query("insert into auth_sessions (token_hash, user_id, expires_at) " +
            "values ($1, $2, now() + interval '${SESSION_TTL}')", [sha256(token), user.id.toString()])
        token
    }

    func activateWorker(request: Request): Response {
        let body = request.json()
        let identifier = resolveIdentifier(text(body, "phone"), PHONE)
        let otpId = checkCode(identifier, text(body, "code"), request.ip)
        let password = requirePassword(body, identifier.value, "", false)
        let user = try {
            User(db.transaction<JsonObject> { activatePendingWorker(db, identifier.value) })
        } catch (e: ApiError) {
            finalize(otpId)
            throw e
        }
        setPassword(user.id, password)
        finalize(otpId)
        ok(jsonOf([("success", JsonBool(true)), ("token", JsonString(startSession(user))), ("role", JsonString("worker")),
            ("user", publicUser(user)), ("next", JsonString("/repair"))]))
    }

    func createUser(identifier: Identifier, name: String): User {
        let draft = User()
        if (identifier.channel == EMAIL) {
            draft.email = identifier.value
            draft.emailVerified = true
        } else {
            draft.phone = identifier.value
            draft.isVerified = true
        }
        draft.name = name
        draft.chatSource = WEBSITE
        draft.chatExternalId = "web:${identifier.value}"
        users.insert(draft)
    }

    func verifyContact(request: Request): Response {
        let user = requireUser(request)
        let body = request.json()
        let identifier = identifierOf(body)
        let otpId = checkCode(identifier, text(body, "code"), request.ip)
        if (let Some(owner) <- findAccount(identifier)) {
            if (owner.id != user.id) {
                if (!canAbsorb(user, owner, identifier)) {
                    throw ApiError(409, if (identifier.channel == EMAIL) { EMAIL_TAKEN } else { PHONE_TAKEN })
                }
                let merged = db.transaction<User> { absorb(user, owner) }
                finalize(otpId)
                return ok(jsonOf([("user", publicUser(merged)), ("merged", JsonBool(true))]))
            }
        }
        let updated = db.json("update users set ${identifier.column} = $1, ${identifier.verifiedColumn} = true, updated_at = now() " +
            "where id = $2 returning row_to_json(users)::text", [identifier.value, user.id.toString()])
        finalize(otpId)
        ok(jsonOf([("user", publicUser(User(updated.asObject())))]))
    }

    func canAbsorb(user: User, owner: User, identifier: Identifier): Bool {
        identifier.channel == PHONE && user.chatSource == WEBSITE && owner.chatSource != WEBSITE &&
            !(owner.email.isSome() && owner.emailVerified)
    }

    func absorb(user: User, owner: User): User {
        let ids: Array<?String> = [user.id.toString(), owner.id.toString()]
        db.query("update live_sessions l set car_id = kept.id from cars dropped join cars kept " +
            "on kept.vin = dropped.vin and kept.user_id = $2 where dropped.user_id = $1 and l.car_id = dropped.id", ids)
        db.query("delete from cars dropped using cars kept where dropped.user_id = $1 and kept.user_id = $2 " +
            "and kept.vin = dropped.vin", ids)
        for ((table, column) in ACCOUNT_OWNED) {
            db.query("update ${table} set ${column} = $2 where ${column} = $1", ids)
        }
        let source = User(db.json("delete from users where id = $1 returning row_to_json(users)::text",
            [user.id.toString()]).asObject())
        User(db.json("update users set name = $2, email = coalesce($3, email), " +
            "email_verified = case when $3 is null then email_verified else $4::boolean end, " +
            "city = coalesce($5, city), country = coalesce($6, country), " +
            "pinned_car_id = coalesce($7::int, pinned_car_id), is_verified = true, updated_at = now() " +
            "where id = $1 returning row_to_json(users)::text",
            [owner.id.toString(), source.name, source.email, source.emailVerified.toString(), source.city,
                source.country, source.pinnedCarId.map { id => id.toString() }]).asObject())
    }

    func me(request: Request): Response {
        match (session(request)) {
            case Some(current) => ok(jsonOf([("authenticated", JsonBool(true)), ("user", publicUser(current.user)),
                ("is_admin", JsonBool(isAdminPhone(current.user.phone))), ("admin_elevated", JsonBool(current.admin)),
                ("role", JsonString(if (activeWorkerFor(db, current.user.id).isSome()) { "worker" } else { "customer" }))]))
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
        try {
            consumeQuota("admin_key", current.user.phone ?? "", request.ip)
        } catch (e: ApiError) {
            throw ApiError(429, "Too many attempts. Try again later.", data: e.data)
        }
        let expected = adminKey ?? throw ApiError(503, "Authorization unavailable")
        if (!constantTimeEquals(sha256(key), sha256(expected))) {
            throw ApiError(401, "Invalid admin key")
        }
        db.query("update auth_sessions set admin = true where token_hash = $1", [current.tokenHash])
        ok()
    }
}

public func quotaWait(row: JsonObject, policy: QuotaPolicy): Int64 {
    if (row.get("expired").getOrThrow().asBool().getValue()) {
        return 0
    }
    let sinceLast = row.get("since_last").getOrThrow()
    if (!(sinceLast is JsonNull)) {
        let cooldown = Float64(policy.intervalSeconds) - number(row, "since_last")
        if (cooldown > 0.0) {
            return max(1, Int64(ceil(cooldown)))
        }
    }
    if (row.get("count").getOrThrow().asInt().getValue() >= policy.maxRequests) {
        return max(1, Int64(ceil(number(row, "window_left"))))
    }
    0
}

public func publicUser(user: User): JsonValue {
    jsonOf([("id", JsonInt(user.id)), ("name", JsonString(user.name)),
        ("phone", user.phone.map { p => JsonString(p) } ?? JsonNull()),
        ("email", user.email.map { e => JsonString(e) } ?? JsonNull()), ("phone_verified", JsonBool(user.isVerified)),
        ("email_verified", JsonBool(user.emailVerified)), ("city", JsonString(user.city ?? "")),
        ("country", JsonString(user.country ?? ""))])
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

public func validName(raw: String,
    message!: String = NAME_LENGTH,
    data!: JsonObject = jsonOf([("field", JsonString("name"))])): String {
    let name = normalizeName(raw)
    let length = name.toRuneArray().size
    if (length < NAME_MIN_LENGTH || length > NAME_MAX_LENGTH) {
        throw ApiError(400, message, data: data)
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
