package carmax_server.services

import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.base64.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.util.*

const TINY_PNG = "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAFUlEQVR4nGP4z8DQAMIMDAz//4MwADfmBvtNyy9AAAAAAElFTkSuQmCC"

@Test
class ServicesTest {
    @TestCase
    func ranksLoyaltyByPurchasesOrSpend(): Unit {
        let none = resolveLoyaltyCard(0, 0.0)
        @Expect(none.hasCard, false)
        @Expect(none.next?.key, Some("start"))
        @Expect(none.purchasesRemaining, 1)

        let start = resolveLoyaltyCard(2, 88500.0)
        @Expect(start.tier.key, "start")
        @Expect(start.next?.key, Some("silver"))
        @Expect(start.purchasesRemaining, 1)
        @Expect(start.spendRemaining, Some(61500.0))
        @Expect(start.progress, 0.59)

        @Expect(resolveLoyaltyCard(1, 400000.0).tier.key, "gold")
        @Expect(resolveLoyaltyCard(10, 0.0).tier.percent, 11)

        let top = resolveLoyaltyCard(16, 0.0)
        @Expect(top.tier.key, "max")
        @Expect(top.next.isNone(), true)
        @Expect(top.progress, 1.0)
    }

    @TestCase
    func looksUpTypicalPartLifespans(): Unit {
        @Expect(typicalLifespan("Колодки тормозные передние")?.minKm, Some(30000))
        @Expect(typicalLifespan("Фильтр масляный")?.maxKm, Some(10000))
        @Expect(typicalLifespan("Фильтр салонный угольный")?.maxKm, Some(30000))
        @Expect(typicalLifespan("Гайка ступицы").isNone(), true)
    }

    @TestCase
    func cleansNamesAndMasksPhones(): Unit {
        @Expect(normalizeName("  Новый \t  Клиент \n"), "Новый Клиент")
        @Expect(maskPhone("+77011000001"), "+7******0001")
        @Expect(maskPhone("123"), "***")
    }

    @TestCase
    func placesPartsOnTheirLifespanSchedule(): Unit {
        let pads = LifespanKm(30000, 50000)
        @Expect(lifespanProgress(pads, 1.0).state, "fresh")
        @Expect(lifespanProgress(pads, 12.0).state, "steady")
        @Expect(lifespanProgress(pads, 20.0).state, "approaching")
        @Expect(lifespanProgress(pads, 30.0).state, "due")
        @Expect(lifespanProgress(pads, 41.0).label, "Расчётный срок вышел")
        @Expect(lifespanProgress(pads, 80.0).position, 1.0)
        @Expect(lifespanProgress(pads, 0.0).windowStart, 0.6)
    }

    @TestCase
    func describesTheNextLoyaltyLevel(): Unit {
        @Expect(describeNextLevel(resolveLoyaltyCard(2, 88500.0)), "До уровня «Серебро» — ещё 1 покупка или 61\u{A0}500\u{A0}₸")
        @Expect(describeNextLevel(resolveLoyaltyCard(0, 0.0)), "До уровня «Старт» — ещё 1 покупка")
        @Expect(describeNextLevel(resolveLoyaltyCard(16, 0.0)), "Максимальный уровень: 15% на запчасти и работы.")
        @Expect(ruPlural(22, "покупка", "покупки", "покупок"), "покупки")
        @Expect(ruPlural(11, "покупка", "покупки", "покупок"), "покупок")
    }

    @TestCase
    func appliesOtpQuotaWindows(): Unit {
        let send = QuotaPolicy(3, 60)
        let row = { expired: Bool, count: Int64, sinceLast: JsonValue, left: Float64 =>
            jsonOf([("expired", JsonBool(expired)), ("count", JsonInt(count)), ("since_last", sinceLast),
                ("window_left", JsonFloat(left))])
        }
        @Expect(quotaWait(row(false, 1, JsonFloat(20.2), 800.0), send), 40)
        @Expect(quotaWait(row(false, 3, JsonFloat(120.0), 299.5), send), 300)
        @Expect(quotaWait(row(false, 2, JsonFloat(61.0), 800.0), send), 0)
        @Expect(quotaWait(row(true, 3, JsonFloat(1.0), 0.0), send), 0)
        @Expect(quotaWait(row(false, 0, JsonNull(), 900.0), send), 0)
    }

    @TestCase
    func resolvesSignInIdentifiers(): Unit {
        @Expect(resolveIdentifier("8 701 100 00 01", "").value, "+77011000001")
        @Expect(resolveIdentifier("Aigul@Example.kz", "").channel, EMAIL)
        @Expect(resolveIdentifier("aigul@example.kz", "").masked, "ai***@example.kz")
        @Expect(rejected("12", PHONE), "Enter a valid phone number.")
        @Expect(rejected("12", ""), "Enter a phone number or an email address.")
        @Expect(rejected("+77011000001", EMAIL), "Enter a valid email address.")
        @Expect(rejected("   ", ""), "Enter a phone number or an email address.")
    }

    func rejected(raw: String, channel: String): String {
        try {
            resolveIdentifier(raw, channel)
            ""
        } catch (e: ApiError) {
            e.message
        }
    }

    @TestCase
    func sanitizesUploadedImages(): Unit {
        let png = fromBase64String(TINY_PNG).getOrThrow()
        @Expect(sniffImageType(png), Some("PNG"))
        @Expect(sniffImageType("not an image at all".toArray()), None)
        let jpeg = sanitizeImage(png)
        @Expect(sniffImageType(jpeg), Some("JPEG"))
        @Expect(imageId(JsonString("http://x/api/images/42")), Some(42))
        @Expect(imageId(JsonInt(7)), Some(7))
        @Expect(imageId(JsonString("007")), None)
        @Expect(imageId(JsonString("abc")), None)
    }

    @TestCase
    func publishesOnlyKnownEvents(): Unit {
        let events = Events()
        events.publish("order.created", 1)
        var refused = false
        try {
            events.publish("order.exploded", 1)
        } catch (_: IllegalArgumentException) {
            refused = true
        }
        @Expect(refused, true)
    }

    @TestCase
    func validatesCatalogSelectionRequests(): Unit {
        let valid = "{\"ssd\": \" $*abc$ \", \"vehicleId\": \"12\", \"catalogId\": \"KIA202404\", \"groupId\": \"g.1\", \"unitId\": \"2006259759\""
        @Expect(catalogSelectionRequest(JsonValue.fromStr(valid + ", \"codeOnImage\": \" 12 \"}").asObject()).isSome(), true)
        let (context, _) = catalogSelectionRequest(JsonValue.fromStr(valid + ", \"position\": {\"x\": 10, \"y\": 2.5}}").asObject()).getOrThrow()
        @Expect(context.ssd, "$*abc$")
        for (broken in [valid + "}", valid + ", \"codeOnImage\": \"1\", \"position\": {\"x\": 1, \"y\": 1}}",
            valid + ", \"position\": {\"x\": 1}}", valid + ", \"position\": {\"x\": 1, \"y\": 1, \"z\": 1}}",
            valid + ", \"position\": {\"x\": 30000, \"y\": 1}}", valid + ", \"codeOnImage\": \"1\", \"parentGroupId\": null}",
            valid.replace("\"g.1\"", "\"g 1\"") + ", \"codeOnImage\": \"1\"}",
            valid.replace("\" $*abc$ \"", "\"a b\"") + ", \"codeOnImage\": \"1\"}",
            valid.replace("\"12\"", "12") + ", \"codeOnImage\": \"1\"}"]) {
            @Expect(catalogSelectionRequest(JsonValue.fromStr(broken).asObject()).isNone(), true)
        }
    }

    @TestCase
    func limitsCatalogJobsPerAdminAndAcrossTheServer(): Unit {
        let guard = CatalogGuard()
        for (_ in 0..4) {
            @Expect(guard.acquire("+77011000001").isNone(), true)
        }
        @Expect(guard.acquire("+77011000001")?[0], Some("capacity_exhausted"))
        for (_ in 0..5) {
            guard.release()
        }
        for (_ in 0..25) {
            guard.acquire("+77011000001")
            guard.release()
        }
        let refusal = guard.acquire("+77011000001").getOrThrow()
        @Expect(refusal[0], "rate_limited")
        @Expect(refusal[1] >= 1 && refusal[1] <= 60, true)
        @Expect(guard.acquire("+77011000002").isNone(), true)
    }
}
