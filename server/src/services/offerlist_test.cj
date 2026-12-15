package carmax_server.services

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.parts.*
import carmax_server.util.*

func stockedOffer(brand: String, article: String, price: Int64, place!: String = "Астана", shown!: Bool = false): VendorOffer {
    let offer = pricedOffer("Колодки тормозные ${brand}", brand, article, price)
    offer.stocks[0].place = place
    offer.previouslyShown = shown
    offer
}

@Test
class OfferListTest {
    @TestCase
    func showsAstanaStockFirstAtTheRetailPrice(): Unit {
        let view = buildClientOfferView([stockedOffer("TRW", "A1", 12000, place: "Новосибирск"), stockedOffer("CTR", "B2", 12000)], 0.0)
        @Expect(view.locationMatched, true)
        @Expect(view.preferredCount, 1)
        @Expect(view.offers[0].brand, "CTR")
        let retail = numeric(view.offers[0].stocks[0].partPrice)
        @Expect(retail > 12000.0, true)
        let loyal = buildClientOfferView([stockedOffer("CTR", "B2", 12000)], 5.0)
        @Expect(numeric(loyal.offers[0].stocks[0].partPrice) < retail, true)
        let nowhere = buildClientOfferView([stockedOffer("TRW", "A1", 12000, place: "Москва")], 0.0)
        @Expect(nowhere.locationMatched, false)
        @Expect(clientPageEnd(0, 7, 10, 3), 3)
        @Expect(clientPageEnd(3, 7, 10, 3), 10)
    }

    @TestCase
    func groupsOffersByCountryWithCarMaxNotes(): Unit {
        let offers = [stockedOffer("TRW", "A1", 9000), stockedOffer("Mann-Filter", "A2", 11000), stockedOffer("CTR", "B2", 7000),
            stockedOffer("NoName", "C3", 15000)]
        let summary = formatCountryGroupSummary(offers, 0.0)
        @Expect(summary.startsWith("1) TRW\n Артикул: A1 (аналог)\n 💰 9"), true)
        @Expect(summary.contains("2) Mann-Filter\n Артикул: A2 (аналог)"), true)
        @Expect(summary.contains("4) NoName"), true)
        @Expect(summary.contains("📍 Наличие: Астана"), true)
        @Expect(summary.contains("вариант"), false)
        @Expect(summary.contains("OEM-номер"), false)
        let one = formatCountryGroupSummary([stockedOffer("TRW", "A1", 9000), stockedOffer("TRW", "A2", 11000)], 0.0)
        @Expect(one.startsWith("TRW — 2 варианта\n\n1) TRW\n Артикул: A1 (аналог)\n"), true)
        let original = stockedOffer("TOYOTA", "04465-33471", 20000)
        original.isOriginal = true
        let withOem = formatCountryGroupSummary([stockedOffer("CTR", "B2", 7000), original], 0.0)
        @Expect(withOem.startsWith("OEM-номер: 04465-33471\n\n1) CTR"), true)
        @Expect(withOem.contains("2) TOYOTA — оригинал\n Артикул: 04465-33471 (оригинал)"), true)
        @Expect(formatCountryGroupSummary([stockedOffer("CTR", "B2", 7000)], 0.0, oemNumber: "X-1").startsWith("OEM-номер: X-1\n\n"),
            true)
        let sectioned = formatCountryGroupSummary([stockedOffer("CTR", "B2", 7000), stockedOffer("TRW", "A1", 9000, shown: true)], 0.0)
        @Expect(sectioned.startsWith("Новые варианты с других складов\n\n1) CTR"), true)
        @Expect(sectioned.contains("Показывали ранее\n\n2) TRW"), true)
        let notes = OfferListNotes()
        notes.offers = offers
        notes.remainingCount = 2
        @Expect(formatOfferListNotes(notes), "Есть ещё 2 варианта. Напишите «покажи ещё», чтобы увидеть остальные.")
        notes.remainingCount = 0
        notes.compatibilityStatus = "original_only"
        @Expect(formatOfferListNotes(notes).endsWith("показаны только оригинальные предложения.\nЭто все доступные варианты."), true)
    }

    @TestCase
    func readsShowMoreOrdinalsAndCities(): Unit {
        for (text in ["покажи ещё", "Покажите ещё варианты", "а другие есть?", "другие поставщики", "show more", "ещё",
            "не подходит"]) {
            @Expect(isVendorExpansionIntent(text), true)
        }
        for (text in ["мне еще нужна передняя стойка стабилизатора", "дай ещё колодки", "колодки"]) {
            @Expect(isVendorExpansionIntent(text), false)
        }
        @Expect(findOrdinalValue("второй", 3), Some(2))
        @Expect(findOrdinalValue("вариант 2", 3), Some(2))
        @Expect(findOrdinalValue("2-й", 3), Some(2))
        @Expect(findOrdinalValue("5", 3), None<Int64>)
        @Expect(findOrdinalValue("2 шт", 3), None<Int64>)
        @Expect(cityFromPlace("г. Астана, ул. Сарыарка 6"), "Астана")
        @Expect(cityFromPlace("Склад Новосибирск"), "Новосибирск")
        @Expect(cityFromPlace("ул. Ленина 5"), "")
    }

    @TestCase
    func walksAFrozenListByPageAndCountry(): Unit {
        let snapshot = OfferNavSnapshot()
        snapshot.offers = (0..9) |> map { i: Int64 => stockedOffer(if (i % 2 == 0) { "TRW" } else { "CTR" }, "A${i}", 1000 + i) } |>
            collectArray
        @Expect(snapshot.pages.size, 2)
        let first = renderOfferNavLevel(snapshot, "p0").getOrThrow()
        @Expect(first.kind, "offers")
        @Expect(first.next, Some("p1"))
        @Expect(first.text.startsWith("1) TRW\n Артикул: A0 (аналог)"), true)
        @Expect(first.text.contains("Есть ещё 2 варианта"), true)
        @Expect(first.offerIndexes, [0, 1, 2, 3, 4, 5, 6])
        @Expect(first.groups.isEmpty(), true)
        let tag = readOfferNavTag("Список\n${first.tag(snapshot.id)}").getOrThrow()
        @Expect(tag.id, snapshot.id)
        @Expect(tag.next, Some("p1"))
        let opens = { text: String => typedOfferNavAction(snapshot, tag, text).flatMap { a: NavAction => a.open } }
        @Expect(opens("покажи ещё"), Some("p1"))
        @Expect(typedOfferNavAction(snapshot, tag, "второй").flatMap { a: NavAction => a.pick }, Some(1))
        let opened = renderOfferNavLevel(snapshot, "p0g1").getOrThrow()
        @Expect(opened.kind, "offers")
        @Expect(opened.parent, Some("p0"))
        @Expect(opened.text.startsWith("CTR — 3 варианта"), true)
        @Expect(opened.offerIndexes, [1, 3, 5])
        let inside = readOfferNavTag(opened.tag(snapshot.id)).getOrThrow()
        @Expect(typedOfferNavAction(snapshot, inside, "второй").flatMap { a: NavAction => a.pick }, Some(3))
        @Expect(offerNavEntry(snapshot, "p0g1", Some(4)).isNone(), true)
        @Expect(OfferNavSnapshot.fromJson(snapshot.json()).offers.size, 9)
        @Expect(parseOfferNavLevel("p1g12").isSome(), true)
        @Expect(parseOfferNavLevel("p123").isNone(), true)
    }

    @TestCase
    func picksTheOneOfferABrandNames(): Unit {
        let snapshot = OfferNavSnapshot()
        snapshot.offers = [stockedOffer("TRW", "A0", 1000), stockedOffer("CTR", "A1", 1100), stockedOffer("CTR", "A2", 1200),
            stockedOffer("Sangsin", "A3", 1300)]
        let tag = readOfferNavTag(renderOfferNavLevel(snapshot, "p0").getOrThrow().tag(snapshot.id)).getOrThrow()
        let pick = { text: String => typedOfferNavAction(snapshot, tag, text).flatMap { a: NavAction => a.pick } }
        @Expect(pick("Sangsin"), Some(3))
        @Expect(pick("trw"), Some(0))
        @Expect(pick("Sangsin хорошая?"), None<Int64>)
        @Expect(pick("CTR"), None<Int64>)
    }
}
