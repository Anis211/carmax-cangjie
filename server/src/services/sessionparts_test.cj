package carmax_server.services

import std.collection.*
import std.convert.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

func draftAction(text: String): JsonObject {
    JsonValue.fromStr(text).asObject()
}

@Test
class SessionPartsTest {
    @TestCase
    func normalizesDraftItemsAndEdits(): Unit {
        let item = newDraftItem(draftAction("{\"name\": \"  Колодки  \", \"quantity\": 2, \"position\": \" перед   лев \"}"))
        @Expect(jsonText(item, "name"), "Колодки")
        @Expect(jsonText(item, "position"), "перед лев")
        @Expect(item.get("notes").isNone(), true)
        let cleared = editDraftItem(item, draftAction("{\"quantityUnspecified\": true, \"position\": \"\"}"))
        @Expect(integer(cleared, "quantity"), Some(1))
        @Expect(jsonTruthy(cleared.get("quantityUnspecified")), true)
        @Expect(cleared.get("position").isNone(), true)
        @Expect(editDraftItem(cleared, draftAction("{\"quantity\": 3}")).get("quantityUnspecified").isNone(), true)
        @Expect(workspaceCode { newDraftItem(draftAction("{\"name\": \"\", \"quantity\": 1}")) }, "invalid_request")
        @Expect(workspaceCode { newDraftItem(draftAction("{\"name\": \"X\", \"quantity\": 100}")) }, "invalid_request")
        @Expect(workspaceCode { editDraftItem(item, draftAction("{\"quantity\": 2, \"quantityUnspecified\": true}")) },
            "invalid_request")
    }

    @TestCase
    func mutatesTheDraftWithVersionsAndRefusesSourcing(): Unit {
        let db = freshOrderDb()
        let draft = loadPartDraft(db, 2).getOrThrow()
        let draftId = integer(draft, "id").getOrThrow()
        let version = integer(draft, "version").getOrThrow()
        let added = mutatePartDraft(db, 2, draftId, version, "key-add-0001",
            draftAction("{\"type\": \"add\", \"item\": {\"name\": \"Пыльник ШРУСа\", \"quantity\": 1}}"))
        @Expect(added.outcome, "updated")
        @Expect(jsonObjects(added.draft.get("items")).size, 3)
        @Expect(mutatePartDraft(db, 2, draftId, version, "key-add-0001", draftAction("{\"type\": \"add\"}")).outcome, "replayed")
        @Expect(mutatePartDraft(db, 2, draftId, version, "key-add-0002",
            draftAction("{\"type\": \"remove\", \"localId\": \"w1\"}")).outcome, "stale")
        let removed = mutatePartDraft(db, 2, draftId, version + 1, "key-remove-01",
            draftAction("{\"type\": \"remove\", \"localId\": \"w1\"}"))
        @Expect(jsonObjects(removed.draft.get("items")).size, 2)
        @Expect(mutatePartDraft(db, 2, draftId, version + 2, "key-edit-0001",
            draftAction("{\"type\": \"edit\", \"localId\": \"missing\", \"patch\": {\"quantity\": 2}}")).outcome, "not_found")
        @Expect(workspaceCode { mutatePartDraft(db, 2, draftId, version + 2, "key-price-01",
            draftAction("{\"type\": \"set_analog_price\"}")) }, "parts_sourcing_moved_to_admin")
        @Expect(workspaceCode { mutatePartDraft(db, 2, draftId, version + 2, "key-stage-01",
            draftAction("{\"type\": \"set_stage\", \"stage\": \"curating\"}")) }, "parts_sourcing_moved_to_admin")
        @Expect(loadPartDraft(db, 3).isNone(), true)
        @Expect(readDraftCheckLog(db, 2, draftId, "w2").getOrThrow() is JsonNull, true)
        @Expect(readDraftCheckLog(db, 1, draftId, "w2").isNone(), true)
    }

    @TestCase
    func appliesAdminDecisionsOnPendingProposals(): Unit {
        let db = freshOrderDb()
        let events = Events()
        db.query("update session_part_proposals set status = 'keep_old', decision_pending_at = now() where id = 1", [])
        let applied = decideSessionPart(db, events, 1, 1, "mark_reusable", "decide-0001")
        @Expect(jsonText(applied, "status"), "applied")
        @Expect(jsonTruthy(applied.get("clientNotified")), true)
        @Expect(jsonText(decideSessionPart(db, events, 1, 1, "mark_reusable", "decide-0002"), "status"), "replayed")
        @Expect(workspaceCode { decideSessionPart(db, events, 1, 2, "note_manual_sourcing", "decide-0003") }, "decision_rejected")
        @Expect(workspaceCode { decideSessionPart(db, events, 1, 2, "search_again", "decide-0004") },
            "parts_sourcing_moved_to_admin")
        @Expect(db.query("select decision_pending_at is null and status = 'reusable' from session_part_proposals where id = 1",
            [])[0], Some("t"))
    }

    @TestCase
    func repricesVisitPartsAndSyncsRepairLines(): Unit {
        let db = freshOrderDb()
        let events = Events()
        let client = jsonObjects(clientPriceTargets(db, 1))
        @Expect(client.size >= 0, true)
        let updated = applySessionPartPrice(db, events, 1, 1950000, [PaymentTarget("part", "1", 1)], false)
        @Expect(updated.size(), 1)
        @Expect(db.query("select price::text from part_order_items where id = 1", [])[0], Some("19500.00"))
        @Expect(workspaceCode { applySessionPartPrice(db, events, 1, 100, [PaymentTarget("part", "3", 2)], false) },
            "part_price_target_out_of_session")
        @Expect(db.query("select count(*)::text from notifications where dedupe_key = 'part_order:1:price_changed'", [])[0],
            Some("1"))
    }
}
