package carmax_server.services

import std.unittest.*
import std.unittest.testmacro.*

@Test
class ServicesTest {
    @TestCase
    func ranksLoyaltyByPurchasesOrSpend(): Unit {
        let none = resolveLoyaltyCard(0, 0.0)
        @Expect(none.hasCard, false)
        @Expect(none.next?.key, Some("start"))
        @Expect(none.purchasesRemaining, 1)

        let start = resolveLoyaltyCard(2, 88500.0)
        @Expect(start.tier.key, "start")
        @Expect(start.next?.key, Some("silver"))
        @Expect(start.purchasesRemaining, 1)
        @Expect(start.spendRemaining, Some(61500.0))
        @Expect(start.progress, 0.59)

        @Expect(resolveLoyaltyCard(1, 400000.0).tier.key, "gold")
        @Expect(resolveLoyaltyCard(10, 0.0).tier.percent, 11)

        let top = resolveLoyaltyCard(16, 0.0)
        @Expect(top.tier.key, "max")
        @Expect(top.next.isNone(), true)
        @Expect(top.progress, 1.0)
    }

    @TestCase
    func looksUpTypicalPartLifespans(): Unit {
        @Expect(typicalLifespan("Колодки тормозные передние")?.minKm, Some(30000))
        @Expect(typicalLifespan("Фильтр масляный")?.maxKm, Some(10000))
        @Expect(typicalLifespan("Фильтр салонный угольный")?.maxKm, Some(30000))
        @Expect(typicalLifespan("Гайка ступицы").isNone(), true)
    }

    @TestCase
    func cleansNamesAndMasksPhones(): Unit {
        @Expect(normalizeName("  Новый \t  Клиент \n"), "Новый Клиент")
        @Expect(maskPhone("+77011000001"), "+7******0001")
        @Expect(maskPhone("123"), "***")
    }
}
