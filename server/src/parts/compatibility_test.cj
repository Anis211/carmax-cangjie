package carmax_server.parts

import std.collection.*
import std.fs.*
import std.sync.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.util.*
import carmax_server.vendors.*

const ORIGINAL_OEM = "94750-37000"
let KIA_RIO = ClientCar("KIA", "Rio", 2008)

func fixture(name: String): JsonObject {
    JsonValue.fromStr(String.fromUtf8(File.readFrom("testdata/${name}.sample.json"))).asObject()
}

func fixtureData(name: String): JsonValue {
    fixture(name).get("data").getOrThrow()
}

func crossCandidates(): ArrayList<AnalogCandidate> {
    flattenAnalogCandidates(fixtureData("rossko-product-crosses").asObject())
}

func realCandidate(guid: String): AnalogCandidate {
    (crossCandidates() |> filter { candidate: AnalogCandidate => candidate.guid == Some(guid) } |> first).getOrThrow()
}

func offersOf(pairs: Array<(String, String)>): Array<Offer> {
    pairs |> map { pair: (String, String) => Offer(pair[0], pair[1], None, "") } |> collectArray
}

func answering(offers: Array<Offer>, calls: AtomicInt64): CrossSearch {
    { _: String, _: MonoTime =>
        calls.fetchAdd(1)
        offers
    }
}

func failing(calls: AtomicInt64): CrossSearch {
    { _: String, _: MonoTime =>
        calls.fetchAdd(1)
        throw VendorError("blocked", true)
    }
}

func analogCard(name: String): JsonObject {
    let source = fixture(name)
    let card = JsonObject()
    card.put("card", source.get("card").getOrThrow())
    card.put("carTypes", source.get("carTypes").getOrThrow())
    card
}

func pairs(list: ArrayList<AnalogCandidate>): Array<String> {
    list.toArray() |> map { candidate: AnalogCandidate => "${candidate.brandName}|${candidate.confirmedTier ?? candidate.dropReason ?? ""}" } |> collectArray
}

func soon(): MonoTime {
    deadlineIn(Duration.minute * 2)
}

@Test
class CrossListVerificationTest {
    @TestCase
    func confirmsFromAnyListAndRecordsWhoContradicts(): Unit {
        let calls = AtomicInt64(0)
        let rossko = verifyCandidatesAgainstCrossLists("12305-0T050", ArrayList<AnalogCandidate>([AnalogCandidate("Asva", "0112-NZE121RH")]), soon(),
            [("rossko", answering(offersOf([("Asva", "0112-NZE121RH")]), calls)), ("carreta", answering([], calls)), ("exist", answering([], calls))])
        @Expect(rossko.kept[0].confirmedTier, Some("rossko"))
        @Expect(rossko.kept[0].confirmedBy.toArray(), ["rossko"])
        @Expect(calls.load(), 3)
        let contradicted = verifyCandidatesAgainstCrossLists("54584-1G000", ArrayList<AnalogCandidate>([AnalogCandidate("FEBEST", "HYAB-RIOF")]), soon(),
            [("carreta", answering(offersOf([("FEBEST", "OTHER")]), calls)), ("exist", answering(offersOf([("FEBEST", "HYAB-RIOF")]), calls))])
        @Expect(contradicted.kept[0].confirmedBy.toArray(), ["exist"])
        @Expect(contradicted.kept[0].contradictions.toArray(), ["carreta"])
        let byExist = verifyCandidatesAgainstCrossLists("54584-1G000", ArrayList<AnalogCandidate>([AnalogCandidate("FEBEST", "HYAB-RIOF")]),
            soon(), [("carreta", answering([], calls)), ("exist", answering(offersOf([("FEBEST", "OTHER")]), calls))])
        @Expect(byExist.dropped[0].dropReason, Some("cross_list_brand_part_mismatch"))
        @Expect(byExist.dropped[0].contradictedBy, Some("exist"))
        let saleListOnly = verifyCandidatesAgainstCrossLists("54584-1G000", ArrayList<AnalogCandidate>([AnalogCandidate("FEBEST", "HYAB-RIOF")]),
            soon(), [("carreta", answering(offersOf([("FEBEST", "OTHER")]), calls)), ("exist", answering([], calls))])
        @Expect(saleListOnly.dropped[0].crossListState, Some("absent"))
        @Expect(saleListOnly.dropped[0].contradictions.toArray(), ["carreta"])
        let variant = verifyCandidatesAgainstCrossLists("48655-33030", ArrayList<AnalogCandidate>([AnalogCandidate("LEMFÖRDER", "LAC332"),
            AnalogCandidate("MANN-FILTER", "W 610/3")]), soon(), [("exist", answering(offersOf([("LEMFORDER", "LAC-332C"), ("MANN", "W6103")]),
            calls))])
        @Expect(variant.kept.size, 2)
        @Expect(variant.kept[0].variantBy.toArray(), ["exist"])
    }

    @TestCase
    func searchesEachListOnceAndSortsTheOutcomes(): Unit {
        let calls = AtomicInt64(0)
        let analogs = ArrayList<AnalogCandidate>([AnalogCandidate("CTR", "CVKH88"), AnalogCandidate("FEBEST", "HYAB-RIOF"), AnalogCandidate("FAKE", "NO-1")])
        let result = verifyCandidatesAgainstCrossLists("54584-1G000", analogs, soon(),
            [("carreta", answering(offersOf([("CTR", "CVKH-88")]), calls)), ("exist", answering(offersOf([("FEBEST", "HYAB-RIOF")]), calls))])
        @Expect(calls.load(), 2)
        @Expect(pairs(result.kept), ["CTR|carreta", "FEBEST|exist"])
        @Expect(pairs(result.dropped), ["FAKE|brand_and_part_number_not_found"])
        @Expect(result.crossLists["carreta"].size, 1)
        let rosskoDown = verifyCandidatesAgainstCrossLists("54584-1G000", ArrayList<AnalogCandidate>([AnalogCandidate("CTR", "CVKH-88")]), soon(),
            [("rossko", failing(calls)), ("carreta", answering(offersOf([("CTR", "CVKH-88")]), calls)), ("exist", answering([], calls))])
        @Expect(pairs(rosskoDown.kept), ["CTR|carreta"])
        let mixed = verifyCandidatesAgainstCrossLists(ORIGINAL_OEM, ArrayList<AnalogCandidate>([AnalogCandidate("CTR", "CVKH88"), AnalogCandidate("NOBODY", "N-1")]),
            soon(), [("carreta", answering(offersOf([("CTR", "A-DIFFERENT-ONE")]), calls)), ("exist", answering([], calls))])
        @Expect(mixed.dropped.toArray() |> map { candidate: AnalogCandidate => candidate.crossListState ?? "" } |> collectArray, ["absent", "absent"])
        let allDown = verifyCandidatesAgainstCrossLists(ORIGINAL_OEM, ArrayList<AnalogCandidate>([AnalogCandidate("CTR", "CVKH88")]), soon(),
            [("carreta", failing(calls)), ("exist", failing(calls))])
        @Expect(allDown.dropped[0].dropReason, Some("analog_cross_lists_unavailable"))
        @Expect(allDown.dropped[0].crossListState, Some("unavailable"))
    }

    @TestCase
    func reverseConfirmsFromTheAnalogsOwnPage(): Unit {
        let calls = AtomicInt64(0)
        let ajusa = ArrayList<AnalogCandidate>([AnalogCandidate("AJUSA", "13124500")])
        let (confirmed, unresolved, _) = reverseConfirmAgainstCrossLists("F801-13-111A", ajusa, soon(),
            [("carreta", answering(offersOf([("AJUSA", "13124500"), ("MAZDA", "F801-13-111A")]), calls)), ("exist", failing(calls))])
        @Expect(pairs(confirmed), ["AJUSA|carreta_reverse"])
        @Expect(unresolved.size, 0)
        @Expect(calls.load(), 1)
        let (viaExist, _, _) = reverseConfirmAgainstCrossLists("F801-13-111A", ajusa, soon(),
            [("carreta", answering(offersOf([("AJUSA", "13124500")]), calls)), ("exist", answering(offersOf([("MAZDA", "F80113111A")]), calls))])
        @Expect(viaExist[0].confirmedTier, Some("exist_reverse"))
        let echo = answering(offersOf([("AJUSA", "13124500")]), calls)
        @Expect(reverseConfirmAgainstCrossLists("F801-13-111A", ajusa, soon(), [("carreta", echo), ("exist", echo)])[1].size, 1)
        @Expect(reverseConfirmAgainstCrossLists("F801-13-111A", ajusa, soon(), [("carreta", failing(calls)), ("exist", failing(calls))])[1].size, 1)
        let queried = ArrayList<String>()
        let lock = Mutex()
        let recording: CrossSearch = { query: String, _: MonoTime =>
            synchronized(lock) {
                queried.add(query)
            }
            Array<Offer>()
        }
        reverseConfirmAgainstCrossLists("F801-13-111A", ArrayList<AnalogCandidate>([AnalogCandidate("AJUSA", "A-1"), AnalogCandidate("AJUSA", "A-2"),
            AnalogCandidate("BGA", "B-1"), AnalogCandidate("REINZ", "R-1")]), soon(), [("carreta", recording)], maxLookups: 2, concurrency: 1)
        @Expect(queried.toArray(), ["A-1", "B-1"])
        let (_, skipped, lookups) = reverseConfirmAgainstCrossLists("F801-13-111A", ajusa, deadlineIn(Duration.second * 5), [("carreta", failing(calls))])
        @Expect(lookups, 0)
        @Expect(skipped.size, 1)
    }
}

@Test
class AnalogCandidateTest {
    @TestCase
    func flattensCrossBucketsWithProvenance(): Unit {
        let candidates = crossCandidates()
        @Expect(candidates.size, 10)
        let bosch = realCandidate("NSIN0000628943")
        @Expect(bosch.brandName, "Bosch")
        @Expect(bosch.partNumber, "0 986 345 008")
        @Expect(bosch.inBrandList, true)
        @Expect(bosch.sourceBuckets.toArray() |> contains("crosses"), true)
        @Expect(bosch.sourceBuckets.toArray() |> contains("allCrosses"), true)
        @Expect(realCandidate("NSII0016040074").brandName, "Meat&Doria")
        let withAggregate = fixtureData("rossko-product-crosses").asObject()
        withAggregate.put("includedInAggregates", JsonValue.fromStr("[{\"brandName\": \"AggregateOnlyBrand\", \"partNumber\": \"AGG-0001\", \"guid\": \"NSIN_AGGREGATE_ONLY\"}]"))
        @Expect(flattenAnalogCandidates(withAggregate).size, 11)
        let noGuid = JsonValue.fromStr("{\"crosses\": [{\"brandName\": \"Hyundai/Kia\", \"partNumber\": \"94750-37000\"}], \"includedInAggregates\": [{\"brandName\": \"hyundai/kia\", \"partNumber\": \"9475037000\"}], \"brandList\": [\"Hyundai/Kia\"]}").asObject()
        let merged = flattenAnalogCandidates(noGuid)
        @Expect(merged.size, 1)
        @Expect(merged[0].guid, None<String>)
        @Expect(merged[0].sourceBuckets.toArray(), ["crosses", "includedInAggregates"])
        @Expect(flattenAnalogCandidates(JsonObject()).size, 0)
    }

    @TestCase
    func mapsTheVinCarToMakeModelAndYear(): Unit {
        let car = fixtureData("rossko-vin-car").asObject()
        let mapped = mapVinCarToClientCar(car).getOrThrow()
        @Expect((mapped.make, mapped.model, mapped.year) == ("KIA", "Rio", 2008), true)
        let attributes = jsonObjects(car.get("attributes"))
        let without = { drop: (JsonObject) -> Bool =>
            let copy = jsonCopy(car)
            copy.put("attributes", JsonArray(attributes |> filter { a: JsonObject => !drop(a) } |> map { a: JsonObject => (a as JsonValue).getOrThrow() } |> collectArrayList))
            copy
        }
        @Expect(mapVinCarToClientCar(without { a: JsonObject => jsonText(a, "key") == "model_year" })?.year, Some(2007))
        let junk = jsonCopy(car)
        junk.put("attributes", JsonArray(attributes |> map { a: JsonObject =>
            let copy = jsonCopy(a)
            if (jsonText(a, "key") == "model_year") {
                copy.put("value", JsonString("N/A"))
            }
            (copy as JsonValue).getOrThrow()
        } |> collectArrayList))
        @Expect(mapVinCarToClientCar(junk)?.year, Some(2007))
        @Expect(mapVinCarToClientCar(without { a: JsonObject => jsonText(a, "key") == "model_year" || jsonText(a, "key") == "date" }).isNone(), true)
        let noBrand = jsonCopy(car)
        noBrand.put("brand", JsonString(""))
        @Expect(mapVinCarToClientCar(noBrand).isNone(), true)
        @Expect(mapVinCarToClientCar(JsonObject()).isNone(), true)
    }

    @TestCase
    func matchesCarTypesByMakeModelAndYearRange(): Unit {
        let rio = jsonObjects(fixtureData("rossko-same-vehicle-cartypes"))
        @Expect(confirmAgainstCarTypes(rio, KIA_RIO).matched, true)
        @Expect(confirmAgainstCarTypes(rio, ClientCar("KIA", "Rio", 2005)).matched, true)
        @Expect(confirmAgainstCarTypes(rio, ClientCar("KIA", "Rio", 2004)).reason, "year_out_of_range")
        @Expect(confirmAgainstCarTypes(rio, ClientCar("  kia  ", " rio ", 2008)).matched, true)
        @Expect(confirmAgainstCarTypes(rio, ClientCar("TOYOTA", "Rio", 2008)).reason, "make_not_found")
        @Expect(confirmAgainstCarTypes(rio, ClientCar("KIA", "Telluride", 2008)).reason, "model_not_found")
        let bounded = jsonObjects(JsonValue.fromStr("[{\"name\": \"KIA\", \"carModels\": [{\"name\": \"RIO\", \"beginDate\": \"2005-03-01T00:00:00Z\", \"endDate\": \"2010-11-01T00:00:00Z\"}]}]"))
        @Expect(confirmAgainstCarTypes(bounded, ClientCar("KIA", "Rio", 2010)).matched, true)
        @Expect(confirmAgainstCarTypes(bounded, ClientCar("KIA", "Rio", 2011)).reason, "year_out_of_range")
        for (broken in ["[{\"name\": \"KIA\", \"carModels\": [{\"name\": \"RIO\", \"beginDate\": \"not-a-date\"}]}]",
            "[{\"name\": \"KIA\", \"carModels\": [{\"name\": \"RIO\", \"beginDate\": \"2005-03-01T00:00:00Z\", \"endDate\": \"not-a-date\"}]}]"]) {
            @Expect(confirmAgainstCarTypes(jsonObjects(JsonValue.fromStr(broken)), KIA_RIO).reason, "malformed_date")
        }
        @Expect(confirmAgainstCarTypes(ArrayList<JsonObject>(), KIA_RIO).reason, "abbreviated_evidence")
        @Expect(confirmAgainstCarTypes(jsonObjects(JsonValue.fromStr("[{\"name\": \"KIA\", \"carModels\": []}]")), KIA_RIO).reason, "abbreviated_evidence")
        @Expect(confirmAgainstCarTypes(rio, None).reason, "invalid_client_car")
    }

    @TestCase
    func matchesCrossOffersOnNormalizedBrandAndNumber(): Unit {
        @Expect(confirmAgainst(offersOf([("Bosch", "0 986 345 008")]), "Bosch", "0986345008"), "confirmed")
        @Expect(confirmAgainst(offersOf([("HYUNDAI-KIA", "94750-37000")]), "Hyundai/Kia", "94750-37000"), "confirmed")
        @Expect(confirmAgainst(offersOf([("Bosch", "0 986 345 001"), ("Bosch", "0-986-345-999")]), "Bosch", "0986345008"), "brand_mismatch")
        @Expect(confirmAgainst(offersOf([("Vernet", "OS3541")]), "Bosch", "0986345008"), "brand_absent")
        @Expect(confirmAgainst([], "Bosch", "0986345008"), "brand_absent")
        @Expect(confirmAgainst(offersOf([("Bosch", "X")]), "", "X"), "brand_absent")
        @Expect(confirmAgainst(offersOf([("Bosch", "0986345008")]), "Bosch", "different"), "brand_mismatch")
    }

    @TestCase
    func comparesEngineCodesAndDisplacements(): Unit {
        @Expect(engineStringsMatch("1.4 G4EE", "G4EE 1.4 16V"), true)
        @Expect(engineStringsMatch("1,6 G4ED", "1.6"), true)
        @Expect(engineStringsMatch("G4FC", "G4FCA"), true)
        @Expect(engineStringsMatch("1.4", "1.6 G4ED"), false)
        @Expect(engineStringsMatch("", "1.6"), false)
    }
}

@Test
class TieredAnalogVerificationTest {
    @TestCase
    func fetchesEachCardOnceAndReusesItInTierThree(): Unit {
        let analog = realCandidate("NSII0016040074")
        let fetches = AtomicInt64(0)
        let fetchCard: CardFetch = { _: String, _: MonoTime =>
            fetches.fetchAdd(1)
            analogCard("rossko-analog-productcard-confirmed")
        }
        let enrichment = enrichAnalogProductCards(ArrayList<AnalogCandidate>([analog, analog.copy()]), fetchCard, soon())
        @Expect(fetches.load(), 1)
        @Expect(enrichment.kept.size, 2)
        let mainPart = fixture("rossko-analog-productcard-confirmed").get("card").getOrThrow().asObject().get("mainPart").getOrThrow().asObject()
        @Expect(enrichment.kept[0].cardBrand, jsonText(mainPart, "brandName"))
        @Expect(enrichment.kept[0].cardPartName, jsonText(mainPart, "marketGroupName"))
        let calls = AtomicInt64(0)
        let result = verifyAnalogs(ORIGINAL_OEM, ArrayList<AnalogCandidate>([enrichment.kept[0]]), KIA_RIO, answering([], calls), answering([], calls), fetchCard, soon())
        @Expect(fetches.load(), 1)
        @Expect(result.kept[0].confirmedTier, Some("rossko"))
        @Expect(result.kept[0].images.size > 0, true)
        let noImages = analogCard("rossko-analog-productcard-confirmed")
        let bare = jsonCopy(mainPart)
        bare.put("images", JsonArray())
        let wrapped = JsonObject()
        wrapped.put("mainPart", bare)
        noImages.put("card", wrapped)
        let missing = enrichAnalogProductCards(ArrayList<AnalogCandidate>([analog]), { _: String, _: MonoTime => noImages }, soon())
        @Expect(missing.dropped[0].dropReason, Some("rossko_productcard_images_missing"))
    }

    @TestCase
    func walksCarretaThenExistThenRossko(): Unit {
        let calls = AtomicInt64(0)
        let noCards: CardFetch = { _: String, _: MonoTime =>
            calls.fetchAdd(100)
            JsonObject()
        }
        let empty = verifyAnalogs(ORIGINAL_OEM, ArrayList<AnalogCandidate>(), KIA_RIO, failing(calls), failing(calls), noCards, soon())
        @Expect(empty.kept.size + empty.dropped.size + calls.load(), 0)
        let bosch = realCandidate("NSIN0000628943")
        let vernet = realCandidate("NSII0007195483")
        let startvolt = realCandidate("NSII0018375066")
        let firstTwo = verifyAnalogs(ORIGINAL_OEM, ArrayList<AnalogCandidate>([bosch, vernet, startvolt]), KIA_RIO,
            answering(offersOf([("Bosch", "0 986 345 008"), ("Vernet", "SOME-OTHER-NUMBER")]), calls),
            answering(offersOf([("STARTVOLT", "VS-OE 0890")]), calls), noCards, soon())
        @Expect(calls.load(), 2)
        @Expect(pairs(firstTwo.kept), ["Bosch|carreta", "STARTVOLT|exist"])
        @Expect(firstTwo.dropped[0].tier, Some("carreta"))
        @Expect(firstTwo.dropped[0].dropReason, Some("carreta_brand_part_mismatch"))
        let existMismatch = verifyAnalogs(ORIGINAL_OEM, ArrayList<AnalogCandidate>([vernet]), KIA_RIO, answering([], calls),
            answering(offersOf([("Vernet", "DIFFERENT-NUMBER")]), calls), noCards, soon())
        @Expect(existMismatch.dropped[0].dropReason, Some("exist_brand_part_mismatch"))
        @Expect(calls.load(), 4)
        let carretaDown = verifyAnalogs(ORIGINAL_OEM, ArrayList<AnalogCandidate>([bosch, vernet]), KIA_RIO, failing(calls), failing(calls), noCards, soon())
        @Expect(carretaDown.dropped.toArray() |> all { candidate: AnalogCandidate => candidate.dropReason == Some("carreta_unavailable") }, true)
        @Expect(calls.load(), 5)
        let existDown = verifyAnalogs(ORIGINAL_OEM, ArrayList<AnalogCandidate>([vernet]), KIA_RIO, answering([], calls), failing(calls), noCards, soon())
        @Expect(existDown.dropped[0].dropReason, Some("exist_unavailable"))
        @Expect(calls.load(), 7)
    }

    @TestCase
    func decidesTierThreeFromTheAnalogsOwnCard(): Unit {
        let calls = AtomicInt64(0)
        let cards = HashMap<String, String>([("NSII0016040074", "rossko-analog-productcard-confirmed"),
            ("NSII0020693864", "rossko-analog-productcard-cartypes-mismatch"), ("NSIN0000628943", "rossko-analog-productcard-oem-mismatch")])
        let fetchCard: CardFetch = { guid: String, _: MonoTime =>
            calls.fetchAdd(1)
            analogCard(cards.get(guid) ?? throw VendorError("network", true))
        }
        let result = verifyAnalogs(ORIGINAL_OEM, ArrayList<AnalogCandidate>([realCandidate("NSII0016040074"), realCandidate("NSII0020693864"),
            realCandidate("NSIN0000628943")]), KIA_RIO, answering([], calls), answering([], calls), fetchCard, soon())
        @Expect(calls.load(), 5)
        @Expect(result.kept.size, 1)
        @Expect(result.kept[0].guid, Some("NSII0016040074"))
        @Expect(result.dropped.toArray() |> map { candidate: AnalogCandidate => candidate.dropReason ?? "" } |> collectArray,
            ["rossko_cartypes_year_out_of_range", "rossko_oem_not_confirmed"])
        let noGuid = realCandidate("NSII0007195483")
        noGuid.guid = None
        let unguided = verifyAnalogs(ORIGINAL_OEM, ArrayList<AnalogCandidate>([noGuid]), KIA_RIO, answering([], calls), answering([], calls), fetchCard, soon())
        @Expect(unguided.dropped[0].dropReason, Some("missing_analog_guid"))
        let partly = verifyAnalogs(ORIGINAL_OEM, ArrayList<AnalogCandidate>([realCandidate("NSII0016040074"), realCandidate("NSII0007195483")]), KIA_RIO,
            answering([], calls), answering([], calls), fetchCard, soon())
        @Expect(pairs(partly.kept), ["Meat&Doria|rossko"])
        @Expect(partly.dropped[0].dropReason, Some("rossko_productcard_unavailable"))
        let malformed = verifyAnalogs(ORIGINAL_OEM, ArrayList<AnalogCandidate>([realCandidate("NSII0016040074")]), KIA_RIO, answering([], calls),
            answering([], calls), { _: String, _: MonoTime => JsonValue.fromStr("{\"notCard\": true}").asObject() }, soon())
        @Expect(malformed.dropped[0].dropReason, Some("rossko_productcard_malformed"))
    }
}
