package carmax_server.services

import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.hex.*

@Test
class PasswordTest {
    @TestCase
    func derivesTheStandardPbkdf2Vectors(): Unit {
        @Expect(toHexString(pbkdf2("password", "salt".toArray(), 1)),
            "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b")
        @Expect(toHexString(pbkdf2("password", "salt".toArray(), 4096)),
            "c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a")
    }

    @TestCase
    func hashesAndChecksAPassword(): Unit {
        let started = MonoTime.now()
        let stored = hashPassword("Колодки-2026")
        println("[PasswordTest] hash took ${(MonoTime.now() - started).toMilliseconds()} ms")
        @Expect(stored.startsWith("pbkdf2_sha256$210000$"), true)
        @Expect(stored == hashPassword("Колодки-2026"), false)
        @Expect(passwordMatches("Колодки-2026", stored), true)
        @Expect(passwordMatches("колодки-2026", stored), false)
        @Expect(passwordMatches("Колодки-2026", None), false)
        @Expect(passwordMatches("Колодки-2026", "bcrypt$garbage"), false)
    }

    @TestCase
    func appliesThePasswordPolicy(): Unit {
        @Expect(validatePassword("short"), Some(PASSWORD_TOO_SHORT))
        @Expect(validatePassword("я" * 40), Some(PASSWORD_TOO_LONG))
        @Expect(validatePassword("+7 701 300 57 55", phone: "+77013005755"), Some(PASSWORD_SAME_AS_CONTACT))
        @Expect(validatePassword("7013005755", phone: "+77013005755"), Some(PASSWORD_SAME_AS_CONTACT))
        @Expect(validatePassword("Owner.Name", email: "owner.name@carmax.kz"), Some(PASSWORD_SAME_AS_CONTACT))
        @Expect(validatePassword("owner.name@carmax.kz", email: "owner.name@carmax.kz"), Some(PASSWORD_SAME_AS_CONTACT))
        @Expect(validatePassword("надёжный пароль", phone: "+77013005755", email: "owner@carmax.kz"), None<String>)
    }
}
