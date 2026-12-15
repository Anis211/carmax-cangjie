package carmax_server.vendors

import std.collection.*
import std.sync.*
import std.time.*
import stdx.encoding.json.*
import carmax_server.util.*
import carmax_server.storage.*

public let AUTH_REFRESH_BUDGET = Duration.minute
let BLOCKED_COOLDOWN = Duration.minute * 5
let TRANSIENT_COOLDOWN = Duration.minute
const STILL_VALID = "> now() + interval '1 hour'"
const SHATEM_ANTIFORGERY = ".AspNetCore.Antiforgery.VyLW6ORzMgk"
const FORBIDDEN_STATUS = 403
let UNREACHABLE_MARKERS = ["timed out", "timeout", "responseneverreceived", "connectionlost", "connection lost",
    "econnrefused", "enotfound", "deadline_exceeded", "network"]
let BLOCK_MARKERS = ["ddos-guard", "__ddg"]
let FORBIDDEN_MARKERS = ["cf-ray", "access denied", "attention required"]
let TLS_TEARDOWN_MARKERS = ["unexpected_eof_while_reading", "unexpected eof", "eproto", "err_ssl_protocol_error",
    "wrong_version_number", "sslv3_alert_handshake_failure"]

struct Login {
    Login(let vendor: String, let script: String, let lockId: Int64, let attempts: Int64,
        let attemptTimeout: Duration, let retryDelay: Duration, let retryStructuredErrors: Bool) {}
}

let ROSSKO_LOGIN = Login("rossko", "rossko_auth.py", 3_030_201, 3, Duration.second * 45, Duration.second * 2, true)
let ALATRADE_LOGIN = Login("alatrade", "alatrade_auth.py", 3_030_202, 2, Duration.second * 120,
    Duration.millisecond * 1500, false)
let SHATEM_LOGIN = Login("shatem", "shatem_auth.py", 3_030_203, 3, Duration.second * 30, Duration.second * 2, true)
let AUTOTRADE_LOGIN = Login("autotrade", "autotrade_auth.py", 3_030_204, 3, Duration.second * 30,
    Duration.second * 2, true)

let pausedLogins = HashMap<String, (MonoTime, VendorError)>()
let pausedLock = Mutex()

public struct ShatemAuth {
    ShatemAuth(public let antiforgery: String, public let accessToken: String, public let refreshToken: String) {}
}

public struct AlatradeAuth {
    AlatradeAuth(public let ci: String, public let rem: String) {}
}

public func rosskoAuth(db: Db, forceRefresh!: Bool = false, budget!: Duration = AUTH_REFRESH_BUDGET): String {
    if (!forceRefresh) {
        if (let Some(auth) <- cachedSession(db,
            "select auth_value from (select * from rossko_auth order by id limit 1) a where auth_value <> '' and auth_expires ${STILL_VALID}")) {
            return auth
        }
    }
    let auth = runLogin(ROSSKO_LOGIN, budget, []) { stdout: String =>
        let parsed = objectOf(stdout)
        let direct = jsonText(parsed, "auth")
        if (direct != "") { direct } else { jsonText(objectOf(parsed.get("auth_data")?.toString() ?? ""), "auth") }
    }
    if (auth == "") {
        throw VendorError("rossko_auth_missing", true)
    }
    saveSession(db, ROSSKO_LOGIN, "rossko_auth",
        [("auth_value", "$1"), ("auth_expires", "now() + interval '14 days'"), ("last_refreshed", "now()")], [auth])
    auth
}

public func shatemAuth(db: Db, forceRefresh!: Bool = false, budget!: Duration = AUTH_REFRESH_BUDGET): ShatemAuth {
    if (!forceRefresh) {
        if (let Some(cached) <- cachedSession(db,
            "select json_build_object('antiforgery', antiforgery_value, 'access', x_access_token_value, 'refresh', x_refresh_token_value)::text " +
                "from (select * from shatem_auth order by id limit 1) a where antiforgery_value <> '' and x_access_token_value <> '' and x_refresh_token_value <> '' " +
                "and antiforgery_expires ${STILL_VALID} and x_access_token_expires ${STILL_VALID} and x_refresh_token_expires ${STILL_VALID}")) {
            let fields = objectOf(cached)
            return ShatemAuth(jsonText(fields, "antiforgery"), jsonText(fields, "access"), jsonText(fields, "refresh"))
        }
    }
    let cookies = runLogin(SHATEM_LOGIN, budget, shatemProxyEnv()) { stdout: String => cookieList(stdout) }
    let antiforgery = cookieNamed(cookies, SHATEM_ANTIFORGERY)
    let access = cookieNamed(cookies, "X-Access-Token")
    let refresh = cookieNamed(cookies, "X-Refresh-Token")
    if (cookieValue(antiforgery) == "" || cookieValue(access) == "" || cookieValue(refresh) == "") {
        throw VendorError("shatem_auth_missing_cookies", true)
    }
    saveSession(db, SHATEM_LOGIN, "shatem_auth",
        [("antiforgery_value", "$1"), ("antiforgery_expires", "to_timestamp($2::float8)"),
            ("x_access_token_value", "$3"), ("x_access_token_expires", "to_timestamp($4::float8)"),
            ("x_refresh_token_value", "$5"), ("x_refresh_token_expires", "to_timestamp($6::float8)"),
            ("last_refreshed", "now()")],
        [cookieValue(antiforgery), cookieExpiry(antiforgery), cookieValue(access), cookieExpiry(access),
            cookieValue(refresh), cookieExpiry(refresh)])
    ShatemAuth(cookieValue(antiforgery), cookieValue(access), cookieValue(refresh))
}

public func alatradeAuth(db: Db, forceRefresh!: Bool = false, budget!: Duration = AUTH_REFRESH_BUDGET): AlatradeAuth {
    if (!forceRefresh) {
        if (let Some(cached) <- cachedSession(db,
            "select json_build_object('ci', ci_session_value, 'rem', rem_id_value)::text " +
                "from (select * from alatrade order by id limit 1) a where ci_session_value <> '' and ci_session_expires ${STILL_VALID}")) {
            let fields = objectOf(cached)
            return AlatradeAuth(jsonText(fields, "ci"), jsonText(fields, "rem"))
        }
    }
    let cookies = runLogin(ALATRADE_LOGIN, budget, []) { stdout: String => cookieList(stdout) }
    let ci = cookieNamed(cookies, "ci_sessions")
    let rem = cookieNamed(cookies, "REMMEID")
    if (cookieValue(ci) == "") {
        throw VendorError("alatrade_auth_missing_ci_sessions", true)
    }
    saveSession(db, ALATRADE_LOGIN, "alatrade",
        [("ci_session_value", "$1"), ("ci_session_expires", "to_timestamp($2::float8)"), ("rem_id_value", "$3"),
            ("rem_id_expires", "to_timestamp($4::float8)")],
        [cookieValue(ci), cookieExpiry(ci), cookieValue(rem), cookieExpiry(rem)])
    AlatradeAuth(cookieValue(ci), cookieValue(rem))
}

public func autotradeAuth(db: Db, forceRefresh!: Bool = false, budget!: Duration = AUTH_REFRESH_BUDGET): JsonObject {
    if (!forceRefresh) {
        if (let Some(cached) <- cachedSession(db,
            "select cookie_jar_value from (select * from autotrade_auth order by id limit 1) a where cookie_jar_value <> '' and cookie_jar_expires ${STILL_VALID}")) {
            try {
                return JsonValue.fromStr(cached).asObject()
            } catch (_: Exception) {
                println("[Autotrade] cached cookie jar is not valid JSON, refreshing")
            }
        }
    }
    let jar = runLogin(AUTOTRADE_LOGIN, budget, []) { stdout: String =>
        let parsed = objectOf(stdout)
        if (let Some(failure) <- pythonFailure(parsed)) {
            throw failure
        }
        if (!jsonTruthy(parsed.get("login_confirmed"))) {
            throw VendorError("login_unconfirmed", false, payload: JsonValue.fromStr(
                "{\"error\": \"login_unconfirmed\", \"retryable\": false}"))
        }
        match (parsed.get("cookie_jar")) {
            case Some(direct) => Some(direct)
            case None => objectOf(parsed.get("auth_data")?.toString() ?? "").get("cookie_jar")
        }
    }
    let cookies = match (jar) {
        case Some(found: JsonObject) => found
        case _ => throw VendorError("autotrade_auth_missing_cookie_jar", true)
    }
    saveSession(db, AUTOTRADE_LOGIN, "autotrade_auth",
        [("cookie_jar_value", "$1"), ("cookie_jar_expires", "now() + interval '1 day'"), ("last_refreshed", "now()")],
        [cookies.toString()])
    cookies
}

public func isPermanentVendorError(error: VendorError): Bool {
    let haystack = failureText(error)
    if ((BLOCK_MARKERS |> any { marker: String => haystack.contains(marker) }) ||
        (TLS_TEARDOWN_MARKERS |> any { marker: String => haystack.contains(marker) })) {
        return true
    }
    let status = match (error.payload) {
        case payload: JsonObject => match (payload.get("status")) {
            case Some(code: JsonInt) => code.getValue()
            case _ => 0
        }
        case _ => 0
    }
    status == FORBIDDEN_STATUS && (FORBIDDEN_MARKERS |> any { marker: String => haystack.contains(marker) })
}

func failureText(error: VendorError): String {
    "${error.code} | ${error.diagnostic} | ${error.payload.toString()}".toAsciiLower()
}

func runLogin<T>(login: Login, budget: Duration, env: Array<(String, String)>, parse: (String) -> T): T {
    synchronized(pausedLock) {
        if (let Some((until, cause)) <- pausedLogins.get(login.vendor)) {
            if (until > MonoTime.now()) {
                throw VendorError("vendor_auth_cooldown", false, payload: cause.payload,
                    diagnostic: "${cause.code} | ${cause.diagnostic}")
            }
        }
    }
    println("[${login.vendor}] refreshing auth")
    let deadline = deadlineIn(budget)
    var failure = VendorError("auth_failed", true)
    for (attempt in 1..=login.attempts) {
        try {
            let result = parse(runPython(scraper(login.script), deadline: deadline, timeout: login.attemptTimeout,
                env: env))
            synchronized(pausedLock) {
                pausedLogins.remove(login.vendor)
            }
            return result
        } catch (e: VendorError) {
            failure = e
            if (attempt == login.attempts || !worthRetrying(login, e) || remaining(deadline) <= login.retryDelay) {
                break
            }
            println("[${login.vendor}] auth attempt ${attempt} failed (${e.code}), retrying")
            sleep(login.retryDelay)
        }
    }
    pause(login.vendor, failure)
    throw failure
}

func worthRetrying(login: Login, error: VendorError): Bool {
    if (error.code == "deadline_exceeded") {
        return false
    }
    match (error.payload) {
        case payload: JsonObject => match (payload.get("retryable")) {
            case Some(flag: JsonBool) => flag.getValue()
            case _ => login.retryStructuredErrors
        }
        case _ => true
    }
}

func pause(vendor: String, error: VendorError): Unit {
    let blocked = isPermanentVendorError(error) || (UNREACHABLE_MARKERS |> any { marker: String => failureText(error).contains(marker) })
    let cooldown = if (blocked) { BLOCKED_COOLDOWN } else { TRANSIENT_COOLDOWN }
    synchronized(pausedLock) {
        pausedLogins[vendor] = (MonoTime.now() + cooldown, error)
    }
    println("[${vendor}] login failed (${error.code}); no new login attempt for ${cooldown.toSeconds()}s")
}

func cachedSession(db: Db, sql: String): ?String {
    try {
        let found = db.query(sql, [])
        if (found.isEmpty()) { None } else { found[0] }
    } catch (e: PgError) {
        println("vendor auth read failed, refreshing: ${e.message}")
        None
    }
}

func saveSession(db: Db, login: Login, table: String, columns: Array<(String, String)>, values: Array<?String>): Unit {
    let names = ArrayList<String>()
    let expressions = ArrayList<String>()
    let assignments = ArrayList<String>()
    for ((name, expression) in columns) {
        names.add(name)
        expressions.add(expression)
        assignments.add("${name} = ${expression}")
    }
    try {
        db.transaction {
            db.query("select pg_advisory_xact_lock(${login.lockId})", [])
            let updated = db.query(
                "update ${table} set ${String.join(assignments.toArray(), delimiter: ", ")}, updated_at = now() " +
                    "where id = (select id from ${table} order by id limit 1) returning id::text", values)
            if (updated.isEmpty()) {
                db.query(
                    "insert into ${table} (${String.join(names.toArray(), delimiter: ", ")}) values (${String.join(expressions.toArray(), delimiter: ", ")})",
                    values)
            }
        }
    } catch (e: PgError) {
        println("[${login.vendor}] auth save failed: ${e.message}")
    }
}

func objectOf(text: String): JsonObject {
    try {
        JsonValue.fromStr(text).asObject()
    } catch (_: Exception) {
        JsonObject()
    }
}


func cookieList(stdout: String): Array<JsonObject> {
    let parsed = try { JsonValue.fromStr(stdout) } catch (_: Exception) { throw VendorError("invalid_json_output", true) }
    let list = match (parsed) {
        case direct: JsonArray => direct
        case _ => match (objectOf(stdout).get("auth_data")) {
            case Some(nested: JsonArray) => nested
            case _ => JsonArray()
        }
    }
    let cookies = ArrayList<JsonObject>()
    for (item in list.getItems()) {
        if (let Some(cookie) <- (item as JsonObject)) {
            cookies.add(cookie)
        }
    }
    if (cookies.isEmpty()) {
        throw VendorError("empty_cookie_list", true)
    }
    cookies.toArray()
}

func cookieNamed(cookies: Array<JsonObject>, name: String): JsonObject {
    for (cookie in cookies where jsonText(cookie, "name") == name) {
        return cookie
    }
    JsonObject()
}

func cookieValue(cookie: JsonObject): String {
    jsonText(cookie, "value")
}

func cookieExpiry(cookie: JsonObject): ?String {
    match (cookie.get("expires_epoch")) {
        case Some(epoch: JsonInt) => epoch.toString()
        case Some(epoch: JsonFloat) => epoch.toString()
        case _ => None
    }
}
