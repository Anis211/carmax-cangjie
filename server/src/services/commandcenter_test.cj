package carmax_server.services

import std.collection.*
import std.convert.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

func recordBody(text: String): JsonObject {
    JsonValue.fromStr(text).asObject()
}

@Test
class CommandCenterTest {
    @TestCase
    func listsBookingsPartOrdersAndTheDashboard(): Unit {
        let db = freshOrderDb()
        let today = todayBookings(db)
        @Expect(jsonObjects(today.get("active")).size >= 1, true)
        @Expect(jsonText(jsonObjects(today.get("active"))[0], "status"), "in-progress")
        let page = bookingsPage(db, BookingQuery(0, 2, "", "date", "", "all"))
        @Expect(jsonObjects(page.get("bookings")).size, 2)
        @Expect(jsonTruthy(page.get("hasMore")), true)
        @Expect((integer(objectAt(page.get("counts")), "all") ?? 0) >= 4, true)
        let byPlate = bookingsPage(db, BookingQuery(0, 20, "789ghi", "client", "asc", "all"))
        @Expect(jsonObjects(byPlate.get("bookings")).size, 1)
        let byPhone = bookingsPage(db, BookingQuery(0, 20, "+7 701 100 00 03", "date", "", "all"))
        @Expect(jsonObjects(byPhone.get("bookings")).size >= 1, true)
        let overdue = bookingsPage(db, BookingQuery(0, 20, "", "status", "", "overdue"))
        @Expect(jsonObjects(overdue.get("bookings")) |> all { b: JsonObject => jsonTruthy(b.get("isOverdue")) }, true)
        let detail = bookingDetail(db, 1).getOrThrow()
        @Expect(jsonText(detail, "reservationCode"), "DEMO-C1-TODAY")
        @Expect(jsonObjects(detail.get("purchasedParts")).size >= 1, true)
        @Expect(bookingDetail(db, 999).isNone(), true)
        @Expect(jsonObjects(partOrdersPage(db, false, 0, 2).get("orders")).size, 2)
        for (period in ["today", "week", "month", "all"]) {
            let dashboard = operationsDashboard(db, period)
            @Expect(objectAt(dashboard.get("sessions")).get("active").isSome(), true)
            @Expect(jsonObjects(objectAt(dashboard.get("workers")).get("workers")).size, 3)
        }
        @Expect(workspaceCode { operationsDashboard(db, "year") }, "invalid_period")
    }

    @TestCase
    func editsAndDeletesRepairRecords(): Unit {
        let db = freshOrderDb()
        @Expect(workspaceCode { parseRecordEdit(recordBody("{\"recordType\": \"user\", \"recordId\": 1, \"patch\": {\"x\": 1}}")) },
            "invalid_mutation")
        @Expect(workspaceCode { parseRecordEdit(recordBody("{\"recordType\": \"reservation\", \"recordId\": 1, \"patch\": " +
            "{\"reservation_id\": \"X\"}}")) }, "invalid_mutation")
        let notes = parseRecordEdit(recordBody("{\"recordType\": \"reservation\", \"recordId\": 2, \"patch\": {\"notes\": " +
            "[\"Перезвонить \\\"срочно\\\"\"], \"client_car_year\": 2015}}"))
        @Expect(applyRecordEdit(db, notes), Some(2))
        @Expect(db.query("select notes[1] from reservations where id = 2", [])[0], Some("Перезвонить \"срочно\""))
        let work = db.query("select work_id from reservation_repair_works where reservation_id = 1 order by id limit 1", [])[0]
            .getOrThrow()
        let costEdit = parseRecordEdit(recordBody("{\"recordType\": \"reservation_work\", \"recordId\": \"${work}\", " +
            "\"parentId\": 1, \"patch\": {\"cost\": \"0\", \"status\": \"in-progress\"}}"))
        @Expect(applyRecordEdit(db, costEdit).isSome(), true)
        @Expect(db.query("select cost_status from reservation_repair_works where work_id = $1", [work])[0], Some("pending"))
        let priceEdit = parseRecordEdit(recordBody("{\"recordType\": \"part_order_item\", \"recordId\": 1, \"parentId\": 1, " +
            "\"patch\": {\"price\": \"19000\", \"payment_method\": \"cash\"}}"))
        applyRecordEdit(db, priceEdit)
        @Expect(db.query("select (paid and price = 19000)::text from part_order_items where id = 1", [])[0], Some("true"))
        @Expect(applyRecordEdit(db, parseRecordEdit(recordBody("{\"recordType\": \"part_order_item\", \"recordId\": 1, " +
            "\"parentId\": 2, \"patch\": {\"price\": \"1\"}}"))), None<Int64>)
        db.query("insert into worker_current_month_works (worker_id, work_id, title, labor_cost) values (1, 'cc-work-1', 'Test', 500)",
            [])
        db.query("insert into reservation_repair_works (reservation_id, work_id, service_type, description, cost, cost_status) " +
            "values (2, 'cc-work-1', 'Test', '', 1000, 'final')", [])
        @Expect(deleteRecord(db, recordBody("{\"recordType\": \"reservation_work\", \"recordId\": \"cc-work-1\", \"parentId\": 2}"))
            .isSome(), true)
        @Expect(db.query("select total_earned::text from workers where id = 1", [])[0], Some("411500.00"))
        @Expect(workspaceCode { deleteRecord(db, recordBody("{\"recordType\": \"reservation\", \"recordId\": 1, \"parentId\": 1}")) },
            "invalid_mutation")
    }
}
