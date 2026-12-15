package carmax_server.services

import std.collection.*
import std.convert.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

let SIGN_IN_PHONE = "+77013005755"
let SIGN_IN_CODE = "123456"

func authRouter(db: Db): Router {
    let router = Router()
    Auth(db, "", None).register(router)
    router
}

func plantCode(db: Db, purpose!: String = "", accountId!: ?Int64 = None): Unit {
    db.query("delete from otp_codes where phone = $1", [SIGN_IN_PHONE])
    db.query("insert into otp_codes (phone, channel, code_hash, expires_at, purpose, account_id) values ($1, 'phone', $2, " +
        "now() + interval '5 minutes', nullif($3, ''), $4::int)", [SIGN_IN_PHONE, sha256("${SIGN_IN_PHONE}:${SIGN_IN_CODE}"),
        purpose, accountId.map { id: Int64 => id.toString() }])
}

func postAuth(router: Router, path: String, fields: Array<(String, JsonValue)>): (UInt16, JsonObject) {
    let response = router.handle("POST", path, jsonOf(fields).toString(), ip: "203.0.113.7")
    (response.status, JsonValue.fromStr(response.body).asObject())
}

func verifyFields(extra: Array<(String, JsonValue)>): Array<(String, JsonValue)> {
    let base: Array<(String, JsonValue)> = [("phone", JsonString(SIGN_IN_PHONE)), ("code", JsonString(SIGN_IN_CODE)),
        ("name", JsonString("Анис"))]
    base.concat(extra)
}

@Test
class PasswordSignInTest {
    @TestCase
    func asksANewCustomerForAPasswordBeforeCreatingTheAccount(): Unit {
        let db = plannerDb()
        let router = authRouter(db)
        plantCode(db)
        let (missing, asked) = postAuth(router, "/api/auth/verify-code", verifyFields([]))
        @Expect("${missing}|${jsonText(asked, "error")}|${jsonText(asked, "password_setup")}|${jsonTruthy(asked.get("code_still_valid"))}",
            "400|Придумайте пароль, чтобы завершить вход.|create|true")
        let (short, tooShort) = postAuth(router, "/api/auth/verify-code", verifyFields([("newPassword", JsonString("1234"))]))
        @Expect("${short}|${jsonText(tooShort, "error")}", "400|${PASSWORD_TOO_SHORT}")
        let (mismatch, differs) = postAuth(router, "/api/auth/verify-code", verifyFields([("newPassword", JsonString("надёжный пароль")),
            ("newPasswordConfirm", JsonString("другой пароль"))]))
        @Expect("${mismatch}|${jsonText(differs, "error")}", "400|${PASSWORD_MISMATCH}")
        let (created, signedIn) = postAuth(router, "/api/auth/verify-code", verifyFields([("newPassword",
            JsonString("надёжный пароль")), ("newPasswordConfirm", JsonString("надёжный пароль"))]))
        @Expect("${created}|${jsonTruthy(signedIn.get("created"))}|${jsonText(signedIn, "token") != ""}", "200|true|true")
        @Expect(jsonScalar(db.json("select to_jsonb(count(*))::text from user_passwords", [])), "1")
        db.close()
    }

    @TestCase
    func signsInWithAPasswordAndThenACode(): Unit {
        let db = plannerDb()
        let router = authRouter(db)
        plantCode(db)
        postAuth(router, "/api/auth/verify-code", verifyFields([("newPassword", JsonString("надёжный пароль"))]))
        let (wrong, refused) = postAuth(router, "/api/auth/sign-in", [("identifier", JsonString(SIGN_IN_PHONE)),
            ("password", JsonString("не тот пароль"))])
        @Expect("${wrong}|${jsonText(refused, "error")}", "401|Неверный логин или пароль")
        let (unknown, _) = postAuth(router, "/api/auth/sign-in", [("identifier", JsonString("+77770001122")),
            ("password", JsonString("надёжный пароль"))])
        @Expect(unknown, 401u16)
        let (sent, issued) = postAuth(router, "/api/auth/sign-in", [("identifier", JsonString("8 701 300 57 55")),
            ("password", JsonString("надёжный пароль"))])
        @Expect("${sent}|${jsonText(issued, "channel")}", "200|phone")
        let row = objectAt(db.json("select json_build_object('purpose', purpose, 'account', account_id)::text from otp_codes " +
            "where phone = $1", [SIGN_IN_PHONE]))
        @Expect(jsonText(row, "purpose"), "password")
        let account = Int64.parse(jsonScalar(row.get("account")))
        plantCode(db, purpose: "password", accountId: account)
        let (verified, session) = postAuth(router, "/api/auth/verify-code", [("phone", JsonString(SIGN_IN_PHONE)),
            ("code", JsonString(SIGN_IN_CODE))])
        @Expect("${verified}|${jsonTruthy(session.get("created"))}", "200|false")
        plantCode(db)
        let (reset, needed) = postAuth(router, "/api/auth/verify-code", [("phone", JsonString(SIGN_IN_PHONE)),
            ("code", JsonString(SIGN_IN_CODE))])
        @Expect("${reset}|${jsonText(needed, "password_setup")}", "400|reset")
        db.close()
    }
}
