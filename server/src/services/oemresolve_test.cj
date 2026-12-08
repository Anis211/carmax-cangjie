package carmax_server.services

import std.collection.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.parts.*
import carmax_server.util.*

let RIO_CAR = JsonValue.fromStr("{\"brand\": \"KIA\", \"name\": \"RIO\", \"catalog\": \"KIA2024\", " +
    "\"attributes\": [{\"key\": \"date\", \"value\": \"2019\"}, {\"key\": \"engine\", \"value\": \"G4FG 1.6\"}]}").asObject()
let PADS_ROW = JsonValue.fromStr("{\"id\": \"NSIN7\", \"partNumber\": \"58101-H5A00\", \"goodsName\": \"Колодки тормозные | перед |\"}").asObject()

func catalogOutcome(found: Bool, listed!: Bool = false, stopped!: Bool = false): CatalogSearchOutcome {
    let outcome = CatalogSearchOutcome(jsonObjectOf([("vehicle", JsonObject()), ("vinCar", RIO_CAR), ("groups", JsonArray())]))
    if (found) {
        outcome.units.parsed = PADS_ROW
        outcome.units.candidates = [PADS_ROW]
    }
    if (listed) {
        outcome.unitsRead.add(jsonObjectOf([("rosskoParts", JsonArray([PADS_ROW]))]))
    }
    if (stopped) {
        outcome.stoppedAt = "unit_search"
    }
    outcome
}

func oemOf(article: String): OemResult {
    let result = OemResult()
    result.oem = article
    result
}

func compatOf(verdict: String, source: String): CompatScore {
    let score = CompatScore()
    score.applied = true
    score.verdict = verdict
    score.source = source
    score
}

class FakeOemSources {
    let calls = ArrayList<String>()
    var outcome = catalogOutcome(true)
    var recovered: ?OemResult = None
    var diagnostics = JsonObject()
    var compat = CompatScore.skip("unused")
    var exists = true
    var ready = true
    var carKnown = true

    func sources(): OemSources {
        OemSources({ _: String, _: String => outcome }, { _: CarContext, _: String, _: String, _: String =>
            calls.add("recover")
            (recovered, diagnostics)
        }, { _: CarContext, _: String, _: String, _: String, guid: String =>
            calls.add("compat:${guid}")
            compat
        }, { article: String =>
            calls.add("exists:${article}")
            exists
        }, { car: ?JsonObject =>
            if (!carKnown) {
                throw CarDetailsNeeded()
            }
            contextFromVinCar(car.getOrThrow()).getOrThrow()
        }, geminiReady: { => ready })
    }
}

func failureCode(fake: FakeOemSources): String {
    try {
        resolveOemNumber(fake.sources(), "KNADN512AK6000000", "KNADN512AK6000000", "колодки передние", "")
        ""
    } catch (e: PartSearchError) {
        "${e.code}|${e.explanation}"
    }
}

@Test
class OemResolveTest {
    @TestCase
    func trustsANumberTheCarsOwnCatalogLists(): Unit {
        let fake = FakeOemSources()
        fake.outcome = catalogOutcome(true, listed: true)
        let resolved = resolveOemNumber(fake.sources(), "KNADN512AK6000000", "KNADN512AK6000000", "колодки передние", "")
        @Expect(resolved.partNumber, "58101-H5A00")
        @Expect(resolved.compatibility.map { c: CompatScore => c.source }, Some("vin_catalog"))
        @Expect(fake.calls.size, 0)
        @Expect(resolved.carContext.map { c: CarContext => c.make }, Some("KIA"))
    }

    @TestCase
    func findsTheNumberForADescribedCarWithoutTheCatalog(): Unit {
        let fake = FakeOemSources()
        fake.carKnown = false
        fake.recovered = oemOf("04465-33450")
        let lexus = CarContext("customer_said", "Lexus", "GS300", 2012, "3.0", ["engine: 3.0"])
        let resolved = resolveDescribedOem(fake.sources(), lexus, "колодки передние", "")
        @Expect(resolved.partNumber, "04465-33450")
        @Expect(resolved.fallback.isSome(), true)
        @Expect(resolved.catalog.isNone(), true)
        @Expect(fake.calls.toArray(), ["recover"])
        fake.recovered = None
        let failed = try { resolveDescribedOem(fake.sources(), lexus, "колодки", ""); "" } catch (e: PartSearchError) {
            "${e.code}|${e.context.map { c: CarContext => c.model } ?? ""}"
        }
        @Expect(failed, "no_part_found|GS300")
    }

    @TestCase
    func asksForASecondOpinionOnlyWhenRosskoDataRejectsTheNumber(): Unit {
        let fake = FakeOemSources()
        fake.compat = compatOf("rejected", "rossko_cartypes")
        fake.recovered = oemOf("58101-H5A10")
        let replaced = resolveOemNumber(fake.sources(), "KNADN512AK6000000", "KNADN512AK6000000", "колодки передние", "")
        @Expect(replaced.partNumber, "58101-H5A10")
        @Expect(replaced.selected.isNone(), true)
        @Expect(fake.calls.toArray(), ["compat:NSIN7", "recover", "exists:58101-H5A10"])
        fake.recovered = oemOf("58101H5A00")
        @Expect(resolveOemNumber(fake.sources(), "KNADN512AK6000000", "", "колодки", "").partNumber, "58101-H5A00")
        fake.recovered = oemOf("58101-H5A10")
        fake.exists = false
        @Expect(resolveOemNumber(fake.sources(), "KNADN512AK6000000", "", "колодки", "").partNumber, "58101-H5A00")
        let modelOnly = FakeOemSources()
        modelOnly.compat = compatOf("likely_incompatible", "gemini_fit_check")
        @Expect(resolveOemNumber(modelOnly.sources(), "KNADN512AK6000000", "", "колодки", "").partNumber, "58101-H5A00")
        @Expect(modelOnly.calls.toArray(), ["compat:NSIN7"])
    }

    @TestCase
    func recoversAMissingNumberOrSaysWhy(): Unit {
        let fake = FakeOemSources()
        fake.outcome = catalogOutcome(false)
        fake.recovered = oemOf("58101-H5A00")
        let recovered = resolveOemNumber(fake.sources(), "KNADN512AK6000000", "KNADN512AK6000000", "колодки передние", "")
        @Expect((recovered.partNumber, recovered.fallback.isSome()) == ("58101-H5A00", true), true)
        fake.outcome = catalogOutcome(true, stopped: true)
        @Expect(resolveOemNumber(fake.sources(), "KNADN512AK6000000", "", "колодки", "").fallback.isSome(), true)
        fake.recovered = None
        fake.diagnostics = jsonObjectOf([("rejected", JsonString("part_not_applicable")), ("notApplicableReason", JsonString("на этой машине барабаны"))])
        @Expect(failureCode(fake), "part_not_applicable|на этой машине барабаны")
        fake.diagnostics = jsonObjectOf([("rejected", JsonString("no_oem_returned")), ("neededInfo", JsonString("год выпуска"))])
        @Expect(failureCode(fake), "needs_part_details|год выпуска")
        fake.diagnostics = JsonObject()
        @Expect(failureCode(fake), "no_part_found|")
        fake.carKnown = false
        @Expect(failureCode(fake), "needs_car_details|")
        fake.ready = false
        @Expect(failureCode(fake), "no_part_found|")
    }

    @TestCase
    func keepsTheCatalogBudgetInsideTheTurn(): Unit {
        @Expect(catalogSearchBudget(None).toMilliseconds(), 145_000)
        @Expect(catalogSearchBudget(Some(MonoTime.now() + Duration.second * 30)).toMilliseconds(), 1_000)
        let roomy = catalogSearchBudget(Some(MonoTime.now() + Duration.second * 160)).toMilliseconds()
        @Expect(roomy > 54_000 && roomy <= 55_000, true)
        @Expect(oemListedInVinCatalog(Some(catalogOutcome(true, listed: true)), "58101h5a00"), true)
        @Expect(oemListedInVinCatalog(Some(catalogOutcome(true)), "58101-H5A00"), false)
    }
}
