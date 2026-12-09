package carmax_server.services

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.parts.*
import carmax_server.util.*

let CARD_BUNDLE = JsonValue.fromStr("""
{"card": {"mainPart": {"guid": "NSIN1", "brandName": "TOYOTA", "partNumber": "04465-33471", "goodsName": "Колодки",
  "crossType": "Original", "stocks": [{"basePrice": 20000, "name": "Склад Астана", "inventory": 4, "shipmentMultiplicity": 2,
  "tariffDeliveryTimingWithTimezone": {"start": "2026-12-10T10:00:00+05:00", "end": "2026-12-10T18:00:00+05:00"}}]}},
 "crosses": {"originals": [{"guid": "NSIN1", "brandName": "TOYOTA", "partNumber": "04465-33471"}],
  "crosses": [{"guid": "NSIN2", "brandName": "TRW", "partNumber": "GDB3425", "goodsName": "Колодки TRW",
   "stocks": [{"basePrice": 9000, "name": "Склад Караганда", "inventory": "x"}, {"basePrice": 0, "name": "Склад"}]}],
  "allCrosses": [{"brandName": "ATE", "partNumber": ""}]}}
""").asObject()

@Test
class ProductOffersTest {
    @TestCase
    func readsTheCardIntoOffersWithTheirStocks(): Unit {
        let offers = offersFromCard(CARD_BUNDLE)
        @Expect(offers |> map { o: VendorOffer => "${o.brand}:${o.isOriginal}:${o.stocks.size}" } |> collectArray,
            ["TOYOTA:true:1", "TRW:false:2"])
        @Expect(offers[0].stocks[0].multiplicity, 2)
        @Expect(offerKeyOf(offers[1]), "NSIN2")
        let (rows, _) = customerOffers(offers, 0.0)
        let original = rows[0].json
        let stock = jsonObjects(original.get("stocks"))[0]
        @Expect("${jsonText(stock, "key")}|${jsonScalar(stock.get("inventory"))}|${jsonScalar(stock.get("multiplicity"))}", "0|4|2")
        @Expect(numeric(stock.get("price").getOrThrow()), applyRetailMargin(20000.0))
        @Expect(jsonObjects(rows[1].json.get("stocks")).size, 1)
        @Expect(jsonObjects(rows[1].json.get("stocks"))[0].get("inventory").getOrThrow() is JsonNull, true)
    }
}
