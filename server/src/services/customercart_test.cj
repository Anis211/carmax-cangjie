package carmax_server.services

import std.collection.*
import std.convert.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.models.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

class PadsCatalog {
    var cost = 10000
    var inventory = 4

    func load(_: String): ProductOffers {
        let offer = VendorOffer()
        offer.source = "rossko"
        offer.guid = "NSIN2"
        offer.brand = "TRW"
        offer.article = "GDB3425"
        offer.name = "Колодки TRW"
        let stock = Stock()
        stock.partPrice = JsonInt(cost)
        stock.place = "Склад Астана"
        stock.inventory = JsonInt(inventory)
        stock.deliveryStart = "2026-12-12T10:00:00+05:00"
        offer.stocks.add(stock)
        ProductOffers(jsonObjectOf([("guid", JsonString("NSIN1")), ("article", JsonString("04465-33471")),
            ("isOriginal", JsonBool(true))]), [offer])
    }

    func price(): Float64 {
        applyRetailMargin(Float64(cost))
    }
}

func cartRequest(catalog: PadsCatalog, quantity: Int64, mutation: ?String): CatalogCartRequest {
    let request = CatalogCartRequest()
    request.guid = "NSIN1"
    request.offerKey = "NSIN2"
    request.stockKey = "0"
    request.quantity = quantity
    request.price = catalog.price()
    request.mutationId = mutation
    request.vin = "WBA8E1C55JA765432"
    request.vehicleLabel = "BMW 320i"
    request
}

func seededUser(db: Db, id: Int64): User {
    User(db.json("select to_jsonb(u)::text from users u where id = $1::int", [id.toString()]).asObject())
}

func cartCode(body: () -> Unit): String {
    try {
        body()
        ""
    } catch (e: CartError) {
        e.code
    }
}

@Test
class CustomerCartTest {
    @TestCase
    func addsChangesAndRemovesExactLines(): Unit {
        let db = freshOrderDb()
        let catalog = PadsCatalog()
        let load = { guid: String => catalog.load(guid) }
        let first = addCatalogOfferToCart(db, 1, cartRequest(catalog, 1, Some("mutation-0001")), 0.0, [], load: load)
        let again = addCatalogOfferToCart(db, 1, cartRequest(catalog, 1, Some("mutation-0001")), 0.0, [], load: load)
        @Expect("${first.applied}|${again.applied}", "true|false")
        let merged = addCatalogOfferToCart(db, 1, cartRequest(catalog, 2, Some("mutation-0002")), 0.0, [], load: load)
        let items = jsonObjects(merged.cart.get("items"))
        @Expect(items.size, 1)
        @Expect(jsonScalar(items[0].get("quantity")), "3")
        @Expect(jsonText(items[0], "article"), "")
        @Expect(jsonText((items[0].get("vehicle").getOrThrow() as JsonObject).getOrThrow(), "label"), "BMW 320i")
        @Expect(cartCode { => addCatalogOfferToCart(db, 1, cartRequest(catalog, 2, None), 0.0, [], load: load) }, "not_enough_stock")
        let stale = cartRequest(catalog, 1, None)
        stale.price = 1.0
        @Expect(cartCode { => addCatalogOfferToCart(db, 1, stale, 0.0, [], load: load) }, "price_changed")
        let itemId = first.itemId.getOrThrow()
        @Expect(jsonScalar(setCartItemQuantity(db, 1, itemId, 2, None).cart.get("itemCount")), "2")
        @Expect(cartCode { => setCartItemQuantity(db, 1, itemId, 0, None) }, "invalid_quantity")
        let removed = removeCartItemForAccount(db, 1, itemId, None)
        @Expect("${removed.applied}|${jsonScalar(removed.cart.get("lineCount"))}", "true|0")
        @Expect(removeCartItemForAccount(db, 1, itemId, None).applied, false)
        db.close()
    }

    @TestCase
    func checksOutThroughAReviewedConfirmation(): Unit {
        let db = freshOrderDb()
        let catalog = PadsCatalog()
        let load = { guid: String => catalog.load(guid) }
        let deps = CheckoutDeps(load, 0.0)
        let user = seededUser(db, 1)
        addCatalogOfferToCart(db, 1, cartRequest(catalog, 2, None), 0.0, [], load: load)
        catalog.cost = 11000
        let review = startCheckout(db, user, deps)
        @Expect(jsonText(review, "status"), "review")
        @Expect(jsonText(review, "message").contains("цена"), true)
        let prompt = (review.get("prompt").getOrThrow() as JsonObject).getOrThrow()
        let checkoutId = Int64.parse(jsonScalar(review.get("checkoutId")))
        let options = jsonObjects(prompt.get("options")) |> map { o: JsonObject => jsonText(o, "id") } |> collectArray
        @Expect(options, [CHECKOUT_ACCEPT, CHECKOUT_EDIT])
        let accepted = answerCheckout(db, user, checkoutId, jsonText(prompt, "nonce"), CHECKOUT_ACCEPT, deps)
        @Expect("${jsonText(accepted, "status")}|${jsonText(accepted, "reviewStatus")}", "applied|awaiting_confirmation")
        let nonce = jsonText((accepted.get("prompt").getOrThrow() as JsonObject).getOrThrow(), "nonce")
        @Expect(jsonText(answerCheckout(db, user, checkoutId, "stale-nonce-1", CHECKOUT_CONFIRM, deps), "status"), "stale")
        let placed = answerCheckout(db, user, checkoutId, nonce, CHECKOUT_CONFIRM, deps)
        @Expect(jsonText(placed, "status"), "placed")
        @Expect(jsonText(placed, "message").startsWith("✅ Заказ №"), true)
        let orderId = jsonScalar(placed.get("orderId"))
        @Expect(db.json("select to_jsonb(count(*))::text from part_order_items where part_order_id = $1::int", [orderId]).asInt()
            .getValue(), 1)
        @Expect(db.json("select to_jsonb(vin)::text from part_order_items where part_order_id = $1::int", [orderId]).asString()
            .getValue(), "WBA8E1C55JA765432")
        @Expect(jsonScalar(readCustomerCart(db, 1).get("lineCount")), "0")
        @Expect(jsonText(answerCheckout(db, user, checkoutId, nonce, CHECKOUT_CONFIRM, deps), "status"), "placed")
        @Expect(cartCode { => startCheckout(db, user, deps) }, "cart_empty")
        db.query("update users set is_verified = false where id = 2", [])
        addCatalogOfferToCart(db, 2, cartRequest(catalog, 1, None), 0.0, [], load: load)
        let unverified = startCheckout(db, seededUser(db, 2), deps)
        let first = jsonObjects((unverified.get("prompt").getOrThrow() as JsonObject).getOrThrow().get("options"))[0]
        @Expect(jsonText(first, "id"), CHECKOUT_PROFILE)
        db.close()
    }

    @TestCase
    func roundsToPacksAndCapsAtStock(): Unit {
        @Expect(orderableQuantity(3, 2, None), 4)
        @Expect(cartCode { => orderableQuantity(5, 1, Some(4)) }, "not_enough_stock")
        @Expect(cartCode { => orderableQuantity(100, 1, None) }, "invalid_quantity")
        @Expect(orderableQuantity(5, 1, Some(0)), 5)
        @Expect(lineKeyFor("g", "o", "", "1", None) != lineKeyFor("g", "o", "", "2", None), true)
        @Expect(jsonText(resolveCartVehicle("", "", []), "kind"), "none")
    }
}
