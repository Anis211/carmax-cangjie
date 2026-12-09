package carmax_server.services

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.base64.*
import stdx.encoding.json.*
import carmax_server.parts.*
import carmax_server.http.*
import carmax_server.util.*

const TINY_PNG = "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAFUlEQVR4nGP4z8DQAMIMDAz//4MwADfmBvtNyy9AAAAAAElFTkSuQmCC"

@Test
class ServicesTest {
    @TestCase
    func takesOnlyALoyaltyPercentTheLadderOffers(): Unit {
        @Expect(normalizeLoyaltyPercent(5.0), 5.0)
        @Expect(normalizeLoyaltyPercent(15.0), 15.0)
        for (junk in [0.0, -3.0, 15.01, 40.0, Float64.NaN]) {
            @Expect(normalizeLoyaltyPercent(junk), 0.0)
        }
    }

    @TestCase
    func discountsToWholeHundredsAndNeverRaisesAPrice(): Unit {
        for (price in [100.0, 990.0, 10100.0, 12300.0, 55550.0, 200000.0]) {
            for (percent in [2.0, 5.0, 8.0, 11.0, 15.0]) {
                let reduced = discountedPrice(price, percent)
                @Expect(Int64(reduced) % 100 == 0 || reduced == price, true)
                @Expect(reduced <= price, true)
            }
        }
        @Expect(discountedPrice(10100.0, 11.0), 8900.0)
        @Expect(discountedPrice(12300.0, 0.0), 12300.0)
        @Expect(discountedPrice(100.0, 15.0), 100.0)
        @Expect(discountedPrice(0.0, 15.0), 0.0)
    }

    @TestCase
    func discountsTheVisitTotalAndReportsTheSaving(): Unit {
        let card = discountVisitTotal(120000.0, 8.0)
        @Expect((card.listTotal, card.total, card.saved, card.percent) == (120000.0, 110400.0, 9600.0, 8.0), true)
        let none = discountVisitTotal(120000.0, 0.0)
        @Expect((none.listTotal, none.total, none.saved, none.percent) == (120000.0, 120000.0, 0.0, 0.0), true)
        @Expect(discountVisitTotal(0.0, 15.0).total, 0.0)
        let data = JsonValue.fromStr("{\"visits\": [{\"cost\": 120000, \"client_discount_percent\": 8}, {\"cost\": 5000, \"client_discount_percent\": 0}]}").asObject()
        let visits = withVisitDiscounts(data).get("visits").getOrThrow().asArray()
        @Expect(visits[0].asObject().get("cost").getOrThrow().asFloat().getValue(), 110400.0)
        @Expect(visits[0].asObject().get("list_cost").getOrThrow().asFloat().getValue(), 120000.0)
        @Expect(visits[0].asObject().get("discount_saved").getOrThrow().asFloat().getValue(), 9600.0)
        @Expect(visits[1].asObject().get("list_cost").getOrThrow() is JsonNull, true)
        @Expect(visits[1].asObject().get("cost").getOrThrow().asFloat().getValue(), 5000.0)
    }

    @TestCase
    func readsTheCardPercentAnOrderWasPricedWith(): Unit {
        @Expect(clientDiscountFromItems([(discountedPrice(200000.0, 15.0), 200000.0), (100.0, None)]), 15.0)
        @Expect(clientDiscountFromItems([(5000.0, 4000.0)]), 0.0)
        @Expect(clientDiscountFromItems([(5000.0, 0.0)]), 0.0)
        @Expect(clientDiscountFromItems([]), 0.0)
        @Expect(clientDiscountFromItems([(9200.0, 10000.0), (9500.0, 10000.0)]), 8.0)
    }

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
    func cleansNamesAndMasksPhones(): Unit {
        @Expect(normalizeName("  Новый \t  Клиент \n"), "Новый Клиент")
        @Expect(maskPhone("+77011000001"), "+7******0001")
        @Expect(maskPhone("123"), "***")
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

@Test
class CatalogShapeTest {
    @TestCase
    func flattensCatalogNodesWithTheirParents(): Unit {
        let raw = JsonValue.fromStr("[{\"id\": 10, \"name\": \"Тормоза\", \"children\": [{\"id\": \"11\", \"name\": \" Колодки \"}]}, " +
            "{\"quickGroupId\": \"12\", \"name\": \"Фильтры\", \"isLink\": false}, {\"id\": \"13\", \"name\": \"x\"}, {\"name\": \"Без id\"}]")
        let nodes = flatCatalogNodes(raw)
        @Expect(nodes.size(), 3)
        @Expect(nodes[0].toString(), "{\"id\":\"10\",\"name\":\"Тормоза\",\"parentId\":\"\",\"isLink\":false}")
        @Expect(nodes[1].toString(), "{\"id\":\"11\",\"name\":\"Колодки\",\"parentId\":\"10\",\"isLink\":true}")
        @Expect(nodes[2].toString(), "{\"id\":\"12\",\"name\":\"Фильтры\",\"parentId\":\"\",\"isLink\":false}")
        @Expect(flatCatalogNodes(None).size(), 0)
    }

    @TestCase
    func summarisesTheCheapestBrandsAtRetailPrices(): Unit {
        let offer = { brand: String, guid: String, cost: Int64 =>
            let made = VendorOffer()
            made.brand = brand
            made.guid = guid
            made.article = "A-${cost}"
            let stock = Stock()
            stock.partPrice = JsonInt(cost)
            made.stocks.add(stock)
            made
        }
        let summary = chipSummary([offer("TRW", "g1", 9000), offer("ATE", "g2", 7000), offer("TRW", "g3", 8000),
            offer("BOSCH", "g4", 12000), offer("FEBI", "g5", 15000)])
        let brands = jsonObjects(summary.get("brands"))
        @Expect(brands.size, 3)
        @Expect(brands |> map { b: JsonObject => "${jsonText(b, "brand")}:${jsonText(b, "guid")}" } |> collectArray,
            ["ATE:g2", "TRW:g3", "BOSCH:g4"])
        @Expect(jsonScalar(summary.get("total")), "5")
        let retail = retailChipSummary(summary).asObject()
        @Expect(numeric(jsonObjects(retail.get("brands"))[0].get("minPrice").getOrThrow()), applyRetailMargin(7000.0))
        @Expect(validCatalogGuid("NSIN0001234"), true)
        @Expect(validCatalogGuid("bad guid"), false)
    }

    @TestCase
    func marksTheCurrentNextAndDoneWorksOfALiveSession(): Unit {
        let session = withSessionProgress(JsonValue.fromStr("""
            {"status": "active", "unassigned_parts": [{"name": "Фильтр", "price": 3000, "status": "ordered"}],
             "works": [
               {"id": "W1", "name": "Диагностика", "status": "completed", "cost": 12000, "cost_status": "final", "parts": []},
               {"id": "W2", "name": "Колодки", "status": "in-progress", "cost": 45000, "cost_status": "estimated",
                "parts": [{"name": "Колодки", "price": 18500, "price_status": "estimated", "status": "received"},
                          {"name": "Датчик", "price": 0, "price_status": "pending", "status": "pending"}]},
               {"id": "W3", "name": "Развал", "status": "appointed", "cost": 0, "cost_status": "pending", "parts": []},
               {"id": "W4", "name": "Мойка", "status": "appointed", "cost": 2000, "cost_status": "final", "parts": []}]}
            """).asObject())
        let stages = jsonObjects(session.get("works")) |> map { work: JsonObject => jsonText(work, "stage") } |> collectArray
        @Expect(stages, ["done", "current", "next", "queued"])
        let process = session.get("process").getOrThrow().asObject()
        @Expect(jsonText(process, "current_work_id"), "W2")
        @Expect(process.get("completed").getOrThrow().asInt().getValue(), 1)
        @Expect(jsonText(session, "next_step"), "Завершить: Колодки")
        let totals = session.get("totals").getOrThrow().asObject()
        @Expect(totals.get("repair").getOrThrow().asFloat().getValue(), 59000.0)
        @Expect(totals.get("parts").getOrThrow().asFloat().getValue(), 21500.0)
        @Expect(totals.get("total").getOrThrow().asFloat().getValue(), 80500.0)
        @Expect(totals.get("pending_lines").getOrThrow().asInt().getValue(), 2)
    }

    @TestCase
    func anEndedSessionHasNoLiveWork(): Unit {
        let session = withSessionProgress(JsonValue.fromStr("""
            {"status": "ended", "unassigned_parts": [], "works": [
              {"id": "W1", "name": "Колодки", "status": "in-progress", "cost": 1, "cost_status": "final", "parts": []}]}
            """).asObject())
        @Expect(session.get("process").getOrThrow().asObject().get("current_work_id").getOrThrow() is JsonNull, true)
        @Expect(jsonText(jsonObjects(session.get("works"))[0], "stage"), "queued")
        @Expect(jsonText(session, "next_step"), "Выдача автомобиля или дальнейшие рекомендации")
    }

    @TestCase
    func waitsForAnUndeliveredPartBeforeTheFinalCheck(): Unit {
        let waiting = withSessionProgress(JsonValue.fromStr("""
            {"status": "active", "works": [], "unassigned_parts": [{"name": "Фильтр", "price": 3000, "status": "shipped"}]}
            """).asObject())
        @Expect(jsonText(waiting, "next_step"), "Получить: Фильтр")
        let empty = withSessionProgress(jsonOf([("status", JsonString("active")), ("works", JsonArray()),
            ("unassigned_parts", JsonArray())]))
        @Expect(jsonText(empty, "next_step"), "Диагностика и план ремонта")
    }
}
