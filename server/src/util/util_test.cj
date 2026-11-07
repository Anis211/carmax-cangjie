package carmax_server.util

import std.unittest.*
import std.unittest.testmacro.*

@Test
class UtilTest {
    @TestCase
    func validatesAndExtractsVins(): Unit {
        @Expect(normalizeVin("  jt2bf22k1w0123456 "), Some("JT2BF22K1W0123456"))
        @Expect(normalizeVin("JT2BF22K1W012345"), None)
        @Expect(normalizeVin("JT2BF22K1W012345O"), None)
        @Expect(normalizeVin("JT2BF-22K1W012345"), None)
        @Expect(extractVin("нужен рычаг\nKMHJ3815AKU887701, спасибо"), Some("KMHJ3815AKU887701"))
        @Expect(extractVin("KMHJ3815AKU8877012 too long"), None)
        @Expect(extractVin("номер не знаю"), None)
    }

    @TestCase
    func decodesMakeAndModelYear(): Unit {
        let lexus = decodeVin("JTJBM7FX5K5099887").getOrThrow()
        @Expect(lexus.make, Some("Lexus"))
        @Expect(lexus.year, Some(2019))
        @Expect(decodeVin("KMHJ3815AKU887701").getOrThrow().make, Some("Hyundai"))
        @Expect(decodeVin("ZZZZZZZZZ0ZZZZZZZ").getOrThrow().make, None)
        @Expect(decodeVin("ZZZZZZZZZ0ZZZZZZZ").getOrThrow().year, None)
        @Expect(decodeVin("bad").isNone(), true)
    }

    @TestCase
    func normalizesKazakhPhonesToE164(): Unit {
        @Expect(normalizePhone("+7 777 123 45 67"), Some("+77771234567"))
        @Expect(normalizePhone("87771234567"), Some("+77771234567"))
        @Expect(normalizePhone("7771234567"), Some("+77771234567"))
        @Expect(normalizePhone("8 (701) 100-00-01"), Some("+77011000001"))
        @Expect(normalizePhone("+49 151 1234 5678"), Some("+4915112345678"))
        @Expect(normalizePhone("+7 177 123 45 67"), None)
        @Expect(normalizePhone("12345"), None)
        @Expect(normalizePhone(""), None)
    }

    @TestCase
    func normalizesArticles(): Unit {
        @Expect("04465-33471".normalizeArticle(), "0446533471")
        @Expect(" 09.a532/11 ".normalizeArticle(), "09A53211")
        @Expect("СVКН-133".normalizeArticle(), "CVKH133")
        @Expect("ёжик-1".normalizeArticle(), "K1")
    }

    @TestCase
    func normalizesContacts(): Unit {
        @Expect(normalizeEmail("  Aigul.S@Example.KZ. "), Some("aigul.s@example.kz"))
        @Expect(normalizeEmail("nope"), None)
        @Expect(normalizeEmail("a@b"), None)
        @Expect(normalizeEmail("a b@example.kz"), None)
        @Expect(maskEmail("aigul@example.kz"), "ai***@example.kz")
        @Expect(maskEmail("a@example.kz"), "a*@example.kz")
        @Expect(normalizeIp("127.0.0.1:54321"), "127.0.0.1")
        @Expect(normalizeIp("[::ffff:10.0.0.7]:80"), "10.0.0.7")
        @Expect(normalizeIp(" 10.1.2.3 "), "10.1.2.3")
        @Expect(normalizeIp("fe80::1%eth0"), "fe80::1")
    }
}
