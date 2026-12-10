package carmax_server.services

import std.collection.*
import std.convert.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

func toolArgs(text: String): JsonObject {
    JsonValue.fromStr(text).asObject()
}

func adminCtx(db: Db, text: String, sessionId: ?Int64): AdminToolContext {
    AdminToolContext(db, text, sessionId, "admin-message:1:tool:test")
}

@Test
class AdminChatTest {
    @TestCase
    func readsCostsWorksPaymentsAndStatuses(): Unit {
        @Expect(extractCostText("Снять кордан 50000"), Some("50000"))
        @Expect(extractCostText("замена масла стоит 12 500 тг и всё"), Some("12 500"))
        @Expect(extractCostText("замена масла"), None<String>)
        @Expect(parseCostText("12 500"), Some("12500.00"))
        @Expect(parseCostText("1.250,50"), Some("1250.50"))
        @Expect(parseCostText("10 и 20"), None<String>)
        @Expect(extractWorkMention("Еще добавилась работа снять и поставить кордан 50000"), Some("снять и поставить кордан"))
        @Expect(detectRepairWorkIntent("Добавь замену передних колодок").kind, "add")
        @Expect(detectRepairWorkIntent("удали диагностику").kind, "delete")
        @Expect(detectRepairWorkIntent("измени стоимость замены тяги на 6000").kind, "update")
        @Expect(detectRepairWorkIntent("Снять кордан 50000").kind, "unclear")
        @Expect(detectRepairWorkIntent("привет").kind, "")
        @Expect(parsePaymentMention("оплатил qr-ром").method, Some("kaspi"))
        @Expect(parsePaymentMention("наличкой").method, Some("cash"))
        @Expect(parsePaymentMention("не оплачено").stated, true)
        @Expect(parsePaymentMention("оплатили").paidWithoutMethod, true)
        @Expect(detectPaymentScope(None, "клиент оплатил все запчасти"), Some("all_parts"))
        @Expect(detectPaymentScope(None, "все работы оплачены"), Some("all_works"))
        @Expect(parseStatusMention("работа готова"), Some("completed"))
        @Expect(tokensAlike("колодки", "колодок"), true)
        let rows = [jsonOf([("name", JsonString("Колодки тормозные передние"))]), jsonOf([("name", JsonString("Фильтр"))])]
        let (matched, ambiguous) = matchByNameOverlap(rows, "передних колодок", { r: JsonObject => jsonText(r, "name") })
        @Expect(matched.size, 1)
        @Expect(ambiguous, false)
    }

    @TestCase
    func routesIntentsAndBuildsCards(): Unit {
        let db = freshOrderDb()
        @Expect(routeAdminIntent(db, "Добавь замену передних колодок 15000", Some(1)).getOrThrow().toolName, "prepare_work_log")
        @Expect(routeAdminIntent(db, "колодки оплатили каспи", Some(1)).getOrThrow().toolName, "prepare_payment_change")
        @Expect(routeAdminIntent(db, "фильтр масляный 12000", Some(1)).getOrThrow().toolName, "prepare_part_price_change")
        @Expect(routeAdminIntent(db, "покажи заказы", Some(1)).isNone(), true)
        let routed = routeAdminIntent(db, "удали диагностику", Some(1)).getOrThrow()
        @Expect(jsonText(applyRoutedArgs(routed.toolName, JsonObject(), routed), "operation"), "delete")
        let workspace = runAdminTool("show_bookings_and_part_orders", toolArgs("{\"date\": null}"), adminCtx(db, "сегодня", None))
        @Expect(jsonText(workspace, "defaultView"), "bookings")
        let workLog = runAdminTool("prepare_work_log", toolArgs("{\"workName\": null, \"costText\": \"15 000\", " +
            "\"mentionedWorkerText\": \"Виктор Пак\"}"), adminCtx(db, "Новая работа снять радиатор 15 000", Some(1)))
        @Expect(jsonText(objectAt(workLog.get("prefill")), "cost"), "15000.00")
        @Expect(integer(workLog, "assignedWorkerId"), Some(3))
        let draft = runAdminTool("propose_parts_draft", toolArgs("{\"items\": [{\"name\": \"Пыльник\", \"quantity\": null, " +
            "\"position\": \"левый\", \"notes\": null}]}"), adminCtx(db, "нужен пыльник", Some(2)))
        @Expect(jsonObjects(draft.get("items")).size, 3)
        let unscoped = runAdminTool("propose_parts_draft", toolArgs("{\"items\": []}"), adminCtx(db, "нужен пыльник", None))
        @Expect(jsonText(unscoped, "outcome"), "session_required")
        let payment = runAdminTool("prepare_payment_change", toolArgs("{\"targetKind\": null, \"mentionedTargetText\": " +
            "\"колодки\", \"mentionedPaymentText\": \"каспи\"}"), adminCtx(db, "колодки оплатили каспи", Some(1)))
        @Expect(jsonText(payment, "proposedPaymentMethod"), "kaspi")
        let price = runAdminTool("prepare_part_price_change", toolArgs("{\"mentionedTargetText\": \"колодки\", " +
            "\"mentionedPriceText\": \"12000\"}"), adminCtx(db, "колодки 12000", Some(1)))
        @Expect(jsonText(price, "proposedPrice"), "12000.00")
        let change = runAdminTool("prepare_repair_work_change", toolArgs("{\"operation\": \"update\"}"),
            adminCtx(db, "измени стоимость на 5000", None))
        @Expect(jsonText(change, "outcome"), "session_required")
        @Expect(jsonText(runAdminTool("prepare_end_session", JsonObject(), adminCtx(db, "закрой визит", Some(1))), "clientName")
            != "", true)
        @Expect(workspaceCode { runAdminTool("manage_repair_works", JsonObject(), adminCtx(db, "работы", None)) },
            "session_not_active")
        @Expect(componentKeyOf("prepare_work_log"), Some("work_log"))
        @Expect(adminToolDefinitions().size, 11)
        appendAdminChatMessage(db, "admin", "user", "Привет", None, None)
        appendAdminChatMessage(db, "admin", "assistant", None, "work_log", workLog)
        let history = jsonObjects(adminChatHistory(db, "admin"))
        @Expect(history.size, 2)
        @Expect(jsonText(objectAt(history[1].get("component")), "key"), "work_log")
    }
}
