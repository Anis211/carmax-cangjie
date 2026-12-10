package carmax_server.services

import std.collection.*
import std.convert.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

func candidate(id: Int64, plate: String): ArrivalCandidate {
    ArrivalCandidate(id, plate, "Toyota", "2026-12-10T10:00:00+05:00", "current")
}

func walkInBody(text: String): JsonObject {
    JsonValue.fromStr(text).asObject()
}

@Test
class LiveSessionsTest {
    @TestCase
    func readsBoxesPlatesAndWalkInDetailsFromArrivalText(): Unit {
        @Expect(extractBoxNumber("Камри 123ABC02 в боксе 2, Ерлан"), Some(2))
        @Expect(extractBoxNumber("заехала в бокс №3"), Some(3))
        @Expect(extractBoxNumber("2-й бокс свободен"), Some(2))
        @Expect(extractBoxNumber("бокс4"), Some(4))
        @Expect(extractBoxNumber("бокс 7"), None<Int64>)
        @Expect(extractBoxNumber("клиент приехал"), None<Int64>)
        let exact = rankPlateCandidates("123 АВС 02", [candidate(1, "123ABC02"), candidate(2, "456DEF02")])
        @Expect(exact.status, "exact")
        @Expect(exact.candidates[0].reservationId, 1)
        let likely = rankPlateCandidates("123ABD02", [candidate(1, "123ABC02"), candidate(2, "999XYZ01")])
        @Expect(likely.status, "likely")
        @Expect(likely.candidates.size, 1)
        @Expect(rankPlateCandidates("", [candidate(1, "123ABC02")]).status, "no_match")
        @Expect(plateSimilarity("123ABC02", "123BAC02") > 0.8, true)
        let prefill = extractWalkInPrefill("Тойота камри 777AAA02 заехала в бокс 1")
        @Expect(jsonText(prefill, "make"), "Toyota")
        @Expect(jsonText(prefill, "model"), "Камри")
        @Expect(jsonText(prefill, "plate"), "777AAA02")
        @Expect(integer(prefill, "boxNumber"), Some(1))
        @Expect(containsTokenSequence(normalizeTokens("Ерлан Мастеров на месте"), normalizeTokens("ерлан мастеров")), true)
    }

    @TestCase
    func matchesArrivalsAndStartsBookedSessions(): Unit {
        let db = freshOrderDb()
        let resolution = resolveArrivalCandidates(db, "Kia 789GHI02 приехала")
        @Expect(resolution.ranking.status, "exact")
        let reservation = resolution.ranking.candidates[0].reservationId
        @Expect(jsonText(resolveWorkerMention(db, "Виктор Пак возьмёт"), "outcome"), "resolved")
        db.query("update live_sessions set box_number = 1 where id = 1", [])
        @Expect(workspaceCode { startBookedSession(db, reservation, None, Some(1)) }, "box_occupied")
        let started = startBookedSession(db, reservation, Some(3), Some(3))
        @Expect(started.created, true)
        @Expect(db.query("select status from reservations where id = $1::int", [reservation.toString()])[0], Some("in-progress"))
        let again = startBookedSession(db, reservation, Some(3), Some(3))
        @Expect(again.created, false)
        @Expect(again.sessionId, started.sessionId)
        let detail = sessionDetail(db, started.sessionId).getOrThrow()
        @Expect(integer(detail, "boxNumber"), Some(3))
        @Expect(jsonText(objectAt(detail.get("assignedWorker")), "name"), "Виктор Пак")
        let timeline = sessionTimeline(db, started.sessionId, 0, 50)
        let kinds = jsonObjects(timeline.get("events")) |> map { e: JsonObject => jsonText(e, "type") } |> collectArray
        @Expect(kinds, ["session_started", "worker_assigned", "box_assigned"])
        @Expect(db.query("select count(*)::text from calendar_slots where reservation_id = $1::int and worker_id = 3",
            [reservation.toString()])[0] != Some("0"), true)
        @Expect(workspaceCode { moveSessionBox(db, started.sessionId, 1) }, "box_occupied")
        @Expect(moveSessionBox(db, started.sessionId, 4), true)
    }

    @TestCase
    func opensWalkInsForNewAndKnownCustomers(): Unit {
        let db = freshOrderDb()
        let fresh = db.transaction<JsonObject> { createDirectWalkIn(db, parseWalkInForm(walkInBody(
            "{\"name\": \"Бауыржан\", \"phone\": \"87017770000\", \"plate\": \"777 aaa 02\", \"make\": \"Toyota\", \"boxNumber\": 4}"))) }
        @Expect(jsonTruthy(fresh.get("created")), true)
        @Expect(jsonTruthy(objectAt(fresh.get("customer")).get("created")), true)
        let sessionId = integer(fresh, "sessionId").getOrThrow()
        @Expect(db.query("select (reservation_id is not null and source = 'walk_in')::text from live_sessions where id = $1::int",
            [sessionId.toString()])[0], Some("true"))
        @Expect(workspaceCode { db.transaction<JsonObject> { createDirectWalkIn(db, parseWalkInForm(walkInBody(
            "{\"name\": \"Другое Имя\", \"phone\": \"+77011000003\", \"plate\": \"789GHI02\"}"))) } }, "customer_choice_required")
        let known = db.transaction<JsonObject> { createDirectWalkIn(db, parseWalkInForm(walkInBody(
            "{\"name\": \"Мария\", \"phone\": \"+77011000003\", \"plate\": \"789GHI02\", \"customerUserId\": 3}"))) }
        @Expect(jsonTruthy(known.get("created")), true)
        @Expect(integer(objectAt(known.get("vehicle")), "carId"), Some(3))
        @Expect(workspaceCode { parseWalkInForm(walkInBody("{\"name\": \"Ок Ок\", \"phone\": \"87017770001\", \"plate\": \"АБВ\"}")) },
            "invalid_plate")
        let lookup = lookupWalkInCustomer(db, "+7 701 100 00 03", "Мария Александровна Ивановская-Петропавловская")
        @Expect(lookup.get("match").map { m: JsonValue => !(m is JsonNull) } ?? false, true)
        let list = jsonObjects(listActiveSessions(db, 100))
        @Expect(list |> any { s: JsonObject => integer(s, "id") == Some(sessionId) }, true)
    }

    @TestCase
    func countsUnreadClientMessagesUntilAcknowledged(): Unit {
        let db = freshOrderDb()
        let eventId = appendSessionEvent(db, 1, "client", "text", jsonOf([("text", JsonString("Когда будет готово?"))]))
        let before = jsonObjects(listActiveSessions(db, 100)) |> filter { s: JsonObject => integer(s, "id") == Some(1) } |> first
        @Expect((integer(before.getOrThrow(), "unreadCount") ?? 0) >= 1, true)
        @Expect(acknowledgeSession(db, 1, eventId), Some(eventId))
        let after = jsonObjects(listActiveSessions(db, 100)) |> filter { s: JsonObject => integer(s, "id") == Some(1) } |> first
        @Expect(integer(after.getOrThrow(), "unreadCount"), Some(0))
        @Expect(acknowledgeSession(db, 2, eventId).isNone(), true)
        addAdminNote(db, 1, "Клиент просил позвонить")
        @Expect(workspaceCode { addAdminNote(db, 3, "x") }, "not_active")
    }
}
