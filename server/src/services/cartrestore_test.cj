package carmax_server.services

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*
import carmax_server.util.*

func removalOf(id: Int64, partName: String, brand: String, article: String): CartRemoval {
    CartRemoval(id, partName, brand, article, CartItem())
}

func radiatorLine(): CartItem {
    let line = CartItem()
    line.partName = "Радиатор отопителя"
    line.brand = "LUZAR"
    line.article = "LRH0118"
    line.partPrice = 18400.0
    line.vendorPartPrice = 15000.0
    line
}

@Test
class CartRestoreTest {
    @TestCase
    func tellsARestoreFromACartReadBack(): Unit {
        let text = "радиатор печки обратно в корзину добавь"
        @Expect(isCartRestoreIntent(text), true)
        @Expect(isCartReviewIntent(text), false)
        for (asked in ["верни радиатор", "верните радиатор печки", "добавь его назад", "восстанови позицию", "put it back",
            "add them back to the cart"]) {
            @Expect(isCartRestoreIntent(asked), true)
        }
        @Expect(isCartReviewIntent("покажи корзину"), true)
        @Expect(isCartReviewIntent("что я выбрал"), true)
        @Expect(isCartRestoreIntent("покажи корзину"), false)
        @Expect(isCartRestoreIntent("нужен радиатор печки"), false)
        @Expect(isCartRestoreIntent("колодки передние"), false)
    }

    @TestCase
    func vetoesRemovingALineTheCustomerAskedToKeep(): Unit {
        let text = "диски не нужны а радиатор оставь"
        @Expect(namesKeptPart(text, "Радиатор отопителя"), true)
        @Expect(namesKeptPart(text, "Диски тормозные задние"), false)
        @Expect(isCartEditIntent("оставьте только один датчик"), true)
        @Expect(namesKeptPart("оставьте только один датчик", "Датчик кислородный"), false)
        @Expect(namesKeptPart("оставь как есть", "Радиатор отопителя"), false)
        @Expect(namesKeptPart("убери всё", "Радиатор отопителя"), false)
    }

    @TestCase
    func findsTheRemovedLineTheCustomerMeans(): Unit {
        let removals = [removalOf(7, "Радиатор отопителя", "LUZAR", "LRH0118"),
            removalOf(8, "Диски тормозные задние", "TRW", "DF4050")]
        let found = { text: String => matchCartRemoval(removals, text).map { row: CartRemoval => row.id } ?? 0 }
        @Expect(found("радиатор печки"), 7)
        @Expect(found("радиатора"), 7)
        @Expect(found("радиатор печки обратно в корзину добавь"), 7)
        @Expect(found("верни диски назад"), 8)
        @Expect(found("LRH0118"), 7)
        @Expect(found("фильтр масляный"), 0)
    }

    @TestCase
    func putsARemovedLineBackAtItsQuotedPrice(): Unit {
        let db = plannerDb()
        let row = plannerRow(db, "chat-1")
        let oil = CartItem()
        oil.partName = "Фильтр масляный"
        oil.brand = "Mann"
        oil.article = "W7015"
        oil.partPrice = 925.0
        let cart = addCartItems(db, row, [radiatorLine(), oil]).getOrThrow()
        removeCartItem(db, row, cart.items[0].id)
        let removals = getCartRemovals(db, row)
        @Expect(removals.size, 1)
        @Expect(removals[0].article, "LRH0118")
        let restored = restoreCartItem(db, row, matchCartRemoval(removals, "радиатор печки").getOrThrow()).getOrThrow()
        @Expect(restored.itemCount, 2)
        let back = (restored.items |> filter { line: CartItem => line.article == "LRH0118" } |> first).getOrThrow()
        @Expect("${back.partName}|${back.partPrice}|${back.vendorPartPrice}", "Радиатор отопителя|18400.000000|15000.000000")
        @Expect(getCartRemovals(db, row).size, 0)
        let emptied = getCart(db, row).getOrThrow()
        for (line in emptied.items) {
            removeCartItem(db, row, line.id)
        }
        let planner = CartPlanner(db, None, { id: String => plannerRow(db, id) })
        let routed = planner.plan(plannerTurn(row, "верни опору двигателя", ""))
        @Expect(routed.forcedTool, Some("restore_to_cart"))
        @Expect(jsonText(routed.forcedArgs, "partName"), "верни опору двигателя")
        db.close()
    }
}
