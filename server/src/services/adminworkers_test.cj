package carmax_server.services

import std.collection.*
import std.convert.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

func validIin(prefix: String): String {
    for (digit in 0..10) {
        let candidate = "${prefix}${digit}"
        if (validateIin(candidate)[0].isSome()) {
            return candidate
        }
    }
    ""
}

func workerBody(text: String): JsonObject {
    JsonValue.fromStr(text).asObject()
}

func testAuth(db: Db): Auth {
    Auth(db, "+77010000000", None)
}

func journalRequest(query: String): Request {
    Request("GET", "/api/admin/workspace/workers/1/journal", "", HashMap<String, String>(), query, "", "")
}

@Test
class AdminWorkersTest {
    @TestCase
    func checksKazakhIinsAndMasksThem(): Unit {
        let iin = validIin("90010130000")
        @Expect(iin.size, 12)
        @Expect(validateIin(iin)[0], Some(iin))
        @Expect(validateIin("9001013000")[1], "ИИН должен содержать 12 цифр")
        @Expect(validateIin("901301300001")[1], "ИИН: первые 6 цифр — дата рождения ГГММДД")
        @Expect(validateIin("")[1], "Укажите ИИН")
        @Expect(maskIin(iin), Some("•••• •••• ${iin[8..]}"))
    }

    @TestCase
    func createsEditsAndArchivesWorkersWithoutIdentityClashes(): Unit {
        let db = freshOrderDb()
        let auth = testAuth(db)
        let iin = validIin("88020240000")
        let input = parseWorkerInput(workerBody("{\"name\": \"Арман Нурланов\", \"phone\": \"87015559991\", " +
            "\"speciality\": \"Электрик\", \"iin\": \"${iin}\"}"))
        let created = db.transaction<JsonObject> { createWorker(db, auth, input) }
        let id = integer(created, "id").getOrThrow()
        @Expect(jsonText(created, "accountStatus"), "pending")
        @Expect(workspaceCode { db.transaction<JsonObject> { createWorker(db, auth, input) } }, "duplicate_worker")
        let customerPhone = parseWorkerInput(workerBody("{\"name\": \"Клиент\", \"phone\": \"+77011000001\", " +
            "\"iin\": \"${validIin("85030350000")}\"}"))
        @Expect(workspaceCode { db.transaction<JsonObject> { createWorker(db, auth, customerPhone) } }, "identity_conflict")
        @Expect(workspaceCode { parseWorkerInput(workerBody("{\"name\": \"X Y\", \"phone\": \"87015559992\", \"iin\": \"123\"}")) },
            "invalid_iin")
        let listed = listWorkers(db, "active", "Арман")
        let row = jsonObjects(listed.get("workers"))[0]
        @Expect(row.get("iin").isNone(), true)
        @Expect(jsonText(row, "iinMasked"), maskIin(iin) ?? "")
        let renamed = db.transaction<JsonObject> { updateWorker(db, auth, id, "", parseWorkerInput(workerBody(
            "{\"speciality\": \"Моторист\"}"), partial: true)) }
        @Expect(jsonText(objectAt(renamed.get("after")), "speciality"), "Моторист")
        db.transaction<JsonObject> { updateWorker(db, auth, id, "archive", JsonObject()) }
        @Expect(workspaceCode { db.transaction<JsonObject> { updateWorker(db, auth, id, "archive", JsonObject()) } },
            "already_archived")
        @Expect(jsonObjects(listWorkers(db, "archived", "").get("workers")).size, 1)
        db.transaction<JsonObject> { updateWorker(db, auth, id, "reactivate", JsonObject()) }
        @Expect(workspaceCode { db.transaction<JsonObject> { updateWorker(db, auth, id, "", JsonObject()) } }, "invalid_input")
    }

    @TestCase
    func keepsAJournalOfAssignmentsEntriesAndPayouts(): Unit {
        let db = freshOrderDb()
        let workId = Int64.parse(db.query("select w.id::text from reservation_repair_works w join reservations r " +
            "on r.id = w.reservation_id where w.status <> 'completed' and r.status in ('scheduled', 'in-progress') " +
            "and w.assigned_worker_id is distinct from 1 order by w.id limit 1", [])[0].getOrThrow())
        let assigned = db.transaction<JsonObject> { assignWorkToWorker(db, 1, workId, "+77010000000", "assign-key-1", None) }
        @Expect(integer(assigned, "workId"), Some(workId))
        @Expect(workspaceCode { db.transaction<JsonObject> { assignWorkToWorker(db, 1, workId, "x", "assign-key-2", None) } },
            "already_assigned")
        @Expect(jsonObjects(listAssignableWorks(db, "")).size > 0, true)
        let today = businessToday()
        let entry = parseEntryInput(db, workerBody("{\"workDate\": \"${today}\", \"description\": \"Замена масла\", " +
            "\"status\": \"in_progress\", \"startTime\": \"10:00\", \"endTime\": \"11:30\"}"))
        let created = db.transaction<JsonObject> { createJournalEntry(db, 1, entry, "+77010000000", "entry-key-1") }
        let entryId = integer(created, "entryId").getOrThrow()
        @Expect(db.query("select duration_minutes::text from worker_work_entries where id = $1::int", [entryId.toString()])[0],
            Some("90"))
        @Expect(workspaceCode { parseEntryInput(db, workerBody("{\"workDate\": \"2999-01-01\", \"description\": \"Xx\", " +
            "\"status\": \"assigned\"}")) }, "invalid_input")
        let patch = parseEntryInput(db, workerBody("{\"status\": \"completed\"}"), partial: true)
        let edited = db.transaction<JsonObject> { updateJournalEntry(db, 1, entryId, patch, None, "+77010000000") }
        @Expect(jsonText(objectAt(edited.get("after")), "status"), "completed")
        @Expect(workspaceCode { db.transaction<JsonObject> { updateJournalEntry(db, 1, entryId, patch, None, "x") } }, "unchanged")
        db.transaction<JsonObject> { updateJournalEntry(db, 1, entryId, JsonObject(), Some("Ошибка ввода"), "x") }
        @Expect(workspaceCode { db.transaction<JsonObject> { updateJournalEntry(db, 1, entryId, patch, None, "x") } }, "voided")
        let payout = db.transaction<JsonObject> { recordWorkerPayment(db, 1, workerBody("{\"amount\": \"15 000\", " +
            "\"date\": \"${today}\", \"description\": \"Аванс\"}")) }
        @Expect(number(payout, "amount"), 15000.0)
        let journal = workerJournal(db, 1, parseJournalFilters(db, journalRequest(""))).getOrThrow()
        let items = jsonObjects(journal.get("days")) |> map { day: JsonObject => jsonObjects(day.get("items")).size } |>
            fold(0) { sum: Int64, n: Int64 => sum + n }
        @Expect(items >= 2, true)
        @Expect(jsonObjects(journal.get("payments")).size, 1)
        @Expect(jsonObjects(journal.get("current")).size >= 1, true)
        @Expect(journalCsv(journal).contains("Замена масла"), true)
    }
}
