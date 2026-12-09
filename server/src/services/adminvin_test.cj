package carmax_server.services

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

@Test
class AdminVinRecordsTest {
    @TestCase
    func groupsSavedSearchesByVinAndChangesNotifyCustomers(): Unit {
        let db = freshOrderDb()
        let first = saveVinRecord(db, JsonValue.fromStr("{\"vin\": \"wba8e1c55ja765432\", \"part\": \"колодки\", " +
            "\"original\": {\"name\": \"Колодки\", \"brand\": \"BMW\", \"article\": \"34116860016\"}, \"analogs\": [{\"brand\": \"TRW\"}]}")
            .asObject())
        saveVinRecord(db, JsonValue.fromStr("{\"vin\": \"WBA8E1C55JA765432\", \"part\": \"диски\"}").asObject())
        let group = vinRecordsOf(db, "WBA8E1C55JA765432").getOrThrow()
        @Expect(jsonObjects(group.get("requests")).size >= 2, true)
        @Expect(jsonObjects(vinHistory(db, 0, 100)) |> any { g: JsonObject => jsonText(g, "vin") == "WBA8E1C55JA765432" }, true)
        @Expect(workspaceCode { saveVinRecord(db, JsonValue.fromStr("{\"vin\": \"123\"}").asObject()) }, "invalid_vin")
        @Expect(first > 0, true)
        let events = Events()
        db.query("update part_order_items set status = 'shipped' where part_order_id = 3", [])
        @Expect(notifyPartOrderStatus(db, events, 3, "shipped"), true)
        @Expect(notifyPartOrderStatus(db, events, 3, "shipped"), false)
        @Expect(db.query("select title from notifications where dedupe_key = 'part_order:3:shipped'", [])[0], Some("Запчасть в пути"))
        @Expect(partsSubject(["Фильтр", "Масло", "Свечи"]), "Фильтр и ещё 2 позиции")
        @Expect(buildNotification("part_order", 3, "unknown", "x").isNone(), true)
        let (count, status) = updatePartOrderState(db, 3, JsonValue.fromStr("{\"status\": \"received\", \"paymentMethod\": \"cash\"}")
            .asObject())
        @Expect(count, 2)
        @Expect(status, Some("received"))
        @Expect(db.query("select bool_and(paid)::text from part_order_items where part_order_id = 3", [])[0], Some("true"))
        @Expect(workspaceCode { updatePartOrderState(db, 3, JsonValue.fromStr("{\"status\": \"lost\"}").asObject()) }, "invalid_state")
    }
}
