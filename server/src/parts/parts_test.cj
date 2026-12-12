package carmax_server.parts

import std.collection.*
import std.env.*
import std.fs.*
import std.process.*
import std.sync.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.storage.*
import carmax_server.util.*
import carmax_server.vendors.*

func json(text: String): JsonObject {
    JsonValue.fromStr(text).asObject()
}

func stocked(source: String, brand: String, article: String, price: Float64, availability: Int64, delivery: String): VendorOffer {
    let offer = VendorOffer()
    offer.source = source
    offer.brand = brand
    offer.article = article
    offer.name = "${brand} ${article}"
    offer.guid = "${source}-${article}"
    let stock = Stock()
    stock.partPrice = JsonFloat(price)
    stock.availability = JsonInt(availability)
    stock.place = "Astana"
    stock.deliveryStart = delivery
    stock.deliveryEnd = delivery
    offer.stocks.add(stock)
    offer
}

func failing(breaker: CircuitBreaker, times: Int64): Unit {
    for (_ in 0..times) {
        try {
            breaker.exec<Unit> { => throw VendorError("vendor_down", true) }
        } catch (_: VendorError) {}
    }
}

@Test
class RetailMarginTest {
    @TestCase
    func quotesEveryBandLikeCarMax(): Unit {
        let table = [(1.0, 100.0), (500.0, 1100.0), (925.0, 2000.0), (999.0, 2100.0), (1000.0, 2100.0),
            (2453.0, 3700.0), (2999.0, 4200.0), (3000.0, 5300.0), (4999.0, 7400.0), (5000.0, 8400.0),
            (9999.0, 13700.0), (10000.0, 14700.0), (14999.0, 20000.0), (15000.0, 21000.0), (20000.0, 27300.0),
            (25000.0, 33600.0), (100000.0, 128100.0)]
        for ((cost, retail) in table) {
            @Expect(applyRetailMargin(cost), retail)
        }
        @Expect(marginBandFor(50000.0).addend, 12000.0)
        @Expect(applyRetailMargin(0.0), 0.0)
        var cost = 1.0
        while (cost <= 30000.0) {
            let retail = applyRetailMargin(cost)
            @Expect(Int64(retail) % 100, 0)
            @Expect(retail >= cost, true)
            cost += 7.0
        }
    }

    @TestCase
    func invertsQuotesBackToACost(): Unit {
        for (cost in [1.0, 500.0, 999.0, 1000.0, 2453.0, 4999.0, 5000.0, 12000.0, 47500.0]) {
            let retail = applyRetailMargin(cost)
            let recovered = reverseRetailMargin(retail).getOrThrow()
            @Expect(applyRetailMargin(recovered), retail)
            @Expect(recovered >= cost, true)
        }
        @Expect(reverseRetailMargin(3700.0).getOrThrow() > 2453.0, true)
        @Expect(reverseRetailMargin(3625.65).isNone(), true)
        @Expect(reverseRetailMargin(0.0).isNone(), true)
        @Expect(sourcePriceFactor(" Autotrade "), 0.93)
        @Expect(sourcePriceFactor("rossko"), 1.0)
        @Expect(factoredRetail(12000.0, 1.0)[0], 16800.0)
        @Expect(factoredRetail(12000.0, 0.93)[0], 15700.0)
        @Expect(factoredRetail(12000.0, 0.93)[1], 11160.0)
        @Expect(factoredRetail(0.0, 0.93)[0], 0.0)
    }
}

@Test
class AnalogRankingTest {
    @TestCase
    func dropsUnpurchasableOffersAndCollapsesDuplicates(): Unit {
        let ranked = rankSessionAnalogOffers([
            stocked("rossko", "Bosch", " 0 986-494-590 ", 22000.0, 2, "2026-08-03"),
            stocked("alatrade", " BOSCH ", "0986494590", 20000.0, 5, "2026-08-02"),
            stocked("shatem", "ATE", "A-1", 0.0, 5, "2026-08-01"),
            stocked("autotrade", "TRW", "T-1", 18000.0, 0, "2026-08-01")])
        @Expect(ranked.size, 1)
        @Expect(ranked[0].brand, "BOSCH")
        @Expect(ranked[0].article, "0986494590")
        @Expect(ranked[0].price, 27300.0)
        @Expect(ranked[0].vendorPrice, 20000.0)
        @Expect(ranked[0].availability, 5.0)
        @Expect(ranked[0].sources.toArray(), ["alatrade", "rossko"])
    }

    @TestCase
    func sortsByAvailabilityPriceDeliveryBrandArticleAndCapsAtFive(): Unit {
        let ranked = rankSessionAnalogOffers([
            stocked("rossko", "Zulu", "Z9", 10000.0, 2, "2026-08-04"),
            stocked("rossko", "Alpha", "A2", 10000.0, 2, "2026-08-03"),
            stocked("rossko", "Alpha", "A1", 10000.0, 2, "2026-08-03"),
            stocked("rossko", "Budget", "B1", 9000.0, 1, "2026-08-01"),
            stocked("rossko", "Stock", "S1", 15000.0, 5, "2026-08-05"),
            stocked("rossko", "Sixth", "S6", 17000.0, 1, "2026-08-06")])
        @Expect(ranked.toArray() |> map { offer: RankedOffer => "${offer.brand}:${offer.article}" } |> collectArray,
            ["Stock:S1", "Alpha:A1", "Alpha:A2", "Zulu:Z9", "Budget:B1"])
    }

    @TestCase
    func quotesAtCostPlusMarginAndRanksOnCost(): Unit {
        let costs = [800.0, 2400.0, 4100.0, 8500.0, 20000.0]
        let offers = ArrayList<VendorOffer>()
        for (i in 0..costs.size) {
            offers.add(stocked("rossko", "B${i}", "A${i}", costs[i], 1, "2026-08-01"))
        }
        let ranked = rankSessionAnalogOffers(offers)
        @Expect(ranked.toArray() |> map { offer: RankedOffer => offer.price } |> collectArray,
            [1700.0, 3600.0, 6500.0, 12100.0, 27300.0])
        let tied = rankSessionAnalogOffers([stocked("rossko", "Zulu", "Z1", 4001.0, 1, "2026-08-01"),
            stocked("rossko", "Alpha", "A1", 4002.0, 1, "2026-08-01")])
        @Expect(tied.toArray() |> map { offer: RankedOffer => offer.brand } |> collectArray, ["Zulu", "Alpha"])
        @Expect(tied[1].price, 6400.0)
    }
}

@Test
class VendorOfferNormalizationTest {
    @TestCase
    func normalizesAutotradeObjectItemsAndStockCollections(): Unit {
        let result = mapAutotradeOffers(JsonValue.fromStr("{\"items\": {\"first\": {\"article\": \"54812-1G100\", \"brand\": \"HYUNDAI\", \"name\": \"Stabilizer bushing\", \"price\": 4100, \"stocks\": {\"astana\": {\"name\": \"Астана\", \"quantity\": 3, \"delivery\": \"2026-07-23\"}, \"transit\": {\"name\": \"Transit warehouse\", \"price\": 3900, \"delivery\": \"2026-07-29\"}}}}}"),
            "548121G100")
        @Expect(result.analogs.size, 1)
        @Expect(result.analogs[0].source, "autotrade")
        @Expect(result.analogs[0].isOriginal, true)
        @Expect(result.analogs[0].stocks.size, 2)
        @Expect(result.analogs[0].stocks[1].deliveryStart, "2026-07-29")
        @Expect(numeric(result.analogs[0].stocks[0].partPrice), 4100.0)
    }

    @TestCase
    func surfacesAStockedRosskoOemBesideItsAnalogs(): Unit {
        let result = mapRosskoOffers(json("{\"products\": [{\"id\": \"oem-1\", \"article\": \"54812-1G100\", \"brand\": \"HYUNDAI\", \"name\": \"Original bushing\", \"stocks\": [{\"basePrice\": 8000, \"name\": \"Астана\", \"tariffDeliveryTimingWithTimezone\": {\"start\": \"2026-07-22\", \"end\": \"2026-07-22\"}}]}], \"analogs\": [{\"article\": \"CVKH-88\", \"brand\": \"CTR\", \"name\": \"Bushing analog\", \"stocks\": [{\"basePrice\": 3500, \"name\": \"Transit\", \"tariffDeliveryTimingWithTimezone\": {\"start\": \"2026-07-28\", \"end\": \"2026-07-30\"}}]}]}"),
            "548121G100")
        @Expect(result.original?.article, Some("54812-1G100"))
        @Expect(result.analogs.size, 2)
        @Expect(result.analogs[0].isOriginal, true)
        @Expect(result.analogs[1].isOriginal, false)
    }

    @TestCase
    func keepsShatemOriginalPricesAndFutureAnalogPrices(): Unit {
        let result = mapShatemOffers(json("{\"selected_part\": {\"partId\": 10, \"article\": \"54812-1G100\", \"tradeMark\": \"HYUNDAI\"}, \"original_prices\": [{\"partInfo\": {\"id\": 10, \"article\": \"54812-1G100\", \"tradeMarkName\": \"HYUNDAI\", \"description\": \"Original bushing\"}, \"prices\": [{\"price\": 7600, \"city\": \"Астана\", \"deliveryDate\": \"2026-07-24\"}]}], \"analogs\": [{\"article\": \"SB-100\", \"brand\": \"FEBEST\", \"name\": \"Bushing analog\", \"price\": 2800, \"city\": \"Астана\", \"deliveryDate\": \"2026-08-01\"}]}"),
            "54812-1G100")
        @Expect(result.analogs.size, 2)
        @Expect(result.analogs[0].isOriginal, true)
        @Expect(result.analogs[0].brand, "HYUNDAI")
        @Expect(result.analogs[1].stocks[0].deliveryStart, "2026-08-01")
    }

    @TestCase
    func dropsStocklessAndPlaceholderOffersWhenMerging(): Unit {
        let empty = VendorOffer()
        empty.source = "rossko"
        empty.article = "EMPTY"
        empty.brand = "X"
        let future = stocked("rossko", "X", "FUTURE", 1.0, 1, "2026-08-01")
        let placeholder = stocked("rossko", "KIA", "1885510061", 0.0, 0, "")
        placeholder.stocks[0].place = ""
        placeholder.stocks[0].availability = JsonNull()
        let merged = mergeOfferResults([VendorResult(None, ArrayList<VendorOffer>([empty, future, placeholder]))])
        @Expect(merged.analogs.toArray() |> map { offer: VendorOffer => offer.article } |> collectArray, ["FUTURE"])
        @Expect(merged.stocklessDiscardCount, 2)
        let zeroInventory = VendorOffer()
        let stock = Stock()
        stock.inventory = JsonString("0")
        zeroInventory.stocks.add(stock)
        @Expect(hasAvailableStock(zeroInventory), false)
        stock.inventory = JsonString("5")
        @Expect(hasAvailableStock(zeroInventory), true)
    }

    @TestCase
    func mergesOnePartFromTwoVendorsIntoOneChoice(): Unit {
        let rossko = stocked("rossko", "CTR", "CVKH-88", 3500.0, 1, "2026-08-01")
        let shatem = stocked("shatem", "ctr", "cvkh-88", 3400.0, 2, "2026-08-02")
        let merged = mergeOfferResults([VendorResult(None, ArrayList<VendorOffer>([rossko])),
            VendorResult(None, ArrayList<VendorOffer>([shatem]))])
        @Expect(merged.analogs.size, 1)
        @Expect(merged.analogs[0].sources.toArray(), ["rossko", "shatem"])
        @Expect(merged.analogs[0].stocks.size, 2)
    }

    @TestCase
    func sortsSameDayStockBeforeFutureDelivery(): Unit {
        let now = DateTime.parse("2026-07-22T10:00:00+05:00")
        let sorted = sortOffersByAvailability(ArrayList<VendorOffer>([
            stocked("rossko", "B", "FUTURE", 1.0, 1, "2026-07-30"), stocked("rossko", "B", "TODAY", 1.0, 1, "2026-07-22")]),
            now: now)
        @Expect(sorted.toArray() |> map { offer: VendorOffer => offer.article } |> collectArray, ["TODAY", "FUTURE"])
    }
}

@Test
class VendorBreakerTest {
    @TestCase
    func opensOnARunOfFailuresAndRefusesWhileOpen(): Unit {
        let breaker = CircuitBreaker("test", cooldown: Duration.second * 10, minSamples: 10, consecutiveFailureThreshold: 3)
        failing(breaker, 2)
        @Expect(stateName(breaker.currentState), "CLOSED")
        failing(breaker, 1)
        @Expect(stateName(breaker.currentState), "OPEN")
        let refusal = try {
            breaker.exec { => "ok" }
            ""
        } catch (e: VendorError) {
            e.code
        }
        @Expect(refusal, "circuit_open")
    }

    @TestCase
    func recoversThroughHalfOpenAfterTheCooldown(): Unit {
        let breaker = CircuitBreaker("test", cooldown: Duration.millisecond * 20, halfOpenMaxProbes: 4,
            consecutiveFailureThreshold: 2)
        failing(breaker, 2)
        @Expect(breaker.failureRun, 2)
        sleep(Duration.millisecond * 30)
        breaker.exec { => "ok" }
        @Expect(stateName(breaker.currentState), "HALF_OPEN")
        @Expect(breaker.failureRun, 0)
        breaker.exec { => "ok" }
        @Expect(stateName(breaker.currentState), "CLOSED")
    }

    @TestCase
    func aSuccessResetsTheRunAndDefaultsStayClosed(): Unit {
        let breaker = CircuitBreaker("test", consecutiveFailureThreshold: 3)
        failing(breaker, 2)
        breaker.exec { => "ok" }
        failing(breaker, 2)
        @Expect(stateName(breaker.currentState), "CLOSED")
        let lenient = CircuitBreaker("test", minSamples: 10)
        failing(lenient, 6)
        @Expect(stateName(lenient.currentState), "CLOSED")
    }

    @TestCase
    func sharesOneBreakerPerVendorAndIgnoresDeadlineAborts(): Unit {
        @Expect(refEq(vendorBreaker("shatem"), vendorBreaker("shatem")), true)
        let breaker = vendorBreaker("deadline-test")
        for (_ in 0..5) {
            try {
                breaker.exec<Unit> { => throw VendorError(VENDOR_DEADLINE_CODE, false) }
            } catch (_: VendorError) {}
        }
        @Expect(stateName(breaker.currentState), "CLOSED")
        @Expect(breaker.failureRun, 0)
        failing(vendorBreaker("isolated-a"), 3)
        @Expect(stateName(vendorBreaker("isolated-a").currentState), "OPEN")
        @Expect(stateName(vendorBreaker("isolated-b").currentState), "CLOSED")
    }
}

@Test
class VendorRetryTest {
    @TestCase
    func classifiesRetryableVendorErrors(): Unit {
        @Expect(isRetryableVendorError(VendorError("auth_expired", true)), true)
        @Expect(isRetryableVendorError(VendorError("nonzero_exit", true)), true)
        @Expect(isRetryableVendorError(VendorError("circuit_open", false)), false)
        @Expect(isRetryableVendorError(VendorError("selection_failed", false)), false)
        @Expect(isRetryableVendorError(VendorError("blocked", true, diagnostic: "ddos-guard")), false)
        @Expect(isRetryableVendorError(VendorError("login_failed", false)), false)
    }

    @TestCase
    func retriesTransientFailuresAndStopsOnPermanentOnes(): Unit {
        let calls = AtomicInt64(0)
        @Expect(runWithRetry("test", 3) { attempt: Int64 =>
            calls.fetchAdd(1)
            if (attempt < 2) {
                throw VendorError("network", true)
            }
            "ok"
        }, "ok")
        @Expect(calls.load(), 2)
        calls.store(0)
        try {
            runWithRetry<Unit>("test", 3) { _: Int64 =>
                calls.fetchAdd(1)
                throw VendorError("invalid_part_number", false)
            }
        } catch (_: VendorError) {}
        @Expect(calls.load(), 1)
    }

    @TestCase
    func refreshesAuthOnTheRetryAfterAnExpiredSession(): Unit {
        let refreshes = ArrayList<Bool>()
        let attempt = AtomicInt64(0)
        let result = fetchVendorWithRetry("refresh-test", { refresh: Bool =>
            refreshes.add(refresh)
            "token"
        }) { _: String =>
            if (attempt.fetchAdd(1) == 0) {
                throw VendorError("auth_expired", true)
            }
            "offers"
        }
        @Expect(result, "offers")
        @Expect(refreshes.toArray(), [false, true])
    }
}

const FANOUT_FAKE_PYTHON = "#!/bin/sh\nname=$(basename \"$2\" .py)\necho \"$name $*\" >> \"$FAKE_PYTHON_DIR/calls\"\ncat \"$FAKE_PYTHON_DIR/$name.stdout\" 2>/dev/null\nexit 0\n"

@Test
class VendorFanOutTest {
    @TestCase
    func asksEveryVendorAndMergesWhatTheyReturn(): Unit {
        let dir = "${getTempDirectory()}/carmax-fanout-python"
        if (exists(dir)) {
            remove(dir, recursive: true)
        }
        Directory.create(dir)
        File.writeTo("${dir}/python", FANOUT_FAKE_PYTHON.toArray())
        execute("chmod", ["755", "${dir}/python"])
        File.writeTo("${dir}/calls", Array<Byte>())
        let answers = [("rossko_link", "{\"ok\": true, \"products\": [{\"id\": 1, \"article\": \"0446533471\", \"brand\": \"TOYOTA\", \"stocks\": [{\"basePrice\": 30000, \"name\": \"Астана\"}]}], \"analogs\": []}"),
            ("rossko_analogs", "{\"ok\": true, \"analogs\": [{\"article\": \"GDB3425\", \"brand\": \"TRW\", \"stocks\": [{\"basePrice\": 12000, \"name\": \"Астана\"}]}]}"),
            ("alatrade_analogs", "[{\"PIN\": \"GDB3425\", \"BRAND\": \"TRW\", \"NAME\": \"Колодки\", \"PRICER1\": \"11 500\", \"SNAME\": \"Алматы\"}]"),
            ("shatem_part_selector", "{\"error\": \"car not supported\"}"),
            ("autotrade_json", "{\"items\": []}")]
        for ((script, stdout) in answers) {
            File.writeTo("${dir}/${script}.stdout", stdout.toArray())
        }
        setVariable("PYTHON_EXE", "${dir}/python")
        setVariable("FAKE_PYTHON_DIR", dir)
        let db = Db(getVariable("TEST_DATABASE_URL") ?? "postgresql://carmax:carmax@localhost:5432/carmax_cj_test")
        db.exec("set client_min_messages = warning; create schema if not exists parts_test; set search_path to parts_test; ${String.fromUtf8(File.readFrom("db/schema.sql"))}")
        db.exec("truncate rossko_auth, shatem_auth, alatrade, autotrade_auth")
        db.exec("insert into rossko_auth (auth_value, auth_expires) values ('K-live', now() + interval '1 day')")
        db.exec("insert into alatrade (ci_session_value, ci_session_expires) values ('ci-live', now() + interval '1 day')")
        db.exec("insert into shatem_auth (antiforgery_value, antiforgery_expires, x_access_token_value, x_access_token_expires, x_refresh_token_value, x_refresh_token_expires) values ('af', now() + interval '1 day', 'acc', now() + interval '1 day', 'ref', now() + interval '1 day')")
        db.exec("insert into autotrade_auth (cookie_jar_value, cookie_jar_expires) values ('{\"sessid\": \"s1\"}', now() + interval '1 day')")
        let merged = try {
            fetchVendorOffers(db, "0446533471", "колодки тормозные")
        } finally {
            removeVariable("PYTHON_EXE")
        }
        let identities = merged.analogs.toArray() |> map { offer: VendorOffer => "${offer.brand}:${offer.article}:${String.join(offer.sources.toArray(), delimiter: "+")}" } |> collectArray
        @Expect(identities.contains("TRW:GDB3425:rossko+alatrade"), true)
        @Expect(identities.contains("TOYOTA:0446533471:rossko"), true)
        let calls = String.fromUtf8(File.readFrom("${dir}/calls"))
        @Expect(calls.contains("rossko_link"), true)
        @Expect(calls.contains("ci-live"), true)
        @Expect(calls.contains("shatem_part_selector"), true)
        @Expect(calls.contains("autotrade_json"), true)
        @Expect(calls.contains("shatem_analogs"), false)
        let ranked = rankSessionAnalogOffers(merged.analogs)
        @Expect(ranked[0].brand, "TRW")
        @Expect(ranked[0].vendorPrice, 11500.0)
        @Expect(ranked[0].price, applyRetailMargin(11500.0))
        @Expect(ranked[1].vendorPrice, 30000.0)
        File.writeTo("${dir}/calls", Array<Byte>())
        setVariable("PYTHON_EXE", "${dir}/python")
        let secondary = try { fetchVendorOffers(db, "0446533471", "колодки", skipRossko: true) } finally { removeVariable("PYTHON_EXE") }
        @Expect(String.fromUtf8(File.readFrom("${dir}/calls")).contains("rossko_link"), false)
        @Expect(secondary.analogs.toArray() |> map { o: VendorOffer => o.brand } |> collectArray, ["TRW"])
        let payload = JsonValue.fromStr("{\"products\": [{\"id\": 1, \"article\": \"0446533471\", \"brand\": \"TOYOTA\", " +
            "\"stocks\": [{\"basePrice\": 30000, \"name\": \"Астана\"}]}], \"analogs\": []}").asObject()
        File.writeTo("${dir}/calls", Array<Byte>())
        setVariable("PYTHON_EXE", "${dir}/python")
        let direct = try { fetchVendorOffers(db, "0446533471", "колодки", rosskoPayload: payload) } finally { removeVariable("PYTHON_EXE") }
        @Expect(String.fromUtf8(File.readFrom("${dir}/calls")).contains("rossko_link"), false)
        @Expect(direct.analogs.toArray() |> any { o: VendorOffer => o.brand == "TOYOTA" }, true)
        File.writeTo("${dir}/calls", Array<Byte>())
        setVariable("PYTHON_EXE", "${dir}/python")
        let found = try { searchRosskoArticle(db, "04465-33471") } finally { removeVariable("PYTHON_EXE") }
        @Expect(jsonObjects(found.get("products")).size, 1)
        @Expect(String.fromUtf8(File.readFrom("${dir}/calls")).contains("rossko_link"), true)
        let refused = try { searchRosskoArticle(db, "   "); "" } catch (e: VendorError) { e.code }
        @Expect(refused, "invalid_part_number")
    }
}

@Test
class OfferUnionTest {
    @TestCase
    func keepsWhatTheCustomerReadAndMakesRoomForNewOffers(): Unit {
        let prior = ["A1", "B2", "C3", "D4"] |> map { a: String => stocked("rossko", "BR${a}", a, 1000.0, 1, "2026-08-01") } |> collectArray
        let again = stocked("shatem", "BRA1", "A1", 900.0, 2, "2026-08-02")
        again.name = "другое имя"
        let fresh = [stocked("rossko", "NEW", "X9", 1000.0, 1, "2026-08-01"), again]
        let union = unionProgressiveOffers(prior, fresh, pageSize: 3)
        @Expect(union.toArray() |> map { o: VendorOffer => o.article } |> collectArray, ["A1", "B2", "X9", "C3", "D4"])
        @Expect(union[0].previouslyShown && !union[2].previouslyShown, true)
        @Expect(union[0].name, "BRA1 A1")
        @Expect(union[0].stocks.size, 2)
        let nothingNew = unionProgressiveOffers(prior, [again], pageSize: 3)
        @Expect(nothingNew.toArray() |> map { o: VendorOffer => o.article } |> collectArray, ["A1", "B2", "C3", "D4"])
    }
}

@Test
class VendorOfferCacheTest {
    @TestCase
    func servesTheLastAnswerOnlyWhenTheVendorFails(): Unit {
        let db = oemTestDb()
        let fresh = VendorResult(OriginalPart("Колодки", "TOYOTA", "g-1", "0446533471"),
            ArrayList<VendorOffer>([stocked("rossko", "TRW", "GDB3425", 12000.0, 4, "2026-08-01")]))
        @Expect(refEq(withOfferCacheFallback(db, "rossko", "04465-33471", fresh), fresh), true)
        let failed = VendorResult(None, ArrayList<VendorOffer>(), failed: true)
        let served = withOfferCacheFallback(db, "Rossko", "0446533471", failed)
        @Expect(served.failed, false)
        @Expect(served.original?.guid, Some("g-1"))
        let offer = served.analogs[0]
        @Expect((offer.cached, fresh.analogs[0].cached) == (true, false), true)
        @Expect(rankSessionAnalogOffers(served.analogs)[0].cached, true)
        @Expect((offer.brand, offer.article, offer.source, offer.stocks[0].place, offer.stocks[0].deliveryStart) ==
            ("TRW", "GDB3425", "rossko", "Astana", "2026-08-01"), true)
        @Expect(rankSessionAnalogOffers(served.analogs)[0].vendorPrice, 12000.0)
        @Expect(withOfferCacheFallback(db, "shatem", "0446533471", failed).failed, true)
        @Expect(writeVendorOfferCache(db, "rossko", "0446533471", VendorResult(None, ArrayList<VendorOffer>())), false)
        @Expect(db.json("select count(*) from ai_cache where key like 'offers:%' and expires_at < now() + interval '11 minutes'", []).asInt().getValue(), 1)
    }
}
