package carmax_server.services

import std.collection.*
import std.convert.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

func statusRows(statuses: Array<String>): Array<JsonObject> {
    statuses |> map { status: String => jsonOf([("status", JsonString(status))]) } |> collectArray
}

func boardCard(board: JsonObject, id: String): JsonObject {
    (jsonObjects(board.get("cards")) |> filter { card: JsonObject => jsonText(card, "id") == id } |> first).getOrThrow()
}

@Test
class AdminBoardTest {
    @TestCase
    func placesRepairsInTheRightBoardColumn(): Unit {
        @Expect(deriveBoardColumn("ended", "", [], [], 0)[0], "ready")
        @Expect(deriveBoardColumn("", "scheduled", [], [], 0)[0], "intake")
        @Expect(deriveBoardColumn("", "in-progress", statusRows(["completed"]), [], 0)[0], "ready")
        @Expect(deriveBoardColumn("active", "", [], [], 0)[0], "diagnostics")
        @Expect(deriveBoardColumn("active", "", statusRows(["appointed"]), statusRows(["ordered"]), 0)[0], "awaiting_parts")
        @Expect(deriveBoardColumn("active", "", statusRows(["in-progress"]), statusRows(["ordered"]), 0)[0], "in_repair")
        @Expect(deriveBoardColumn("active", "", statusRows(["completed"]), statusRows(["received"]), 0)[0], "ready")
        @Expect(deriveBoardColumn("active", "", statusRows(["appointed"]), [], 2)[2], "Подбор запчастей: 2")
        @Expect(deriveCardStatus("awaiting_parts", "active", false, [], 0, 2), "sourcing")
        @Expect(deriveCardStatus("intake", "", true, [], 0, 0), "late_intake")
        @Expect(deriveCardStatus("ready", "ended", false, [], 0, 0), "handover")
    }

    @TestCase
    func buildsTheBoardAndTheDashboardFromLiveSessions(): Unit {
        let db = freshOrderDb()
        db.query("update live_sessions set ended_at = now(), updated_at = now() where id = 3", [])
        let board = repairBoard(db)
        let first = boardCard(board, "s1")
        @Expect(jsonText(first, "ref"), "#1")
        @Expect(jsonText(objectAt(first.get("worker")), "name") != "", true)
        @Expect(boardCard(board, "s2").get("reservationId").getOrThrow() is JsonNull, true)
        @Expect(jsonText(boardCard(board, "s3"), "column"), "ready")
        let bays = jsonObjects(board.get("bays"))
        @Expect(bays.size, 4)
        let dashboard = workspaceDashboard(db)
        let metrics = objectAt(dashboard.get("metrics"))
        @Expect(jsonScalar(objectAt(metrics.get("inRepair")).get("count")), "2")
        @Expect(jsonObjects(dashboard.get("suppliers")).size >= 4, true)
        @Expect(jsonObjects(dashboard.get("workers")).size > 0, true)
    }

    @TestCase
    func assignsSharesAndReleasesWorkersOnActiveRepairs(): Unit {
        let db = freshOrderDb()
        let moved = db.transaction<JsonObject> { assignSessionWorker(db, "assign_worker", 1, 3, "+77010000000") }
        @Expect(jsonTruthy(moved.get("changed")), true)
        @Expect(db.query("select assigned_worker_id::text from live_sessions where id = 1", [])[0], Some("3"))
        let shared = db.transaction<JsonObject> { assignSessionWorker(db, "share_worker", 1, 1, "+77010000000") }
        @Expect(jsonTruthy(shared.get("changed")), true)
        @Expect(jsonObjects(boardCard(repairBoard(db), "s1").get("crew")).size, 1)
        let again = db.transaction<JsonObject> { assignSessionWorker(db, "share_worker", 1, 1, "+77010000000") }
        @Expect(jsonTruthy(again.get("changed")), false)
        db.transaction<JsonObject> { assignSessionWorker(db, "unshare_worker", 1, 1, "+77010000000") }
        @Expect(jsonObjects(boardCard(repairBoard(db), "s1").get("crew")).size, 0)
        @Expect(workspaceCode { db.transaction<JsonObject> { assignSessionWorker(db, "assign_worker", 3, 1, "x") } },
            "session_not_active")
        db.query("update workers set archived_at = now() where id = 2", [])
        @Expect(workspaceCode { db.transaction<JsonObject> { assignSessionWorker(db, "assign_worker", 1, 2, "x") } },
            "worker_archived")
    }

    @TestCase
    func collectsEveryRepairAndOrderOfADay(): Unit {
        let db = freshOrderDb()
        let day = collectDay(db, businessToday())
        let repairs = jsonObjects(day.get("repairs"))
        @Expect(repairs |> any { card: JsonObject => jsonText(card, "key") == "r1" }, true)
        @Expect(repairs |> any { card: JsonObject => jsonText(card, "key") == "s2" }, true)
        let first = (repairs |> filter { card: JsonObject => jsonText(card, "key") == "r1" } |> first).getOrThrow()
        @Expect(jsonObjects(first.get("lines")).size > 0, true)
        @Expect(objectAt(first.get("money")).size() > 0, true)
        @Expect(jsonObjects(objectAt(day.get("totals")).get("methods")).size >= 0, true)
        @Expect(dayCsv(day).contains("Ремонт"), true)
        @Expect(workspaceCode { collectDay(db, "2026-13-40") }, "invalid_date")
    }
}
