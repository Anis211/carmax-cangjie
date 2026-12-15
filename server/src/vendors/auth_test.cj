package carmax_server.vendors

import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.storage.*

@Test
class VendorAuthTest {
    var fake = Option<FakePython>.None
    var database = Option<Db>.None

    prop python: FakePython {
        get() { fake.getOrThrow() }
    }

    prop db: Db {
        get() { database.getOrThrow() }
    }

    @BeforeAll
    func prepare(): Unit {
        fake = FakePython()
        database = vendorTestDb()
    }

    @AfterAll
    func restore(): Unit {
        python.close()
    }

    @BeforeEach
    func reset(): Unit {
        db.exec("truncate rossko_auth, shatem_auth, alatrade, autotrade_auth")
        synchronized(pausedLock) {
            pausedLogins.clear()
        }
        python.reset()
    }

    @TestCase
    func cachesRosskoAuthForFourteenDaysAndRefreshesOnDemand(): Unit {
        python.answer("rossko_auth", stdout: "{\"auth\": \"K-first\"}")
        @Expect(rosskoAuth(db), "K-first")
        python.answer("rossko_auth", stdout: "{\"auth\": \"K-second\"}")
        @Expect(rosskoAuth(db), "K-first")
        @Expect(python.calls().size, 1)
        @Expect(rosskoAuth(db, forceRefresh: true), "K-second")
        @Expect(db.query("select count(*)::text from rossko_auth", [])[0], Some("1"))
        @Expect(db.query("select (auth_expires > now() + interval '13 days')::text from rossko_auth", [])[0], Some("true"))
    }

    @TestCase
    func storesShatemCookiesAndRefreshesWhenOneHasNoExpiry(): Unit {
        let later = DateTime.now().toUnixTimeStamp().toSeconds() + 86400
        let cookies = "[{\"name\": \"${SHATEM_ANTIFORGERY}\", \"value\": \"af\", \"expires_epoch\": ${later}}, " +
            "{\"name\": \"X-Access-Token\", \"value\": \"acc\", \"expires_epoch\": ${later}}, " +
            "{\"name\": \"X-Refresh-Token\", \"value\": \"ref\", \"expires_epoch\": ${later}}]"
        python.answer("shatem_auth", stdout: cookies)
        let fresh = shatemAuth(db)
        @Expect(fresh.antiforgery, "af")
        @Expect(fresh.refreshToken, "ref")
        python.answer("shatem_auth", stdout: "[]")
        @Expect(shatemAuth(db).accessToken, "acc")
        @Expect(python.calls().size, 1)
        db.exec("update shatem_auth set x_access_token_expires = null")
        python.answer("shatem_auth", stdout: cookies.replace("\"acc\"", "\"acc2\""))
        @Expect(shatemAuth(db).accessToken, "acc2")
        @Expect(python.calls().size, 2)
    }

    @TestCase
    func stopsAlatradeOnAStructuredErrorAndPausesLogins(): Unit {
        python.answer("alatrade_auth", stderr: "{\"error\": \"Missing ANTICAPTCHA_API_KEY\", \"details\": {}}\n", exit: 1)
        @Expect(failureOf({ => alatradeAuth(db) })?.code, Some("nonzero_exit"))
        @Expect(python.calls().size, 1)
        python.answer("alatrade_auth")
        @Expect(failureOf({ => alatradeAuth(db) })?.code, Some("vendor_auth_cooldown"))
        @Expect(python.calls().size, 1)
    }

    @TestCase
    func treatsAutotradeDdosGuardAsPermanentWithALongPause(): Unit {
        python.answer("autotrade_auth",
            stdout: "{\"ok\": false, \"stage\": \"login\", \"status\": 403, \"server\": \"ddos-guard\", \"retryable\": false}")
        let error = failureOf({ => autotradeAuth(db) }).getOrThrow()
        @Expect(isPermanentVendorError(error), true)
        @Expect(python.calls().size, 1)
        let (until, _) = synchronized(pausedLock) { pausedLogins["autotrade"] }
        @Expect(until - MonoTime.now() > Duration.minute * 4, true)
    }

    @TestCase
    func retriesRosskoUpToThreeTimesThenUsesTheShortPause(): Unit {
        python.answer("rossko_auth", stderr: "boom", exit: 1)
        @Expect(failureOf({ => rosskoAuth(db) })?.code, Some("nonzero_exit"))
        @Expect(python.calls().size, 3)
        let (until, _) = synchronized(pausedLock) { pausedLogins["rossko"] }
        @Expect(until - MonoTime.now() < Duration.minute * 2, true)
    }

    @TestCase
    func savesTheAutotradeCookieJarForADay(): Unit {
        python.answer("autotrade_auth", stdout: "{\"cookie_jar\": {\"PHPSESSID\": \"abc\"}}")
        let unconfirmed = try {
            autotradeAuth(db)
            ""
        } catch (e: VendorError) {
            "${e.code}|${e.retryable}"
        }
        @Expect(unconfirmed, "login_unconfirmed|false")
        @Expect(db.query("select count(*)::text from autotrade_auth", [])[0], Some("0"))
        @Expect(python.calls().size, 1)
        synchronized(pausedLock) {
            pausedLogins.clear()
        }
        python.answer("autotrade_auth", stdout: "{\"login_confirmed\": true, \"cookie_jar\": {\"PHPSESSID\": \"abc\"}}")
        @Expect(autotradeAuth(db).toString(), JsonValue.fromStr("{\"PHPSESSID\": \"abc\"}").toString())
        @Expect(db.query("select (cookie_jar_expires < now() + interval '25 hours')::text from autotrade_auth", [])[0],
            Some("true"))
        @Expect(autotradeAuth(db).toString().contains("abc"), true)
        @Expect(python.calls().size, 2)
    }
}
