package carmax_server.vendors

import std.env.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.util.*

const SHATEM_SELECTION = "{\"selected_part\": {\"partId\": 7, \"article\": \"A1\", \"tradeMark\": \"TRW\"}, \"selection_reason\": \"exact\"}"
const SHATEM_PRICES = "{\"original_prices\": [{\"prices\": [{\"price\": 100, \"currencyCode\": \"KZT\", \"city\": \" Алматы \", \"deliveryInfo\": {\"deliveryDateTimes\": [{\"deliveryDate\": \"2026-11-10\"}]}}]}], \"analogs_prices\": [{\"partInfo\": {\"description\": \"Колодки\", \"article\": \"B2\", \"tradeMarkName\": \"ATE\", \"id\": \"g9\"}, \"prices\": [{\"price\": 90}]}]}"

@Test
class SuppliersTest {
    var fake = Option<FakePython>.None
    let shatem = ShatemAuth("antiforgery-token", "access-token", "refresh-token")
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
    func flattensShatemPricesForOriginalsAndAnalogs(): Unit {
        python.answer("shatem_part_selector", stdout: SHATEM_SELECTION)
        python.answer("shatem_analogs", stdout: SHATEM_PRICES)
        let result = shatemSearch(shatem, "A1")
        let analog = offer(result, "analogs")
        @Expect(jsonText(analog, "name"), "Колодки")
        @Expect(jsonText(analog, "guid"), "g9")
        @Expect(analog.get("deliveryDate")?.toString(), Some("null"))
        let original = offer(result, "original_offers")
        @Expect(jsonText(original, "city"), "Алматы")
        @Expect(jsonText(original, "article"), "A1")
        @Expect(jsonText(original, "deliveryDate"), "2026-11-10")
        @Expect(original.get("isOriginal")?.toString(), Some("true"))
        @Expect(python.calls(), ["shatem_part_selector A1", "shatem_analogs 7"])
    }

    @TestCase
    func classifiesShatemFailures(): Unit {
        python.answer("shatem_part_selector", stdout: "{\"error\": \"HTTP 401 Unauthorized\"}")
        let expired = failureOf({ => shatemSearch(shatem, "A1") })
        @Expect(expired?.code, Some("auth_expired"))
        @Expect(expired?.retryable, Some(true))
        python.answer("shatem_part_selector", stdout: "{\"error\": \"car not supported\"}")
        @Expect(failureOf({ => shatemSearch(shatem, "A1") })?.code, Some("selection_failed"))
        python.answer("shatem_part_selector", stdout: "{\"selected_part\": {}, \"parts_found\": 0}")
        @Expect(failureOf({ => shatemSearch(shatem, "A1") })?.code, Some("no_suitable_part"))
        python.answer("shatem_part_selector", stdout: SHATEM_SELECTION)
        python.answer("shatem_analogs", stdout: "{\"original_prices\": {\"error\": \"Auth required\"}}")
        @Expect(failureOf({ => shatemSearch(shatem, "A1") })?.code, Some("auth_expired"))
    }

    @TestCase
    func retriesShatemScriptsThreeTimesAndRoutesThemThroughTheProxy(): Unit {
        python.answer("shatem_part_selector", stderr: "Traceback", exit: 1)
        @Expect(failureOf({ => shatemSearch(shatem, "A1") })?.code, Some("nonzero_exit"))
        @Expect(python.calls().size, 3)
        @Expect(shatemProxyEnv().size, 0)
        setVariable("SHATEM_PROXY_URL", " http://proxy:3128 ")
        @Expect(shatemProxyEnv()[0][0], "HTTPS_PROXY")
        @Expect(shatemProxyEnv()[0][1], "http://proxy:3128")
        removeVariable("SHATEM_PROXY_URL")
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
    func checksAutotradeStocksForFoundItems(): Unit {
        python.answer("autotrade_json", stdout: "{\"items\": [{\"article\": \"A1\", \"brand_name\": \"TRW\"}, {\"article\": \"\", \"brand_name\": \"X\"}]}")
        python.answer("autotrade_stocks", stdout: "{\"stocks\": [{\"article\": \"A1\"}]}")
        let jar = JsonObject()
        jar.put("sessid", JsonString("live-session-id"))
        @Expect(autotradeSearch(jar, "A1").containsKey("stocks"), true)
        @Expect(python.calls(), ["autotrade_json :auth_key", "autotrade_stocks :auth_key"])
        @Expect(autotradeCookies(jar)[5], "live-session-id")
        @Expect(autotradeCookies(jar)[0], "5a0zPwNpy82t7lhT")
        python.answer("autotrade_json", stdout: "{\"items\": null}")
        @Expect(autotradeSearch(jar, "A1").containsKey("error"), true)
        python.answer("autotrade_json", stdout: "{\"items\": []}")
        @Expect(autotradeSearch(jar, "A1").containsKey("message"), true)
    }

    @TestCase
    func stopsAutotradeRetriesOnClientErrors(): Unit {
        let jar = JsonObject()
        python.answer("autotrade_json", stdout: "{\"ok\": false, \"stage\": \"search\", \"status\": 403}")
        @Expect(failureOf({ => autotradeSearch(jar, "A1") })?.code, Some("autotrade_search_failed"))
        @Expect(python.calls().size, 1)
        python.reset()
        python.answer("autotrade_json", stdout: "{\"ok\": false, \"status\": 502}")
        @Expect(failureOf({ => autotradeSearch(jar, "A1") })?.code, Some("autotrade_request_failed"))
        @Expect(python.calls().size, 3)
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
