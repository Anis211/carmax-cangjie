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
        db.exec("truncate rossko_auth, alatrade")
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
    func storesAlatradeCookiesAndRefreshesWhenTheSessionHasNoExpiry(): Unit {
        let later = DateTime.now().toUnixTimeStamp().toSeconds() + 86400
        let cookies = "[{\"name\": \"ci_sessions\", \"value\": \"ci\", \"expires_epoch\": ${later}}, " +
            "{\"name\": \"REMMEID\", \"value\": \"rem\", \"expires_epoch\": ${later}}]"
        python.answer("alatrade_auth", stdout: cookies)
        let fresh = alatradeAuth(db)
        @Expect(fresh.ci, "ci")
        @Expect(fresh.rem, "rem")
        python.answer("alatrade_auth", stdout: "[]")
        @Expect(alatradeAuth(db).ci, "ci")
        @Expect(python.calls().size, 1)
        db.exec("update alatrade set ci_session_expires = null")
        python.answer("alatrade_auth", stdout: cookies.replace("\"ci\"", "\"ci2\""))
        @Expect(alatradeAuth(db).ci, "ci2")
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
    func treatsDdosGuardAsPermanentWithALongPause(): Unit {
        python.answer("alatrade_auth",
            stderr: "{\"ok\": false, \"stage\": \"login\", \"status\": 403, \"server\": \"ddos-guard\", \"retryable\": false}\n", exit: 1)
        let error = failureOf({ => alatradeAuth(db) }).getOrThrow()
        @Expect(isPermanentVendorError(error), true)
        @Expect(python.calls().size, 1)
        let (until, _) = synchronized(pausedLock) { pausedLogins["alatrade"] }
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
}
