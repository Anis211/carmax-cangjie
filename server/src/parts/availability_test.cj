package carmax_server.parts

import std.collection.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.util.*

func padSet(brand: String, stocks: Array<(Float64, String)>): VendorOffer {
    let offer = VendorOffer()
    offer.article = "04465-02220"
    offer.brand = brand
    offer.name = "Front brake pad set"
    for ((price, place) in stocks) {
        let stock = Stock()
        stock.partPrice = JsonFloat(price)
        stock.place = place
        stock.deliveryStart = "2026-08-27"
        stock.deliveryEnd = "2026-08-28"
        offer.stocks.add(stock)
    }
    offer
}

func answered(vendor: String, offers: Array<VendorOffer>): VendorScan {
    VendorScan(vendor, VendorResult(None, ArrayList<VendorOffer>(offers)))
}

func unreachable(vendor: String): VendorScan {
    VendorScan(vendor, VendorResult(None, ArrayList<VendorOffer>(), failed: true), reason: "timeout")
}

@Test
class WarehouseAvailabilityTest {
    @TestCase
    func classifiesEachVendorAnswer(): Unit {
        let inStock = classifyVendorResult(answered("rossko", [padSet("TOYOTA", [(18500.0, "Астана")])]))
        @Expect(inStock.status.code(), "in_stock")
        @Expect(inStock.rows[0].get("price")?.toString(), Some("18500.000000"))
        let noStock = padSet("TOYOTA", [])
        noStock.stocks.add(Stock())
        @Expect(classifyVendorResult(answered("shatem", [noStock])).status.code(), "known_no_stock")
        @Expect(classifyVendorResult(answered("alatrade", [])).status.code(), "not_carried")
        let failed = classifyVendorResult(unreachable("autotrade"))
        @Expect(failed.status.code(), "unreachable")
        @Expect(failed.reason, Some("timeout"))
        @Expect(failed.status.isConclusive(), false)
        @Expect(classifyVendorResult(VendorScan("shatem", VendorResult(None, ArrayList<VendorOffer>()), reason: "not_queried")).status.code(),
            "not_queried")
        let rows = classifyVendorResult(answered("rossko", [padSet("TOYOTA", [(1.0, "Астана"), (2.0, "Алматы")])])).rows
        @Expect(rows.toArray() |> map { row: JsonObject => jsonText(row, "warehouse") } |> collectArray, ["Астана", "Алматы"])
    }

    @TestCase
    func splitsAstanaStockAndReportsCoverage(): Unit {
        let report = buildAvailabilityReport("04465-02220", ArrayList<VendorScan>([
            answered("rossko", [padSet("TOYOTA", [(18500.0, "Астана")])]),
            answered("alatrade", [padSet("SANGSIN", [(9200.0, "Алматы")])]),
            answered("shatem", []), unreachable("autotrade")]))
        @Expect(report.foundHere, true)
        @Expect(report.here.toArray() |> map { row: JsonObject => jsonText(row, "vendor") } |> collectArray, ["rossko"])
        @Expect(report.elsewhere.toArray() |> map { row: JsonObject => jsonText(row, "vendor") } |> collectArray, ["alatrade"])
        let json = report.toJson()
        @Expect(json.get("cheapest")?.toString(), Some("9200.000000"))
        @Expect(json.get("coverage")?.toString(), Some(JsonValue.fromStr("{\"queried\":4,\"answered\":3,\"unreachable\":1,\"withStock\":2}").toString()))
        let almaty = buildAvailabilityReport("X", ArrayList<VendorScan>([answered("alatrade", [padSet("X", [(5.0, "Алматы")])])]))
        @Expect(almaty.found, true)
        @Expect(almaty.foundHere, false)
    }

    @TestCase
    func separatesConfirmedUnknownAndInconclusiveArticles(): Unit {
        let real = buildAvailabilityReport("REAL-1", ArrayList<VendorScan>([answered("rossko", [padSet("TOYOTA", [(18500.0, "Астана")])])]))
        let invented = buildAvailabilityReport("MADE-UP-1", ArrayList<VendorScan>([answered("rossko", []), answered("alatrade", [])]))
        let unchecked = buildAvailabilityReport("UNCHECKED-1", ArrayList<VendorScan>([unreachable("rossko"), answered("alatrade", [])]))
        let summary = summarizeScan([real, invented, unchecked])
        @Expect(summary.get("confirmedArticles")?.toString(), Some("[\"REAL-1\"]"))
        @Expect(summary.get("unknownArticles")?.toString(), Some("[\"MADE-UP-1\"]"))
        @Expect(summary.get("inconclusiveArticles")?.toString(), Some("[\"UNCHECKED-1\"]"))
        @Expect(summary.get("bestArticle")?.toString(), Some("\"REAL-1\""))
    }

    @TestCase
    func labelsDeliveryDatesInAstanaTime(): Unit {
        let now = DateTime.parse("2026-08-21T18:00:00Z")
        let table = [("2026-08-21", "сегодня"), ("2026-08-22", "завтра"), ("2026-08-23", "послезавтра"),
            ("2026-08-24", "через 3 дня"), ("2026-08-26", "через 5 дней"), ("2026-08-28", "через неделю"),
            ("2026-09-04", "через 2 недели"), ("2026-08-19", "сегодня"), ("2026-08-22T03:00:00.000Z", "завтра")]
        for ((value, expected) in table) {
            @Expect(describeAvailability(value, now: now), Some(expected))
        }
        @Expect(describeAvailability("2026-08-22", now: DateTime.parse("2026-08-21T19:30:00Z")), Some("сегодня"))
        @Expect(describeAvailability("", now: now), None<String>)
        @Expect(describeAvailability("не дата", now: now), None<String>)
    }

    @TestCase
    func recognisesArticleShapes(): Unit {
        for (article in ["48815-33100", "CRG-32", "90915-YZZD4", "SU003-00411"]) {
            @Expect(looksLikeArticle(article), true)
        }
        for (text in ["AB12", "ABCDE", "123456789012345678901234567890", "фильтр масляный", "радиатор системы охлаждения", ""]) {
            @Expect(looksLikeArticle(text), false)
        }
    }
}
