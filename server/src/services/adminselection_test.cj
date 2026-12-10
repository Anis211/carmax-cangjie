package carmax_server.services

import std.collection.*
import std.convert.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

func selectionJson(text: String): JsonObject {
    JsonValue.fromStr(text).asObject()
}

@Test
class AdminSelectionTest {
    @TestCase
    func buildsOrderContextAndResolvesVehicles(): Unit {
        @Expect(cleanSelectionVin(" jt2bf22k1-w0123456 "), "JT2BF22K1W0123456")
        @Expect(isCatalogVin("JT2BF22K1W012345O"), false)
        let db = freshOrderDb()
        let context = orderSelectionContext(db, 1).getOrThrow()
        let vehicles = jsonObjects(context.get("vehicles"))
        @Expect(vehicles.size, 1)
        @Expect(jsonText(vehicles[0], "vin"), "JT2BF22K1W0123456")
        @Expect(integer(vehicles[0], "carId"), Some(1))
        let order = resolveSelectionVehicle(db, context, selectionJson("{\"kind\": \"order\", \"vin\": \"JT2BF22K1W0123456\"}"))
        @Expect(jsonText(order, "key"), "order:JT2BF22K1W0123456")
        @Expect(workspaceCode { resolveSelectionVehicle(db, context, selectionJson("{\"kind\": \"order\", \"vin\": \"X\"}")) },
            "vehicle_not_in_order")
        let entered = resolveSelectionVehicle(db, context, selectionJson("{\"kind\": \"entered\", \"vin\": \"KMHJ3815AKU887701\", " +
            "\"label\": \"Hyundai  Tucson\"}"))
        @Expect(jsonText(entered, "label"), "Hyundai Tucson")
        @Expect(workspaceCode { resolveSelectionVehicle(db, context, selectionJson("{\"kind\": \"reference\", \"vin\": " +
            "\"KMHJ3815AKU887701\", \"referenceId\": 999}")) }, "invalid_reference")
        @Expect(orderSelectionContext(db, 999).isNone(), true)
    }

    @TestCase
    func managesTheSelectionCartAndDemoReview(): Unit {
        let db = freshOrderDb()
        let context = orderSelectionContext(db, 1).getOrThrow()
        let vehicle = resolveSelectionVehicle(db, context, selectionJson("{\"kind\": \"order\", \"vin\": \"JT2BF22K1W0123456\"}"))
        let offer = selectionJson("{\"brand\": \"TRW\", \"article\": \"GDB3425\", \"name\": \"Колодки\", \"supplier\": \"Rossko\", " +
            "\"warehouse\": \"Алматы\", \"inventory\": 3, \"unitCost\": 10000, \"imageUrl\": \"javascript:x\", " +
            "\"deliveryStart\": \"2026-12-12T10:00:00Z\"}")
        let first = addCatalogSelection(db, "admin", context, vehicle, offer, Some(1), Some(1))
        let again = addCatalogSelection(db, "admin", context, vehicle, offer, Some(2), Some(1))
        @Expect(integer(again, "itemId"), integer(first, "itemId"))
        @Expect(jsonTruthy(again.get("merged")), true)
        @Expect(workspaceCode { addCatalogSelection(db, "admin", context, vehicle, offer, Some(1), Some(1)) }, "not_enough_stock")
        @Expect(workspaceCode { addCatalogSelection(db, "admin", context, vehicle, offer, Some(1), Some(77)) },
            "request_line_not_in_order")
        let itemId = integer(first, "itemId").getOrThrow()
        let cart = readSelection(db, "admin", context)
        @Expect(integer(cart, "itemCount"), Some(3))
        let items = jsonObjects(cart.get("items"))
        @Expect(items[0].get("imageUrl").getOrThrow() is JsonNull, true)
        @Expect(jsonText(objectAt(items[0].get("supplier")), "label"), "Rossko")
        @Expect(jsonTruthy(cart.get("customerTotalComplete")), true)
        @Expect(readSelection(db, "other", context).get("items").getOrThrow().asArray().size(), 0)
        setSelectionQuantity(db, "admin", 1, itemId, Some(1))
        let second = addCatalogSelection(db, "admin", context, vehicle, offer, Some(1), Some(2))
        let merged = setSelectionRequestLine(db, "admin", context, integer(second, "itemId").getOrThrow(), Some(1))
        @Expect(jsonTruthy(merged.get("merged")), true)
        @Expect(integer(readSelection(db, "admin", context), "itemCount"), Some(2))
        let review = demoOrderReview(db, "admin", context)
        @Expect(jsonObjects(review.get("groups")).size, 1)
        @Expect(jsonText(jsonObjects(review.get("vehicles"))[0], "caption"), "Toyota Camry 2019 · JT2BF22K1W0123456")
        @Expect(jsonText(confirmDemoOrder(db, "admin", context), "status"), "demo_complete")
        removeSelection(db, "admin", 1, itemId)
        @Expect(jsonText(confirmDemoOrder(db, "admin", context), "status"), "empty")
        @Expect(workspaceCode { removeSelection(db, "admin", 1, itemId) }, "item_not_found")
    }

    @TestCase
    func opensOrderPartsSearchesAndAddsCandidates(): Unit {
        let db = freshOrderDb()
        db.query("update part_order_items set status = 'pending' where id = 2", [])
        let context = orderSelectionContext(db, 1).getOrThrow()
        let vehicle = resolveSelectionVehicle(db, context, selectionJson("{\"kind\": \"order\", \"vin\": \"JT2BF22K1W0123456\"}"))
        let opened = openOrderPartsRequest(db, context, vehicle, "admin")
        @Expect(jsonTruthy(opened.get("created")), true)
        @Expect(integer(opened, "queued"), Some(1))
        let requestId = integer(opened, "requestId").getOrThrow()
        @Expect(integer(openOrderPartsRequest(db, context, vehicle, "admin"), "requestId"), Some(requestId))
        let line = db.query("select id::text from parts_request_lines where request_id = $1::int and order_item_id = 2",
            [requestId.toString()])[0].getOrThrow()
        let batch = db.query("insert into parts_search_batches (request_id, request_revision, submission_key) values ($1::int, 1, " +
            "'k-12345678') returning id::text", [requestId.toString()])[0].getOrThrow()
        let job = db.query("insert into parts_search_jobs (batch_id, request_id, line_id, request_revision, line_revision, query, " +
            "status) values ($1::int, $2::int, $3::int, 1, 1, 'Диск', 'found') returning id::text", [batch, requestId.toString(),
            line])[0].getOrThrow()
        let candidate = Int64.parse(db.query("insert into parts_search_candidates (job_id, line_id, rank, brand, article, name, " +
            "source, verdict, vendor_price, availability) values ($1::int, $2::int, 1, 'BREMBO', '09.A532.11', 'Диск', 'rossko', " +
            "'verified', 20000, 2) returning id::text", [job, line])[0].getOrThrow())
        let added = addCandidateSelection(db, "admin", context, candidate, Some(2))
        let cart = readSelection(db, "admin", context)
        let item = jsonObjects(cart.get("items"))[0]
        @Expect(integer(item, "id"), integer(added, "itemId"))
        @Expect(integer(objectAt(item.get("requestItem")), "id"), Some(2))
        @Expect(jsonText(item, "source"), "maxibot")
        @Expect(workspaceCode { addCandidateSelection(db, "admin", context, candidate, Some(1)) }, "not_enough_stock")
        @Expect(workspaceCode { addCandidateSelection(db, "admin", orderSelectionContext(db, 2).getOrThrow(), candidate, Some(1)) },
            "candidate_not_found")
    }
}
