package carmax_server.services

import std.collection.*
import std.convert.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

func adminRequest(query: String): Request {
    Request("GET", "/api/admin/workspace/orders", "", HashMap<String, String>(), query, "", "")
}

func groupIds(page: JsonObject): Array<Int64> {
    jsonObjects(page.get("groups")) |> map { group: JsonObject => integer(group, "id") ?? 0 } |> collectArray
}

@Test
class AdminOrdersTest {
    @TestCase
    func readsOrderFiltersAndDropsUnknownValues(): Unit {
        let filters = parseOrderFilters(adminRequest("status=shipped&source=bogus&from=2026-12-01&to=12/12&repair=%2312&overdue=1"))
        @Expect(filters.state, "in_transit")
        @Expect(filters.status, "shipped")
        @Expect(filters.source, "all")
        @Expect(filters.from, "2026-12-01")
        @Expect(filters.to, "")
        @Expect(filters.repair, Some(12))
        @Expect(filters.overdue, true)
        @Expect(filters.hasLineFilters(), true)
        @Expect(articleKey("04465-33 471"), "0446533471")
        @Expect(csvCell("a,\"b\""), "\"a,\"\"b\"\"\"")
        @Expect(vendorLabel(" ROSSKO "), "Rossko")
        @Expect(vendorLabel(""), "Источник не указан")
    }

    @TestCase
    func groupsLinesIntoOrdersWithStatesAndPayments(): Unit {
        let db = freshOrderDb()
        let page = listOrders(db, OrderFilters(), 0, ORDER_PAGE_SIZE)
        @Expect(groupIds(page).size, 4)
        let counts = page.get("counts").getOrThrow().asObject()
        @Expect(jsonScalar(counts.get("all")), "4")
        let first = orderGroup(db, 1).getOrThrow()
        @Expect(jsonText(first, "state"), "partial")
        @Expect(jsonText(first, "payment"), "visit")
        @Expect(jsonText(first, "breakdown"), "получено 1 · заказано 1")
        let standalone = orderGroup(db, 3).getOrThrow()
        @Expect(jsonText(standalone, "payment"), "unpaid")
        @Expect(jsonObjects(standalone.get("lines")).size, 2)
        let byArticle = listOrders(db, parseOrderFilters(adminRequest("article=26300 35505")), 0, ORDER_PAGE_SIZE)
        @Expect(groupIds(byArticle), [3])
        let matched = jsonObjects(jsonObjects(byArticle.get("groups"))[0].get("lines")) |>
            filter { line: JsonObject => jsonTruthy(line.get("matched")) } |> count
        @Expect(matched, 1)
        let pending = listOrders(db, parseOrderFilters(adminRequest("state=pending")), 0, ORDER_PAGE_SIZE)
        @Expect(groupIds(pending), [4])
        let csv = ordersCsv(exportOrderGroups(db, OrderFilters()))
        @Expect(csv.contains("Фильтр масляный"), true)
        @Expect(csv.startsWith("\u{feff}Заказ,"), true)
    }

    @TestCase
    func listsProcurementLinesWithStatusCounts(): Unit {
        let db = freshOrderDb()
        let page = listProcurement(db, parseOrderFilters(adminRequest("status=pending")), 0, PROCUREMENT_PAGE_SIZE)
        @Expect(jsonObjects(page.get("lines")).size, 2)
        let counts = page.get("counts").getOrThrow().asObject()
        @Expect(jsonScalar(counts.get("all")), "7")
        @Expect(jsonScalar(page.get("total")), "2")
        let detail = procurementLine(db, 1).getOrThrow()
        @Expect(jsonObjects(detail.get("orderLines")).size, 1)
    }

    @TestCase
    func handsOverAndInstallsOnlyWhatTheRulesAllow(): Unit {
        let db = freshOrderDb()
        @Expect(workspaceCode { db.transaction<JsonObject> { markInstalled(db, 3, [5], "+77010000000") } }, "not_workshop_order")
        @Expect(workspaceCode { db.transaction<JsonObject> { markInstalled(db, 1, [2], "+77010000000") } }, "not_received")
        @Expect(workspaceCode { db.transaction<JsonObject> { markHandedOver(db, 1, Some([5]), "+77010000000") } },
            "line_not_in_order")
        let installed = db.transaction<JsonObject> { markInstalled(db, 1, [1], "+77010000000") }
        @Expect(jsonObjects(installed.get("installed")).size, 1)
        let handed = db.transaction<JsonObject> { markHandedOver(db, 3, None, "+77010000000") }
        @Expect(jsonTruthy(handed.get("whole")), true)
        @Expect(workspaceCode { db.transaction<JsonObject> { markHandedOver(db, 3, None, "+77010000000") } },
            "already_handed_over")
        let owed = Int64.parse(db.query("select ((outstanding * 100)::bigint)::text from order_balances where id = 3", [])[0] ??
            "0")
        db.transaction<JsonObject> { recordCustomerPayment(db, LedgerPayment(2, owed, "bank", None, None, Some("order:3"),
            "+77010000000", "settle-order-3")) }
        @Expect(db.query("select (completed_at is not null)::text from part_orders where id = 3", [])[0], Some("true"))
        let history = listOrders(db, parseOrderFilters(adminRequest("archive=history")), 0, ORDER_PAGE_SIZE)
        @Expect(groupIds(history), [3])
    }

    @TestCase
    func buysAnOfferForACustomerAndAttachesItToTheirVisit(): Unit {
        let db = freshOrderDb()
        let catalog = PadsCatalog()
        let request = PurchaseRequest()
        request.userId = 1
        request.reservationId = Some(1)
        request.guid = "NSIN1"
        request.offerKey = "NSIN2"
        request.stockKey = "0"
        request.quantity = 2
        request.price = discountedPrice(catalog.price(), loyaltyPercentOf(db, Some(1)))
        request.submissionKey = "purchase-0001"
        let load = { guid: String => catalog.load(guid) }
        let created = db.transaction<JsonObject> { createProcurementPurchase(db, request, load: load) }
        let orderId = integer(created, "partOrderId").getOrThrow()
        @Expect(db.query("select origin || ':' || reservation_id from part_orders where id = $1::int", [orderId.toString()])[0],
            Some("admin:1"))
        @Expect(workspaceCode { db.transaction<JsonObject> { createProcurementPurchase(db, request, load: load) } },
            "duplicate_submission")
        request.submissionKey = "purchase-0002"
        request.price = request.price + 100.0
        @Expect(workspaceCode { db.transaction<JsonObject> { createProcurementPurchase(db, request, load: load) } },
            "price_changed")
        request.reservationId = Some(4)
        @Expect(workspaceCode { db.transaction<JsonObject> { createProcurementPurchase(db, request, load: load) } },
            "repair_not_owned")
        let offers = procurementOffers(db, "NSIN1", Some(1), load: load)
        let stock = jsonObjects(jsonObjects(offers.get("analogs"))[0].get("stocks"))[0]
        @Expect(jsonText(stock, "warehouse"), "Склад Астана")
    }
}
