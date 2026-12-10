package carmax_server.services

import std.collection.*
import std.convert.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

func workBody(text: String): WorkSubmission {
    parseWorkSubmission(JsonValue.fromStr(text).asObject())
}

func scalar(db: Db, sql: String): String {
    db.query(sql, [])[0] ?? ""
}

@Test
class SessionWorkTest {
    @TestCase
    func parsesMoneyAndBuildsCustomerMessages(): Unit {
        @Expect(workMoneyMinor(Some(JsonString("15 000,50"))), Some(1500050))
        @Expect(workMoneyMinor(Some(JsonInt(15000))), Some(1500000))
        @Expect(workMoneyMinor(Some(JsonFloat(99.99))), Some(9999))
        @Expect(workMoneyMinor(Some(JsonFloat(1.005))), None<Int64>)
        @Expect(workMoneyMinor(Some(JsonInt(0))), None<Int64>)
        @Expect(workerCreditMinor(1500001), 750001)
        @Expect(workspaceCode { workBody("{\"serviceType\": \"\", \"cost\": 100, \"assignedWorkerId\": 1, \"submissionKey\": \"work-12345678\"}") },
            "work_validation_failed")
        let message = repairWorkMessage("Замена колодок", "", [("Колодки", 1), ("Диск", 2)], 1500000, 5500000)
        @Expect(message.contains("• Диск ×2"), true)
        @Expect(message.contains("Итого по визиту: 55\u{A0}000 ₸"), true)
        @Expect(pickupMessage("Toyota Camry", 1000000, 1000000, false).contains("Оплата произведена полностью"), true)
        @Expect(pickupMessage("Toyota Camry", 1000000, 0, true).contains("Итоговая сумма будет подтверждена"), true)
    }

    @TestCase
    func logsCorrectsAndDeletesRepairWorkWithWorkerLedger(): Unit {
        let db = freshOrderDb()
        db.query("update session_part_proposals set part_order_item_id = 1 where id = 3", [])
        db.query("update session_part_proposals set status = 'replace_requested' where id = 1", [])
        let form = prepareWorkLog(db, 1)
        @Expect(jsonObjects(form.get("parts")).size, 2)
        @Expect(workspaceCode { prepareWorkLog(db, 2) }, "work_session_not_active")
        let input = workBody("{\"serviceType\": \"Замена колодок\", \"description\": \"Передняя ось\", " +
            "\"changedProposalItemIds\": [3, 1], \"shopStockParts\": [{\"name\": \"Смазка\", \"quantity\": 1}], " +
            "\"cost\": \"15000\", \"assignedWorkerId\": 3, \"submissionKey\": \"work-test-0001\"}")
        let (workId, replayed) = logRepairWork(db, 1, input)
        @Expect(replayed, false)
        let (again, replay) = logRepairWork(db, 1, input)
        @Expect(again, workId)
        @Expect(replay, true)
        @Expect(scalar(db, "select count(*)::text from reservation_repair_items where reservation_repair_work_id = ${workId}"), "3")
        @Expect(scalar(db, "select string_agg(price_status, ',' order by id) from reservation_repair_items " +
            "where reservation_repair_work_id = ${workId}"), "final,pending,pending")
        @Expect(scalar(db, "select total_earned::text from workers where id = 3"), "197500.00")
        @Expect(scalar(db, "select labor_cost::text from worker_current_month_works where work_id = 'work-test-0001'"), "7500.00")
        @Expect(scalar(db, "select count(*)::text from live_session_workers where session_id = 1 and worker_id = 3"), "1")
        @Expect(workspaceCode { logRepairWork(db, 1, workBody("{\"serviceType\": \"Работа\", \"changedProposalItemIds\": [2], " +
            "\"cost\": 100, \"assignedWorkerId\": 3, \"submissionKey\": \"work-test-0002\"}")) }, "work_part_not_allowed")
        updateRepairWork(db, 1, "work-test-0001", JsonValue.fromStr("{\"cost\": \"20000\"}").asObject(), "fix-cost-0001")
        @Expect(scalar(db, "select total_earned::text from workers where id = 3"), "200000.00")
        @Expect(scalar(db, "select count(*)::text from session_events where type = 'repair_work_cost_corrected'"), "1")
        @Expect(workspaceCode { deleteRepairWork(db, 1, "work-test-0001") }, "repair_work_delete_blocked")
        @Expect(workspaceCode { deleteRepairWork(db, 1, "missing-work") }, "repair_work_out_of_session")
        logRepairWork(db, 1, workBody("{\"serviceType\": \"Диагностика\", \"cost\": 5000, \"assignedWorkerId\": 3, " +
            "\"submissionKey\": \"work-test-0003\"}"))
        deleteRepairWork(db, 1, "work-test-0003")
        @Expect(scalar(db, "select total_earned::text from workers where id = 3"), "200000.00")
        let events = Events()
        let notified = notifyRepairWork(db, events, 1, workId)
        @Expect(jsonTruthy(notified.get("alreadyDelivered")), false)
        @Expect(jsonTruthy(notifyRepairWork(db, events, 1, workId).get("alreadyDelivered")), true)
        @Expect(scalar(db, "select notification_status from reservation_repair_works where id = ${workId}"), "notified")
        @Expect(scalar(db, "select count(*)::text from notifications where entity_type = 'repair_work'"), "1")
    }

    @TestCase
    func marksPaymentsAndMovesClientOrdersBetweenVisits(): Unit {
        let db = freshOrderDb()
        let order = scalar(db, "insert into part_orders (user_id, order_id, purchase_date) values (1, 'TEST-PO-9', now()) " +
            "returning id::text")
        db.query("insert into part_order_items (part_order_id, part_id, name, brand, article, quantity, price, source, status) " +
            "values ($1::int, 'T-9', 'Фильтр масляный', 'MANN', 'W712', 1, 3500, 'rossko', 'received')", [order])
        let orderId = Int64.parse(order)
        @Expect(jsonObjects(unattachedPartOrders(db, 1, None, None)).size, 1)
        let targets = jsonObjects(clientPartTargets(db, 1).get("targets"))
        @Expect(targets.size, 1)
        let item = jsonText(targets[0], "recordId")
        let (updated, attached) = applySessionPayment(db, 1, Some("kaspi"), [PaymentTarget("part", item, orderId),
            PaymentTarget("part", "1", 1)], true)
        @Expect(updated.size(), 2)
        @Expect(attached, [orderId])
        @Expect(scalar(db, "select (paid and payment_method = 'kaspi')::text from part_order_items where id = 1"), "true")
        @Expect(scalar(db, "select reservation_id::text from part_orders where id = ${orderId}"), "1")
        @Expect(workspaceCode { applySessionPayment(db, 1, Some("kaspi"), [PaymentTarget("part", "3", 2)], false) },
            "payment_target_out_of_session")
        @Expect(detachPartOrder(db, 1, orderId), 1)
        @Expect(workspaceCode { detachPartOrder(db, 1, orderId) }, "part_order_not_detachable")
        @Expect(attachPartOrder(db, 1, orderId), 1)
        @Expect(workspaceCode { attachPartOrder(db, 1, 2) }, "part_order_not_attachable")
    }

    @TestCase
    func endsSessionOnceAndSendsThePickupNotice(): Unit {
        let db = freshOrderDb()
        let confirm = endSessionConfirmation(db, 1)
        @Expect(integer(objectAt(objectAt(confirm.get("warnings")).get("pendingClientReply")), "count"), Some(1))
        @Expect(integer(objectAt(objectAt(confirm.get("warnings")).get("pendingAnalogChoices")), "count"), Some(1))
        let ended = endLiveSession(db, 1, "end-test-0001")
        @Expect(jsonText(ended, "status"), "ended")
        @Expect(integer(ended, "closedItemCount"), Some(2))
        @Expect(jsonTruthy(ended.get("reservationClosed")), true)
        @Expect(jsonText(endLiveSession(db, 1, "end-test-0002"), "status"), "already_ended")
        let events = Events()
        @Expect(jsonText(deliverPickupNotice(db, events, 1), "status"), "notified")
        @Expect(jsonText(deliverPickupNotice(db, events, 1), "status"), "already_delivered")
        @Expect(jsonText(deliverPickupNotice(db, events, 2), "status"), "not_ended")
        @Expect(scalar(db, "select pickup_notification_status from live_sessions where id = 1"), "notified")
        @Expect(workspaceCode { endSessionConfirmation(db, 1) }, "end_session_not_active")
    }
}
