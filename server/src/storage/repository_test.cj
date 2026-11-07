package carmax_server.storage

import std.env.*
import std.fs.*
import std.unittest.*
import std.unittest.testmacro.*
import carmax_server.models.*

const TEST_DATABASE_URL = "postgresql://carmax:carmax@localhost:5432/carmax_cj_test"

@Test
func repositoryRoundTripsRowsThroughPostgres(): Unit {
    let db = Db(getVariable("TEST_DATABASE_URL") ?? TEST_DATABASE_URL)
    db.exec("set client_min_messages = warning; drop schema public cascade; create schema public; ${String.fromUtf8(File.readFrom("db/schema.sql"))}")
    let users = PgRepository<User>(db)

    let draft = User()
    draft.phone = "+77011000001"
    draft.name = "Айгүл"
    draft.chatSource = "telegram"
    draft.chatExternalId = "c1"
    let user = users.insert(draft)
    @Expect(user.id > 0, true)
    @Expect(user.isVerified, false)
    @Expect(user.totalSpent, 0.0)
    @Expect(user.createdAt.isSome(), true)

    user.name = "Айгүл Смагулова"
    user.email = "aigul@example.kz"
    users.update(user)
    let found = users.find(user.id).getOrThrow()
    @Expect(found.name, "Айгүл Смагулова")
    @Expect(found.email, Some("aigul@example.kz"))
    @Expect(users.findBy("phone", "+77011000001").size, 1)

    let draftBooking = Reservation()
    draftBooking.reservationId = "R-1"
    draftBooking.date = "2026-11-06T12:00:00+05:00"
    draftBooking.startTime = "10:30"
    draftBooking.clientId = user.id
    draftBooking.clientPhone = user.phone ?? ""
    draftBooking.clientName = user.name
    draftBooking.carVin = "JT2BF22K1W0123456"
    draftBooking.notes = ["Оставил ключ", "Позвонить"]
    let booking = PgRepository<Reservation>(db).insert(draftBooking)
    @Expect(booking.status, "scheduled")
    @Expect(booking.notes, ["Оставил ключ", "Позвонить"])

    @Expect(users.delete(user.id), true)
    @Expect(users.find(user.id).isNone(), true)
    @Expect(PgRepository<Reservation>(db).all().size, 0)
    db.close()
}
