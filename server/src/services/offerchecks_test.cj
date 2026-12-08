package carmax_server.services

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.parts.*
import carmax_server.util.*
import carmax_server.vendors.*

let PADS_OEM = "04465-33471"
let ATE_PAYLOAD = "{\"products\": [{\"id\": 7, \"article\": \"A-7\", \"brand\": \"ATE\", \"name\": \"Колодки передние\", " +
    "\"stocks\": [{\"basePrice\": 9000, \"name\": \"Астана\"}]}], \"analogs\": []}"

func offerOf(source: String, brand: String, article: String, name: String): VendorOffer {
    let offer = VendorOffer()
    offer.source = source
    offer.sources = ArrayList<String>([source])
    offer.brand = brand
    offer.article = article
    offer.name = name
    let stock = Stock()
    stock.place = "Astana"
    stock.partPrice = JsonFloat(10000.0)
    offer.stocks.add(stock)
    offer
}

func padsOffers(): MergedOffers {
    MergedOffers(OriginalPart("Колодки тормозные", "TOYOTA", "NSIN1", PADS_OEM), ArrayList<VendorOffer>([
        offerOf("rossko", "TOYOTA", PADS_OEM, "Колодки тормозные передние"), offerOf("rossko", "TRW", "GDB3425", "Колодки тормозные передние"),
        offerOf("alatrade", "BOSCH", "B-1", "Колодки тормозные задние"), offerOf("shatem", "FEBI", "F-1", "Колодки"),
        offerOf("shatem", "FEBI", "F-1", "Колодки дисковые передние FEBI оригинальное качество"),
        offerOf("rossko", "LPR", "L-9", "Пружина колодки передней")]), 0, HashMap<String, Int64>())
}

func verifiedPads(): Compatibility {
    let compatibility = Compatibility()
    compatibility.status = "verified"
    compatibility.targetOem = PADS_OEM
    compatibility.targetNsi = "NSIN1"
    for ((brand, article) in [("TRW", "GDB3425"), ("BOSCH", "B-1"), ("FEBI", "F-1")]) {
        compatibility.kept.add(AnalogCandidate(brand, article).confirmed("carreta"))
    }
    compatibility.kept.add(AnalogCandidate("LPR", "L-9").confirmed("rossko"))
    compatibility.crossLists["carreta"] = [Offer("ATE", "A-7", None, "Колодки"), Offer("TRW", "GDB3425", None, "Колодки")]
    compatibility
}

class FakeOfferChecks {
    let identityCalls = ArrayList<Bool>()
    var rejectAllFirst = false
    var fitmentApplicable = true
    var compatibility = verifiedPads()

    func checks(): OfferChecks {
        OfferChecks({ _: String, _: ?CarContext, _: String, _: ArrayList<AnalogCandidate>, _: String, _: String, _: ?PartQuery, _: String =>
            compatibility
        }, { _: String, offers: Array<VendorOffer>, _: Bool, fresh: Bool =>
            identityCalls.add(fresh)
            if (rejectAllFirst && !fresh) {
                IdentityOutcome([], true, 0)
            } else {
                IdentityOutcome(offers |> filter { o: VendorOffer => !o.name.startsWith("Пружина") } |> collectArray, true, 0)
            }
        }, { offers: Array<VendorOffer>, _: Bool =>
            let scores = AnalogScores()
            scores.offers = ArrayList<VendorOffer>(offers)
            scores
        }, { _: String => JsonValue.fromStr(ATE_PAYLOAD).asObject() }, { _: String, _: String =>
            FitmentGate(fitmentApplicable, if (fitmentApplicable) { "rossko_confirmed" } else { "both_reject" },
                FitmentVerdict(fitmentApplicable, "cartypes_x"), WebFitment.unknown("not_needed"))
        })
    }
}

func catalogResolution(): OemResolution {
    let resolution = OemResolution()
    resolution.partNumber = PADS_OEM
    resolution.selected = JsonValue.fromStr("{\"id\": \"NSIN1\", \"partNumber\": \"04465-33471\", \"goodsName\": \"Колодки тормозные передние\"}").asObject()
    resolution
}

func articles(offers: ArrayList<VendorOffer>): Array<String> {
    offers.toArray() |> map { o: VendorOffer => o.article } |> collectArray
}

@Test
class OfferChecksTest {
    @TestCase
    func keepsOnlyVerifiedSameSideSameKindOffersAndRescuesTheShortList(): Unit {
        let fake = FakeOfferChecks()
        let result = checkVendorOffers(fake.checks(), padsOffers(), catalogResolution(), "колодки передние", "",
            Some(buildSearchIntent("колодки передние")))
        @Expect(articles(result.offers), [PADS_OEM, "GDB3425", "F-1", "A-7"])
        @Expect(result.offers[0].isOriginal, true)
        @Expect(result.offers[2].name, "Колодки дисковые передние FEBI оригинальное качество")
        @Expect(jsonText(result.offers[3].compatibility.asObject(), "tier"), "carreta")
        @Expect(jsonText(result.offers[0].storedCompatibility.asObject(), "status"), "verified")
        @Expect((result.original.article, result.original.guid) == (PADS_OEM, "NSIN1"), true)
        @Expect((result.mergedCount, result.verifiedAnalogs) == (5, 4), true)
    }

    @TestCase
    func keepsWhatASecondCatalogListsOverTheIdentityModel(): Unit {
        let fake = FakeOfferChecks()
        fake.compatibility.kept.removeIf { c: AnalogCandidate => c.brandName == "LPR" }
        fake.compatibility.kept.add(AnalogCandidate("LPR", "L-9").confirmed("exist"))
        let result = checkVendorOffers(fake.checks(), padsOffers(), catalogResolution(), "колодки передние", "", None)
        @Expect(articles(result.offers).contains("L-9"), true)
        let outage = FakeOfferChecks()
        let unchecked = AnalogCandidate("BOSCH", "B-1")
        unchecked.unverified = true
        unchecked.verificationReason = "catalog_unavailable"
        outage.compatibility.kept.removeIf { c: AnalogCandidate => c.brandName == "BOSCH" }
        outage.compatibility.kept.add(unchecked)
        outage.compatibility.dropped.add(AnalogCandidate("ATE", "A-0").dropped("analog_cross_lists_unavailable"))
        let (retained, verified) = filterOffersByCompatibility(mergeForClient(padsOffers().analogs), outage.compatibility, PADS_OEM)
        @Expect(verified, 3)
        @Expect(retained.toArray() |> filter { o: VendorOffer => jsonText(o.compatibility.asObject(), "status") == "unverified" } |>
            map { o: VendorOffer => o.article } |> collectArray, ["B-1"])
        @Expect(droppedOnEvidence(outage.compatibility), 0)
    }

    @TestCase
    func retriesAnIdentityCheckThatRejectedEverything(): Unit {
        let fake = FakeOfferChecks()
        fake.rejectAllFirst = true
        let result = checkVendorOffers(fake.checks(), padsOffers(), catalogResolution(), "колодки передние", "", None)
        @Expect(fake.identityCalls.toArray()[..2], [false, true])
        @Expect(result.offers.size > 1, true)
    }

    @TestCase
    func holdsAGeminiNumberToStockAndFitment(): Unit {
        let fake = FakeOfferChecks()
        let resolution = catalogResolution()
        resolution.fallback = OemResult()
        let empty = MergedOffers(None, ArrayList<VendorOffer>(), 0, HashMap<String, Int64>())
        let noStock = try { checkVendorOffers(fake.checks(), empty, resolution, "колодки", "", None); "" } catch (e: PartSearchError) { e.code }
        @Expect(noStock, "no_part_found")
        fake.fitmentApplicable = false
        let unfit = try { checkVendorOffers(fake.checks(), padsOffers(), resolution, "колодки", "", None); "" } catch (e: PartSearchError) { e.code }
        @Expect(unfit, "oem_fitment_unverified")
        fake.fitmentApplicable = true
        @Expect(checkVendorOffers(fake.checks(), padsOffers(), resolution, "колодки", "", None).offers.isEmpty(), false)
    }

    @TestCase
    func choosesRescuePairsAndRestoresStoredCompatibility(): Unit {
        let lists = HashMap<String, Array<Offer>>([("carreta", [Offer("ATE", "A-7", None, ""), Offer("TRW", "GDB3425", None, ""),
            Offer("NIPPARTS", "N-2", None, ""), Offer("TOYOTA", PADS_OEM, None, "")]), ("exist", [Offer("NIPPARTS", "N-3", None, "")])])
        let dropped = [AnalogCandidate("ATE", "A-0").dropped("cross_list_brand_part_mismatch")]
        let pairs = selectRescuePairs(lists, [offerOf("rossko", "TRW", "GDB3425", "x")], dropped, PADS_OEM)
        @Expect(pairs |> map { p: RescuePair => "${p.brandName}:${p.partNumber}" } |> collectArray, ["ATE:A-7"])
        let (retained, _) = filterOffersByCompatibility(mergeForClient(padsOffers().analogs), verifiedPads(), PADS_OEM)
        let restored = extractStoredCompatibility(retained).getOrThrow()
        @Expect((restored.status, restored.targetNsi, restored.kept.size) == ("verified", "NSIN1", 4), true)
        @Expect(resolveIdentityReferenceName(None, Some(OriginalPart("0446533471", "", "", "")), "колодки") == ("колодки", "client_query"), true)
        @Expect(resolveIdentityReferenceName(catalogResolution().selected, None, "колодки")[1], "catalog_part_name")
    }

    @TestCase
    func remembersIdentityVerdictsPerReferenceName(): Unit {
        let db = freshDb()
        let calls = ArrayList<String>()
        let task = taskWith(db, ["{\"keepIndexes\": [0]}"], calls)
        let offers = [offerOf("rossko", "TRW", "GDB3425", "Колодки"), offerOf("rossko", "LPR", "L-9", "Пружина")]
        let first = cachedOfferIdentity(db, task, "Колодки тормозные", offers, false, false)
        @Expect((first.kept.size, first.applied, calls.size) == (1, true, 1), true)
        let refreshed = cachedOfferIdentity(db, taskWith(db, ["{\"keepIndexes\": []}"], ArrayList<String>()), "Колодки тормозные",
            [offers[1]], false, true)
        @Expect(refreshed.kept.size, 0)
        let second = cachedOfferIdentity(db, None, "колодки   ТОРМОЗНЫЕ", offers, false, false)
        @Expect((second.kept.size, second.cachedCount) == (1, 2), true)
        let failOpen = cachedOfferIdentity(db, taskWith(db, ["{\"keepIndexes\": []}"], ArrayList<String>()), "свечи", offers, true, true)
        @Expect((failOpen.kept.size, failOpen.applied) == (2, false), true)
        db.close()
    }
}
