package carmax_server.parts

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.util.*

func confirmedOffer(tier: String, confirmedBy: Array<String>): VendorOffer {
    let offer = VendorOffer()
    offer.compatibility = jsonObjectOf([("status", JsonString("verified")), ("tier", JsonString(tier)),
        ("confirmedBy", JsonArray(confirmedBy |> map { t: String => (JsonString(t) as JsonValue).getOrThrow() } |> collectArrayList))])
    offer
}

@Test
class AnalogEvidenceTest {
    @TestCase
    func readsOneMakerUnderItsSpellings(): Unit {
        @Expect(normalizeBrand("LEMFÖRDER"), "LEMFORDER")
        @Expect(normalizeBrand("ZF Lemförder"), "LEMFORDER")
        @Expect(normalizeBrand("MANN-FILTER"), "MANN")
        @Expect(normalizeBrand("FEBI BILSTEIN"), "FEBI")
        @Expect(normalizeBrand("Hyundai/Kia"), "HYUNDAIKIA")
        @Expect(normalizeBrand("MOBIS"), "HYUNDAIKIA")
        @Expect(normalizeBrand("AG"), "AG")
        @Expect(sameBrand("Kayaba", "KYB"), true)
        @Expect(sameBrand("TRW", "TRW Automotive"), true)
        @Expect(sameBrand("", ""), false)
    }

    @TestCase
    func treatsALettersOnlySuffixAsTheSamePart(): Unit {
        @Expect(isArticleVariant("FA4791", "FA 4791-C"), true)
        @Expect(isArticleVariant("LAC332", "LAC-332C"), true)
        @Expect(isArticleVariant("GDB1234", "GDB12345"), false)
        @Expect(isArticleVariant("AB12", "AB12C"), false)
        @Expect(isArticleVariant("FA4791", "FA4791"), false)
    }

    @TestCase
    func tellsAnIndependentCatalogFromTheVendorsOwnList(): Unit {
        @Expect(isCatalogConfirmedOffer(confirmedOffer("rossko", ["rossko"])), true)
        @Expect(isIndependentlyConfirmedOffer(confirmedOffer("rossko", ["rossko"])), false)
        @Expect(isIndependentlyConfirmedOffer(confirmedOffer("rossko", ["rossko", "exist"])), true)
        @Expect(isCatalogConfirmedOffer(confirmedOffer("gemini_web_grounded", [])), false)
        @Expect(isCatalogConfirmedOffer(VendorOffer()), false)
    }
}
