package carmax_server.services

import std.collection.*
import std.convert.*
import std.env.*
import std.fs.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

let NISSAN_VIN = "JN1TESY61U0000001"
let FOCUS_REF_VIN = "WF0AXXGCDA5000002"
let CUSTOMER_FOCUS_VIN = "WF0BXXGCDB5000008"
let TOYOTA_VIN = "JTDBR32E720000009"
let ACCOUNT_A: Int64 = 501
let ACCOUNT_B: Int64 = 502

class VehicleFlowBench {
    let recognized = ArrayList<String>()
    var nextDocument = DocumentReading()
    let nissanCarId: Int64

    VehicleFlowBench(let db: Db) {
        db.exec("set client_min_messages = warning; drop schema public cascade; create schema public; " +
            String.fromUtf8(File.readFrom("db/schema.sql")))
        for (account in [ACCOUNT_A, ACCOUNT_B]) {
            db.query("insert into users (id, name, chat_source, chat_external_id) values ($1, $2, 'website', $3)",
                [account.toString(), "Клиент ${account}", "${1_000_000_000 + account}"])
        }
        let reference = { vin: String, model: String, name: String, year: Int64, engine: String, status: String, archived: Bool =>
            db.query("insert into reference_vehicles (identifier_raw, identifier, identifier_compact, identifier_type, name, " +
                "make, model, year_text, year_from, year_to, engine, status, origin, archived_at) values ($1, $1, $1, 'vin', $2, " +
                "'Ford', $3, $4::text, $4::int, $4::int, nullif($5, ''), $6, 'manual', case when $7 then now() end)",
                [vin, name, model, year.toString(), engine, status, archived.toString()])
            ()
        }
        reference(FOCUS_REF_VIN, "Focus", "Focus 2005 2,0", 2005, "2,0", "ok", false)
        reference("WF0DXXGCBDB000003", "Focus", "Focus 2011 1,6", 2011, "1,6", "ok", false)
        reference("WF0AXXGCDA5000007", "Focus", "Focus 2005 2,0 конфликт", 2005, "2,0", "needs_review", false)
        reference("WF0AXXGCDA5000010", "Focus", "Focus 2005 2,0 архив", 2005, "2,0", "ok", true)
        nissanCarId = Int64.parse(db.query("insert into cars (user_id, vin, make, model, year) values ($1, $2, 'Nissan', 'Patrol', " +
            "2010) returning id::text", [ACCOUNT_A.toString(), NISSAN_VIN])[0] ?? "0")
    }

    func deps(account: Int64): VehicleFlowDeps {
        let deps = vehicleFlowDeps(db, account, { => None })
        deps.recognize = { vin: String =>
            recognized.add(vin)
            let result = VinResolution()
            result.vin = vin
            if (vin == CUSTOMER_FOCUS_VIN) {
                result.recognized = true
                result.make = "Ford"
                result.model = "Focus"
                result.year = 2005
            } else if (vin == TOYOTA_VIN) {
                result.recognized = true
                result.make = "Toyota"
                result.model = "Corolla"
                result.year = 2002
            }
            result
        }
        deps.extractDocument = { _: Array<String> => nextDocument }
        deps
    }

    func turn(account: Int64, text: String, selection!: JsonObject = jsonOf([("kind", JsonString("none"))]),
        images!: Array<String> = [], args!: JsonObject = JsonObject()): VehicleTurnResult {
        let input = VehicleTurnInput()
        input.userId = account
        input.text = text
        input.images = images
        input.rawSelection = selection
        input.functionArgs = args
        handleVehicleTurn(db, "${1_000_000_000 + account}", input, loadVehicleGarage(db, account), deps(account))
    }

    func tap(account: Int64, prompt: ?JsonObject, optionId: String): VehicleChoiceResult {
        answerVehicleChoice(db, "${1_000_000_000 + account}", account, jsonText(prompt.getOrThrow(), "nonce"), optionId,
            loadVehicleGarage(db, account), deps(account))
    }

    func nissan(): JsonObject {
        jsonOf([("kind", JsonString("car")), ("carId", JsonString(nissanCarId.toString()))])
    }

    func reset(account: Int64): Unit {
        db.query("update maxibot_vehicle_requests set status = 'closed' where chat_external_id = $1", ["${1_000_000_000 + account}"])
    }

    func count(sql: String, params: Array<?String>): Int64 {
        Int64.parse(db.query(sql, params)[0] ?? "0")
    }
}

func optionLabels(prompt: ?JsonObject): Array<String> {
    jsonObjects(prompt.getOrThrow().get("options")) |> map { option: JsonObject => jsonText(option, "label") } |> collectArray
}

func tokenArgs(token: String): JsonObject {
    jsonOf([("vehicleSearchToken", JsonString(token))])
}

@Test
class VehicleIdentificationTest {
    @TestCase
    func readsOnlyVehicleFieldsFromATechPassport(): Unit {
        let reading = readDocumentAnswer(JsonValue.fromStr("{\"readable\": true, \"vinCertain\": true, \"vin\": " +
            "\"WF0BXXGCDB5000008\", \"make\": \"Ford\", \"owner\": \"Иванов И.И.\"}"))
        @Expect(reading.readable, true)
        @Expect(reading.vin, "WF0BXXGCDB5000008")
        @Expect(reading.vinCertain, true)
        @Expect(reading.make, "Ford")
        @Expect(reading.model, "")
        @Expect(readDocumentAnswer(JsonValue.fromStr("{\"readable\": true, \"vinCertain\": true, \"vin\": \"WF0BXXGCDB50000?8\"}")).vinCertain,
            false)
        @Expect(readDocumentAnswer(JsonValue.fromStr("{\"readable\": true, \"vinCertain\": true, \"vin\": \"WF0BXXGCDB500O008\"}")).vinCertain,
            false)
        @Expect(readDocumentAnswer(JsonValue.fromStr("{\"readable\": false}")).readable, false)
    }

    @TestCase
    func resolvesOnlyTheCustomersOwnVehicles(): Unit {
        let entry = ReferenceGarageEntry()
        entry.id = 3
        entry.referenceVehicleId = 9
        entry.make = "Ford"
        entry.model = "Focus"
        entry.year = 2005
        entry.engine = "2.0"
        entry.referenceMake = "Ford"
        entry.referenceModel = "Focus"
        let garage = VehicleGarage([GarageCar(7, "JN1TESY61U0000001", "Nissan", "Patrol", 2010)], [entry])
        let car = resolveSelection(jsonOf([("kind", JsonString("car")), ("carId", JsonString("7"))]), garage)
        @Expect(car.key, "car:7")
        @Expect(car.vin, "JN1TESY61U0000001")
        @Expect(resolveSelection(jsonOf([("kind", JsonString("car")), ("carId", JsonString("999"))]), garage).key, "none")
        let reference = resolveSelection(jsonOf([("kind", JsonString("reference")), ("referenceGarageId", JsonInt(3))]), garage)
        @Expect(reference.key, "reference:3")
        @Expect(reference.label, "Ford Focus 2005, 2.0 · Справочный VIN")
        @Expect(reference.vin, "")
        @Expect(resolveSelection(None, garage).key, "none")
    }

    @TestCase
    func runsTheReferenceFlowAgainstPostgres(): Unit {
        let db = Db(getVariable("TEST_DATABASE_URL") ?? MAXIBOT_TEST_DATABASE)
        let bench = VehicleFlowBench(db)
        let first = bench.turn(ACCOUNT_A, "Найди передние стойки стабилизатора на Ford Focus 2005, 2.0", selection: bench.nissan())
        @Expect(first.kind, "reply")
        @Expect(first.text.contains("Найден справочный автомобиль:\nFord Focus, 2005, двигатель 2.0"), true)
        @Expect(first.text.contains("VIN вашего автомобиля точнее, чем марка, модель и год"), true)
        @Expect(first.text.contains(FOCUS_REF_VIN), false)
        @Expect(optionLabels(first.prompt), ["ОК, продолжить", "Нет", "Отправить VIN / фото"])
        @Expect(jsonText(first.vehicleContext.getOrThrow(), "kind"), "pending")

        let declined = bench.turn(ACCOUNT_A, "нет", selection: bench.nissan())
        @Expect(declined.text.contains("по справочной базе подбирать не буду"), true)
        @Expect(declined.text.contains("«стойки стабилизатора передние»"), true)

        let card = bench.turn(ACCOUNT_A, "подбери по своей базе", selection: bench.nissan())
        let garageQuestion = bench.tap(ACCOUNT_A, card.prompt, OPTION_CONSENT_YES)
        @Expect(garageQuestion.status, "applied")
        @Expect(garageQuestion.message, "Сохранить Ford Focus 2005, 2.0 в гараже со справочным VIN для подбора? Это не VIN вашего автомобиля.")
        @Expect(bench.tap(ACCOUNT_A, card.prompt, OPTION_CONSENT_YES).status, "stale")
        let cleared = bench.tap(ACCOUNT_A, garageQuestion.prompt, OPTION_GARAGE_SKIP)
        @Expect(cleared.resumeToken != "", true)
        @Expect(bench.tap(ACCOUNT_A, garageQuestion.prompt, OPTION_GARAGE_SKIP).status, "stale")

        let search = bench.turn(ACCOUNT_A, "Продолжить подбор", selection: bench.nissan(), args: tokenArgs(cleared.resumeToken))
        @Expect(search.kind, "proceed")
        let decision = search.decision.getOrThrow()
        @Expect(decision.kind, "reference")
        @Expect(decision.vin, FOCUS_REF_VIN)
        @Expect(decision.persistVin, false)
        @Expect(search.messages, ["стойки стабилизатора передние"])
        @Expect(jsonText(search.vehicleContext.getOrThrow(), "label").contains("Справочный VIN"), true)
        let again = bench.turn(ACCOUNT_A, "Продолжить подбор", selection: bench.nissan(), args: tokenArgs(cleared.resumeToken))
        @Expect(again.text.contains("уже запущен"), true)
        @Expect(bench.count("select count(*)::text from cars where vin = $1", [FOCUS_REF_VIN]), 0)
        @Expect(bench.count("select count(*)::text from customer_reference_vehicles", []), 0)

        bench.reset(ACCOUNT_A)
        let matched = bench.turn(ACCOUNT_A, "нужны передние колодки на ниссан патрол", selection: bench.nissan())
        @Expect(matched.kind, "pass")
        @Expect(matched.override.getOrThrow().vin, NISSAN_VIN)
        let forged = bench.turn(ACCOUNT_B, "сколько идёт доставка?", selection: bench.nissan())
        @Expect(forged.override.getOrThrow().vin.isNone(), true)

        bench.reset(ACCOUNT_A)
        let fresh = bench.turn(ACCOUNT_A, "колодки на ford focus 2005 2.0")
        @Expect(fresh.text.contains("Найден справочный автомобиль"), true)
        @Expect(bench.tap(ACCOUNT_A, fresh.prompt, OPTION_CONSENT_YES).status, "applied")
        db.close()
    }

    @TestCase
    func confirmsARealVinAndSavesItOnlyWhenAsked(): Unit {
        let db = Db(getVariable("TEST_DATABASE_URL") ?? MAXIBOT_TEST_DATABASE)
        let bench = VehicleFlowBench(db)
        let ask = bench.turn(ACCOUNT_A, "колодки задние на форд фокус 2005")
        @Expect(ask.text.contains("Какой объём двигателя у Ford Focus 2005?"), true)
        let garageQuestion = bench.turn(ACCOUNT_A, "вот VIN ${CUSTOMER_FOCUS_VIN}")
        @Expect(garageQuestion.text, "Добавить Ford Focus 2005 в ваш гараж?")
        @Expect(optionLabels(garageQuestion.prompt), ["Добавить", "Не добавлять"])
        let added = bench.tap(ACCOUNT_A, garageQuestion.prompt, OPTION_GARAGE_ADD)
        @Expect(added.resumeToken != "", true)
        @Expect(jsonText(added.vehicleContext.getOrThrow(), "key").startsWith("car:"), true)
        @Expect(bench.tap(ACCOUNT_A, garageQuestion.prompt, OPTION_GARAGE_ADD).status, "stale")
        @Expect(bench.count("select count(*)::text from cars where vin = $1", [CUSTOMER_FOCUS_VIN]), 1)
        let search = bench.turn(ACCOUNT_A, "Продолжить подбор", selection: jsonOf([("kind", JsonString("session"))]),
            args: tokenArgs(added.resumeToken))
        @Expect(search.decision.getOrThrow().kind, "owned_car")
        @Expect(search.decision.getOrThrow().persistVin, true)
        @Expect(search.messages, ["колодки задние"])

        bench.turn(ACCOUNT_B, "передние стойки стабилизатора на Ford Focus 2005")
        let question = bench.turn(ACCOUNT_B, CUSTOMER_FOCUS_VIN)
        let skipped = bench.tap(ACCOUNT_B, question.prompt, OPTION_GARAGE_SKIP)
        let temporary = bench.turn(ACCOUNT_B, "Продолжить подбор", args: tokenArgs(skipped.resumeToken))
        @Expect(temporary.decision.getOrThrow().kind, "user_vin")
        @Expect(temporary.decision.getOrThrow().persistVin, false)
        @Expect(jsonText(temporary.vehicleContext.getOrThrow(), "kind"), "temporary")
        @Expect(bench.count("select count(*)::text from cars where user_id = $1", [ACCOUNT_B.toString()]), 0)

        bench.reset(ACCOUNT_B)
        bench.turn(ACCOUNT_B, "колодки на ford focus 2005")
        let conflict = bench.turn(ACCOUNT_B, TOYOTA_VIN)
        @Expect(conflict.text,
            "По этому VIN найден Toyota Corolla 2002, а вы спрашивали про Ford Focus 2005. Для какого автомобиля искать?")

        bench.reset(ACCOUNT_B)
        bench.turn(ACCOUNT_B, "колодки на ford focus 2005")
        bench.recognized.clear()
        bench.nextDocument = readDocumentAnswer(JsonValue.fromStr("{\"readable\": true, \"vinCertain\": false, \"vin\": " +
            "\"WF0BXXGCDB50000?8\"}"))
        let unsure = bench.turn(ACCOUNT_B, "", images: ["data:image/jpeg;base64,AAAA"])
        @Expect(unsure.text.contains("читается неуверенно"), true)
        @Expect(bench.recognized.size, 0)
        bench.nextDocument = readDocumentAnswer(JsonValue.fromStr("{\"readable\": true, \"vinCertain\": true, \"vin\": " +
            "\"${CUSTOMER_FOCUS_VIN}\", \"make\": \"Ford\", \"model\": \"Focus\", \"year\": 2005}"))
        let confirm = bench.turn(ACCOUNT_B, "", images: ["data:image/jpeg;base64,AAAA"])
        @Expect(confirm.text.contains("VIN: ${CUSTOMER_FOCUS_VIN}"), true)
        let afterPhoto = bench.tap(ACCOUNT_B, confirm.prompt, OPTION_PHOTO_OK)
        @Expect(bench.recognized.toArray(), [CUSTOMER_FOCUS_VIN])
        @Expect(afterPhoto.message, "Добавить Ford Focus 2005 в ваш гараж?")
        db.close()
    }

    @TestCase
    func offersOnlyOfferableReferenceRecords(): Unit {
        let db = Db(getVariable("TEST_DATABASE_URL") ?? MAXIBOT_TEST_DATABASE)
        VehicleFlowBench(db)
        let found = findReferenceCandidates(db, VehicleSpec("Ford", "Focus", 2005, "2.0"), modelKeysFor("Ford", "Focus"))
        @Expect(found.size, 1)
        @Expect(found[0].matchedYear, "confirmed")
        @Expect(found[0].matchedEngine, "confirmed")
        @Expect(referenceCatalogVin(db, found[0].id), FOCUS_REF_VIN)
        @Expect(findReferenceCandidates(db, VehicleSpec("Ford", "Focus", 2008, ""), []).size, 0)
        db.close()
    }
}
