package carmax_server.services

import std.collection.*
import std.convert.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

func portalBody(text: String): JsonObject {
    JsonValue.fromStr(text).asObject()
}

@Test
class WorkerPortalTest {
    @TestCase
    func activatesInvitedWorkersOnce(): Unit {
        let db = freshOrderDb()
        db.query("update workers set phone = '+77015550103', account_status = 'pending' where id = 3", [])
        let user = db.transaction<JsonObject> { activatePendingWorker(db, "+77015550103") }
        let userId = integer(user, "id").getOrThrow()
        @Expect(integer(activeWorkerFor(db, userId).getOrThrow(), "id"), Some(3))
        @Expect(workspaceCode { db.transaction<JsonObject> { activatePendingWorker(db, "+77015550103") } },
            "activation_unavailable")
        db.query("update workers set phone = '+77011000001', account_status = 'pending' where id = 2", [])
        @Expect(workspaceCode { db.transaction<JsonObject> { activatePendingWorker(db, "+77011000001") } }, "identity_conflict")
        db.query("update workers set archived_at = now() where id = 3", [])
        @Expect(activeWorkerFor(db, userId).isNone(), true)
    }

    @TestCase
    func showsAndUpdatesTheWorkersRepairs(): Unit {
        let db = freshOrderDb()
        let lead = jsonOf([("id", JsonInt(2)), ("name", JsonString("Асхат Тлеуов"))])
        let repairs = jsonObjects(listWorkerRepairs(db, 2))
        @Expect(repairs |> any { r: JsonObject => integer(r, "id") == Some(1) && jsonText(r, "role") == "lead" }, true)
        @Expect(jsonObjects(listWorkerRepairs(db, 1)) |> any { r: JsonObject => integer(r, "id") == Some(1) }, false)
        @Expect(workspaceCode { workerRepair(db, 1, 1) }, "not_found")
        db.transaction<JsonObject> { addWorkerReport(db, lead, 1, workerReportOf(portalBody("{\"action\": \"stage\", " +
            "\"stage\": \"diagnostics\"}"))) }
        db.transaction<JsonObject> { addWorkerReport(db, lead, 1, workerReportOf(portalBody("{\"action\": \"work_done\", " +
            "\"title\": \"Сняли колодки\"}"))) }
        @Expect(workspaceCode { workerReportOf(portalBody("{\"action\": \"stage\", \"stage\": \"lunch\"}")) }, "invalid_request")
        let detail = workerRepair(db, 2, 1)
        @Expect(jsonText(objectAt(detail.get("stage")), "label"), "Диагностика")
        @Expect(jsonObjects(detail.get("reports")).size, 2)
        @Expect(jsonTruthy(jsonObjects(detail.get("reports"))[0].get("mine")), true)
        let moved = db.transaction<JsonObject> { moveWorkerRepairBox(db, 2, 1, Some(4)) }
        @Expect(jsonTruthy(moved.get("changed")), true)
        let request = db.transaction<JsonObject> { submitWorkerPartsRequest(db, 2, 1, [portalBody("{\"name\": \"Пыльник\", " +
            "\"quantity\": null, \"notes\": \"левый\"}")]) }
        @Expect(jsonText(request, "outcome"), "created")
        @Expect(jsonObjects(workerRepair(db, 2, 1).get("partsRequests")).size, 1)
        @Expect(workspaceCode { db.transaction<JsonObject> { submitWorkerPartsRequest(db, 2, 3, [portalBody("{\"name\": " +
            "\"Фильтр\"}")]) } }, "not_found")
        let known = HashSet<Int64>()
        let frame = "{\"type\": \"session.updated\", \"entityId\": 1}"
        @Expect(workerFrame(frame, 2, known, db).contains("repairs.updated"), true)
        @Expect(workerFrame(frame, 2, known, db).contains("repair.updated"), true)
        @Expect(workerFrame(frame, 1, HashSet<Int64>(), db), "")
    }
}
