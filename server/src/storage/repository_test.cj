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

    let draftCar = Car()
    draftCar.userId = user.id
    draftCar.vin = "JT2BF22K1W0123456"
    draftCar.year = 2019
    let car = PgRepository<Car>(db).insert(draftCar)
    @Expect(car.unboundAt.isNone(), true)
    @Expect(car.mileage.isNone(), true)

    @Expect(users.delete(user.id), true)
    @Expect(users.find(user.id).isNone(), true)
    @Expect(PgRepository<Car>(db).all().size, 0)
    db.close()
}
