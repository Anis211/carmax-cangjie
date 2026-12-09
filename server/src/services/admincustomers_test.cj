package carmax_server.services

import std.collection.*
import std.convert.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

func workspaceCode(body: () -> Unit): String {
    try {
        body()
        ""
    } catch (e: ApiError) {
        jsonText(e.data, "code")
    }
}

func ledgerInput(userId: Int64, minor: Int64, key: String, document!: ?String = None): LedgerPayment {
    LedgerPayment(userId, minor, "cash", None, None, document, "+77010000000", key)
}

func scalarOf(db: Db, sql: String, params: Array<?String>): String {
    db.query(sql, params)[0] ?? ""
}

func outstandingOf(db: Db, userId: Int64): String {
    scalarOf(db, "select coalesce(sum(outstanding), 0)::text from document_balances where user_id = $1::int",
        [userId.toString()])
}

@Test
class AdminCustomersTest {
    @TestCase
    func readsAmountsTheWayAdminsTypeThem(): Unit {
        @Expect(parseAmountMinor("15 000"), Some(1500000))
        @Expect(parseAmountMinor("1500,5"), Some(150050))
        @Expect(parseAmountMinor("99.99 ₸"), Some(9999))
        for (junk in ["", "0", "-5", "1.234", "abc", "1.", ".5", "1.2.3"]) {
            @Expect(parseAmountMinor(junk), None<Int64>)
        }
        @Expect(amountText(150050), "1500.50")
        let key = parseDocumentKey("order:12").getOrThrow()
        @Expect(key[0], "order")
        @Expect(key[1], 12)
        @Expect(parseDocumentKey("visit:0").isNone(), true)
        @Expect(isSubmissionKey("abc-DEF_123"), true)
        @Expect(isSubmissionKey("short"), false)
        @Expect(positiveId("0012").isNone(), true)
    }

    @TestCase
    func listsAndSearchesCustomersWithTheirBalances(): Unit {
        let db = freshOrderDb()
        let all = listCrmCustomers(db, "all", "", 0, CRM_PAGE_SIZE)
        @Expect(jsonScalar(all.get("total")) != "0", true)
        let byPhone = listCrmCustomers(db, "all", "1000002", 0, CRM_PAGE_SIZE)
        let found = jsonObjects(byPhone.get("customers"))
        @Expect(found.size, 1)
        @Expect(jsonText(found[0], "name"), "Дмитрий Ким")
        let debtors = listBalanceCustomers(db, "all", "with", "", 0, CUSTOMER_PAGE_SIZE)
        for (row in jsonObjects(debtors.get("customers"))) {
            @Expect(number(row.get("balance").getOrThrow().asObject(), "outstanding") > 0.0, true)
        }
        let counts = debtors.get("counts").getOrThrow().asObject()
        @Expect(jsonScalar(counts.get("all")) == "${(integer(counts, "with") ?? 0) + (integer(counts, "without") ?? 0)}", true)
    }

    @TestCase
    func createsManualCustomersButStopsOnDuplicates(): Unit {
        let db = freshOrderDb()
        let body = JsonValue.fromStr("{\"name\": \"  Ерлан   Сатпаев \", \"phone\": \"8 701 555 44 33\", " +
            "\"vehicles\": [{\"vin\": \"jtdbr32e720123456\", \"plate\": \"123 abc 01\", \"year\": \"2015\"}]}").asObject()
        let input = parseCustomerInput(body)
        @Expect(input.name, "Ерлан Сатпаев")
        @Expect(input.phone, "+77015554433")
        @Expect(input.vehicles[0].vin, "JTDBR32E720123456")
        @Expect(input.vehicles[0].plate, Some("123ABC01"))
        let created = db.transaction<JsonObject> { createManualCustomer(db, input) }
        let id = integer(created, "id").getOrThrow()
        @Expect(scalarOf(db, "select chat_source from users where id = $1::int", [id.toString()]), "manual")
        @Expect(workspaceCode { db.transaction<JsonObject> { createManualCustomer(db, input) } }, "duplicate_customer")
        let sameCar = parseCustomerInput(JsonValue.fromStr("{\"name\": \"Другой\", \"phone\": \"+77015550000\", " +
            "\"vehicles\": [{\"vin\": \"JTDBR32E720123456\"}]}").asObject())
        @Expect(workspaceCode { db.transaction<JsonObject> { createManualCustomer(db, sameCar) } }, "possible_duplicate")
        @Expect(workspaceCode { parseCustomerInput(JsonValue.fromStr("{\"name\": \"Ok\", \"phone\": \"12\"}").asObject()) },
            "invalid_phone")
        @Expect(workspaceCode { parseVehicleInput(JsonValue.fromStr("{\"vin\": \"JTDBR32E72012345O\"}").asObject()) },
            "invalid_vin")
        @Expect(workspaceCode { updateCustomerContact(db, 1, JsonValue.fromStr("{\"name\": \"Новое\"}").asObject()) },
            "not_editable")
        let notes = updateCustomerContact(db, 1, JsonValue.fromStr("{\"notes\": \"VIP\"}").asObject())
        @Expect(jsonText(notes.get("after").getOrThrow().asObject(), "notes"), "VIP")
    }

    @TestCase
    func replaysAnAuditedMutationInsteadOfRunningItTwice(): Unit {
        let db = freshOrderDb()
        let runs = ArrayList<Int64>()
        let meta = AuditedMutation("+77010000000", "test.action", "customer", "replay-key-1", JsonObject())
        let first = runAudited(db, meta) {
            runs.add(1)
            ("1", jsonOf([("n", JsonInt(runs.size))]))
        }
        let again = runAudited(db, meta) {
            runs.add(1)
            ("1", jsonOf([("n", JsonInt(runs.size))]))
        }
        @Expect(runs.size, 1)
        @Expect(first[0], false)
        @Expect(again[0], true)
        @Expect(again[1].toString(), first[1].toString())
        @Expect(workspaceCode { runAudited(db, AuditedMutation("x", "a", "b", "bad key", JsonObject())) { ("", JsonNull()) } },
            "invalid_submission_key")
    }

    @TestCase
    func spreadsAPaymentOverTheOldestDebtsFirst(): Unit {
        let db = freshOrderDb()
        let debtor = Int64.parse(scalarOf(db, "select user_id::text from document_balances where outstanding > 0 " +
            "group by user_id order by count(*) desc, user_id limit 1", []))
        let owed = parseAmountMinor(outstandingOf(db, debtor)).getOrThrow()
        @Expect(workspaceCode { db.transaction<JsonObject> { recordCustomerPayment(db, ledgerInput(debtor, owed + 100, "pay-too-much")) } },
            "amount_too_large")
        let result = db.transaction<JsonObject> { recordCustomerPayment(db, ledgerInput(debtor, owed, "pay-everything")) }
        @Expect(outstandingOf(db, debtor), "0.00")
        @Expect(jsonObjects(result.get("allocations")).size > 0, true)
        @Expect(workspaceCode { db.transaction<JsonObject> { recordCustomerPayment(db, ledgerInput(debtor, 100, "pay-again")) } },
            "nothing_owed")
        let detail = customerDetail(db, debtor).getOrThrow()
        @Expect(jsonObjects(detail.get("unpaid")).size, 0)
        @Expect(jsonObjects(detail.get("payments")).size, 1)
        @Expect(jsonObjects(detail.get("history")) |> any { e: JsonObject => jsonText(e, "kind") == "payment" }, true)
    }

    @TestCase
    func settlesOneOrderAndClosesItOnceHandedOver(): Unit {
        let db = freshOrderDb()
        let order = db.json("select jsonb_build_object('id', id, 'user', user_id, 'owed', (outstanding * 100)::bigint)::text " +
            "from order_balances where outstanding > 0 order by id limit 1", []).asObject()
        let orderId = integer(order, "id").getOrThrow()
        let userId = integer(order, "user").getOrThrow()
        let owed = integer(order, "owed").getOrThrow()
        db.query("update part_order_items set handed_over_at = now() where part_order_id = $1::int", [orderId.toString()])
        db.transaction<JsonObject> { recordCustomerPayment(db, ledgerInput(userId, owed, "pay-one-order",
            document: "order:${orderId}")) }
        @Expect(scalarOf(db, "select bool_and(paid and settled_by_payment_id is not null)::text from part_order_items " +
            "where part_order_id = $1::int", [orderId.toString()]), "true")
        @Expect(scalarOf(db, "select (completed_at is not null)::text from part_orders where id = $1::int",
            [orderId.toString()]), "true")
    }
}
