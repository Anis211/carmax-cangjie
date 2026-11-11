package carmax_server.parts

import std.unittest.*
import std.unittest.testmacro.*

func unstruck(text: String): String {
    text.replace("\u{336}", "")
}

func plain(text: String): String {
    unstruck(text).replace("\u{A0}", " ")
}

@Test
class RepairDiscountTest {
    @TestCase
    func marksTheCustomerPriceUpByThePercent(): Unit {
        @Expect(referencePriceFor(31000.0), Some(32550.0))
        @Expect(referencePriceFor(12000.0), Some(12600.0))
        @Expect(referencePriceFor(3400.0), Some(3570.0))
        @Expect(referencePriceFor(31000.0, percent: 2.5), Some(31775.0))
    }

    @TestCase
    func showsNothingToStrikeForANonsensePercentOrPrice(): Unit {
        for (percent in [0.0, -5.0, 100.0, Float64.NaN]) {
            @Expect(referencePriceFor(31000.0, percent: percent).isNone(), true)
        }
        @Expect(referencePriceFor(0.0, percent: 5.0).isNone(), true)
        @Expect(referencePriceFor(-10.0).isNone(), true)
    }

    @TestCase
    func neverChangesWhatTheCustomerIsCharged(): Unit {
        let quoted = summarizeRepairDiscount([PriceLine(31000.0, 2)])
        @Expect(quoted.total, 62000.0)
        @Expect(quoted.referenceTotal, 65100.0)
        @Expect(quoted.saved, 3100.0)
        let ordinary = summarizeRepairDiscount([PriceLine(31000.0, 2)], percent: 0.0)
        @Expect(ordinary.total, 62000.0)
        @Expect(ordinary.applied, false)
        @Expect(summarizeRepairDiscount([PriceLine(500.0, 0)]).total, 500.0)
    }

    @TestCase
    func theBlockStrikesTheReferenceAndPutsThePaidPriceLast(): Unit {
        let summary = summarizeRepairDiscount([PriceLine(31000.0, 1), PriceLine(12000.0, 2)])
        @Expect((summary.total, summary.referenceTotal, summary.saved) == (55000.0, 57750.0, 2750.0), true)
        let block = formatRepairDiscountBlock(summary)
        @Expect(plain(block).contains("Обычная цена: 57 750 ₸"), true)
        @Expect(plain(block).contains("(5%): −2 750 ₸"), true)
        @Expect(plain(block).contains("Ваша цена: 55 000 ₸"), true)
        let lines = block.split("\n")
        @Expect(unstruck(lines[0]) != lines[0], true)
        @Expect(unstruck(lines[lines.size - 1]), lines[lines.size - 1])
        @Expect(formatRepairDiscountBlock(summarizeRepairDiscount([PriceLine(31000.0, 1)], percent: 0.0)), "")
    }

    @TestCase
    func pairsTheStruckReferenceWithThePaidPrice(): Unit {
        @Expect(plain(formatReferencePricePair(31000.0)), "32 550 ₸ 31 000 ₸")
        @Expect(formatReferencePricePair(31000.0, percent: 0.0).contains("\u{336}"), false)
        @Expect(formatReferencePricePair(31000.0).endsWith("31\u{A0}000 ₸"), true)
        @Expect((formatPercent(5.0), formatPercent(2.5), formatPercent(7.25)) == ("5", "2.5", "7.25"), true)
    }
}
