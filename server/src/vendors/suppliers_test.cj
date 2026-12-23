package carmax_server.vendors

import std.env.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.util.*

@Test
class SuppliersTest {
    var fake = Option<FakePython>.None
    let alatrade = AlatradeAuth("ci-session-value", "remember-me")

    prop python: FakePython {
        get() { fake.getOrThrow() }
    }

    @BeforeAll
    func prepare(): Unit {
        fake = FakePython()
    }

    @AfterAll
    func restore(): Unit {
        python.close()
    }

    @BeforeEach
    func reset(): Unit {
        python.reset()
    }

    func offer(result: JsonObject, list: String): JsonObject {
        result.get(list).getOrThrow().asArray().getItems()[0].asObject()
    }

    @TestCase
    func dropsUnrelatedAlatradePartsAndReadsTheLastJsonLine(): Unit {
        python.answer("alatrade_analogs",
            stdout: "progress 1\n[{\"name\": \"Фильтр масляный\"}, {\"name\": \"Колодки тормозные задние\"}]\n")
        let result = alatradeSearch(alatrade, "W712", partName: "фильтр масляный")
        @Expect(result.get("returned")?.toString(), Some("1"))
        python.answer("alatrade_analogs", stdout: "[{\"name\": \"Колодки\"}, {\"name\": \"Фильтр\"}]")
        @Expect(alatradeSearch(alatrade, "W712").get("returned")?.toString(), Some("2"))
        python.answer("alatrade_analogs", stdout: "log line\n[]")
        @Expect(failureOf({ => alatradeSearch(alatrade, "W712") })?.code, Some("empty_array"))
    }

    @TestCase
    func keepsOnlyCompleteMarketplaceOffers(): Unit {
        python.answer("carreta_search",
            stdout: "{\"ok\": true, \"offers\": [{\"brand\": \"TRW\", \"partNumber\": \"GDB1\", \"price\": 1200, \"name\": \"Pads\"}, {\"brand\": \" \", \"partNumber\": \"X\"}, {\"brand\": \"ATE\", \"partNumber\": \"13.04\", \"price\": \"n/a\"}]}")
        let offers = carretaOffers(" 0446533471 ")
        @Expect(offers.size, 2)
        @Expect(offers[0].price, Some(1200.0))
        @Expect(offers[1].price, None<Float64>)
        @Expect(offers[1].name, "")
        @Expect(python.calls(), ["carreta_search 0446533471"])
        @Expect(failureOf({ => existOffers("  ") })?.code, Some("invalid_oem_code"))
        python.answer("exist_search", stdout: "{\"ok\": false, \"error\": \"captcha\", \"retryable\": true}")
        @Expect(failureOf({ => existOffers("0446533471") })?.code, Some("captcha"))
        @Expect(python.calls().size, 3)
        python.answer("exist_search", stdout: "{\"ok\": true, \"offers\": [\"bad\"]}")
        @Expect(failureOf({ => existOffers("0446533471") })?.code, Some("contract_violation"))
    }
}
