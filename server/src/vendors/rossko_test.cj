package carmax_server.vendors

import std.collection.*
import std.env.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.util.*
import carmax_server.storage.*

const ROSSKO_SESSION = "K-session-for-tests"
const CAMRY_VIN = "JTNB11HK103456789"
const PRODUCT_CARD = "{\"ok\": true, \"card\": {\"mainPart\": {\"guid\": \"g-1\", \"brandName\": \"TOYOTA\", \"extra\": 1}, \"ignored\": 2}, \"crosses\": {\"crosses\": [{\"guid\": \"g-2\", \"partNumber\": \"0446533471\"}], \"brandList\": [\"TOYOTA\"], \"unknown\": []}, \"carTypes\": [{\"name\": \"Toyota\", \"carModels\": [{\"name\": \"Camry\", \"engines\": []}]}]}"

func namedObject(fields: Array<(String, String)>): JsonObject {
    let object = JsonObject()
    for ((key, value) in fields) {
        object.put(key, JsonString(value))
    }
    object
}

@Test
class RosskoTest {
    var fake = Option<FakePython>.None
    var database = Option<Db>.None

    prop python: FakePython {
        get() { fake.getOrThrow() }
    }

    prop db: Db {
        get() { database.getOrThrow() }
    }

    @BeforeAll
    func prepare(): Unit {
        fake = FakePython()
        database = vendorTestDb()
    }

    @AfterAll
    func restore(): Unit {
        python.close()
    }

    @BeforeEach
    func reset(): Unit {
        db.exec("truncate rossko_auth")
        db.query("insert into rossko_auth (auth_value, auth_expires) values ($1, now() + interval '7 days')", [ROSSKO_SESSION])
        removeVariable("ROSSKO_KEY1")
        removeVariable("ROSSKO_KEY2")
        python.reset()
    }

    @TestCase
    func looksUpTheCarThenItsCategoriesAndGroups(): Unit {
        python.answer("rossko_vin",
            stdout: "{\"ok\": true, \"data\": {\"car\": {\"id\": 123, \"catalog\": \"TOYOTA00\", \"ssd\": \"$*abc$\", \"catalogAggregator\": \"agg\"}}}")
        python.answer("rossko_categories", stdout: "{\"ok\": true, \"data\": [{\"id\": 1}]}")
        python.answer("rossko_groups", stdout: "{\"ok\": true, \"response_text\": \"[{\\\"id\\\": 2}]\"}")
        let result = rosskoCatalog(db, " ${CAMRY_VIN.toAsciiLower()} ")
        @Expect(result.get("categories")?.asArray().size(), Some(1))
        @Expect(result.get("groups")?.asArray().size(), Some(1))
        @Expect(result.get("vinLookup").isSome(), true)
        let lookup = JsonValue.fromStr(python.stdinOf("rossko_vin")).asObject()
        @Expect(jsonText(lookup, "vin"), CAMRY_VIN)
        @Expect(jsonText(lookup, "auth_session"), ROSSKO_SESSION)
        @Expect(lookup.get("v")?.toString(), Some("1"))
        let groupsInput = JsonValue.fromStr(python.stdinOf("rossko_groups")).asObject()
        @Expect(jsonText(groupsInput, "vehicle_id"), "123")
        @Expect(jsonText(groupsInput, "catalog_aggregator"), "agg")
    }

    @TestCase
    func reportsUnknownAndInvalidVins(): Unit {
        @Expect(failureOf({ => rosskoCatalog(db, "not-a-vin") })?.code, Some("invalid_vin_syntax"))
        python.answer("rossko_vin", stdout: "{\"ok\": false, \"error\": \"no_vehicle\", \"reason\": \"vin_not_found\", \"retryable\": false}")
        @Expect(failureOf({ => rosskoCatalog(db, CAMRY_VIN) })?.code, Some("vin_not_found"))
        @Expect(python.calls().size, 1)
    }

    @TestCase
    func ranksArticleMatchesFirstAndFetchesAnalogsForTheSeed(): Unit {
        python.answer("rossko_link",
            stdout: "{\"ok\": true, \"products\": [{\"id\": 2, \"article\": \"X1\", \"name\": \"Фильтр масляный\"}, {\"id\": 3, \"article\": \"Y2\", \"name\": \"Колодки тормозные задние\"}, {\"id\": 1, \"article\": \"04465-33471\", \"name\": \"Колодки тормозные передние\"}]}")
        python.answer("rossko_analogs", stdout: "{\"ok\": true, \"analogs\": [{\"id\": 9}]}")
        let result = rosskoLink(db, "0446533471", partName: "колодки тормозные передние")
        let ids = result.get("products").getOrThrow().asArray().getItems() |> map { product: JsonValue => product.asObject().get("id").getOrThrow().toString() } |> collectArray
        @Expect(ids, ["1", "3", "2"])
        @Expect(result.get("analogs")?.asArray().size(), Some(1))
        @Expect(python.calls().contains("rossko_analogs 1 ${ROSSKO_SESSION}"), true)
        @Expect(python.calls()[0], "rossko_link 0446533471 ${ROSSKO_SESSION}")
    }

    @TestCase
    func fallsBackFromTheApiToTheScraper(): Unit {
        setVariable("ROSSKO_KEY1", "k1")
        setVariable("ROSSKO_KEY2", "k2")
        python.answer("rossko_api_search", stdout: "{\"ok\": false, \"error\": \"api_down\", \"retryable\": false}")
        python.answer("rossko_link", stdout: "{\"ok\": true, \"products\": [], \"analogs\": []}")
        @Expect(rosskoLink(db, "04465-33471").get("products")?.asArray().size(), Some(0))
        @Expect(python.calls().size, 2)
        @Expect(failureOf({ => rosskoLink(db, "!!!") })?.code, Some("invalid_part_number"))
    }

    @TestCase
    func keepsOnlyTheValidatedProductCardFields(): Unit {
        python.answer("rossko_productcard", stdout: PRODUCT_CARD)
        let bundle = rosskoProductCard(db, "g-1")
        @Expect(bundle.getFields().size, 3)
        @Expect(bundle.get("card")?.asObject().containsKey("ignored"), Some(false))
        @Expect(bundle.get("card")?.asObject().get("mainPart")?.asObject().containsKey("extra"), Some(true))
        @Expect(bundle.get("crosses")?.asObject().containsKey("unknown"), Some(false))
        python.answer("rossko_productcard", stdout: PRODUCT_CARD.replace("\"g-1\"", "\"${"g" * 200}\""))
        @Expect(failureOf({ => rosskoProductCard(db, "g-1") })?.code, Some("contract_violation"))
        @Expect(failureOf({ => rosskoProductCard(db, "bad guid!") })?.code, Some("invalid_guid"))
    }

    @TestCase
    func recognizesAVinWithItsYear(): Unit {
        python.answer("rossko_vin",
            stdout: "{\"ok\": true, \"data\": {\"car\": {\"brand\": \"Toyota\", \"name\": \"Camry\", \"catalog\": \"TOY\", \"ssd\": \"s1\", \"attributes\": [{\"key\": \"date\", \"value\": \"03.2019\"}]}}}")
        let car = recognizeVin(db, CAMRY_VIN)
        @Expect(car.make, "Toyota")
        @Expect(car.year, Some(2019))
        python.answer("rossko_vin", stdout: "{\"ok\": true, \"data\": {\"car\": {\"brand\": \"Toyota\", \"name\": \"Camry\", \"catalog\": \"TOY\"}}}")
        @Expect(failureOf({ => recognizeVin(db, CAMRY_VIN) })?.code, Some("incomplete_data"))
        python.answer("rossko_vin", stdout: "{\"ok\": false, \"error\": \"x\", \"reason\": \"vin_not_found\"}")
        @Expect(failureOf({ => recognizeVin(db, CAMRY_VIN) })?.code, Some("unknown_vin"))
        @Expect(failureOf({ => recognizeVin(db, "short") })?.code, Some("invalid_syntax"))
    }

    @TestCase
    func parsesDetailsAndRequiresTheirParameters(): Unit {
        python.answer("rossko_details", stdout: "{\"ok\": true, \"response_text\": \"{\\\"units\\\": []}\"}")
        let details = rosskoDetails(db, "ssd", "123", "TOY", "g1")
        @Expect(details.get("parsed")?.asObject().containsKey("units"), Some(true))
        @Expect(details.get("meta")?.asObject().get("requestedParentGroupId")?.toString(), Some("null"))
        @Expect(failureOf({ => rosskoDetails(db, "ssd", " ", "TOY", "") })?.code,
            Some("missing_parameters: vehicleId, groupId"))
    }

    @TestCase
    func scoresPartNamesLikeCarMax(): Unit {
        let names = ["Фильтр воздушный", "Фильтр масляный двигателя", "Масляный фильтр", "Колодки тормозные задние",
            "Фильтр масляный", "фильтр масл."]
        let parts = ArrayList<JsonObject>(names |> map { name: String => namedObject([("name", name)]) } |> collectArray)
        let ranked = sortPartsByName(parts, "фильтр масляный") |> map { part: JsonObject => jsonText(part, "name") } |> collectArray
        @Expect(ranked, ["Фильтр масляный", "Фильтр масляный двигателя", "фильтр масл.", "Масляный фильтр",
            "Фильтр воздушный", "Колодки тормозные задние"])
        let target = normalizeName("фильтр масляный")
        let tokens = target.split(" ", removeEmpty: true)
        let score = { name: String => nameScore(normalizeName(name), target, tokens, HashSet<String>(withoutStopWords(tokens)), trigrams(target)) }
        @Expect(names |> map(score) |> collectArray, [46, 92, 80, 0, 100, 92])
        @Expect(levenshtein("колодка", "колодки", 60), 1)
        @Expect(articleCandidates(" 04465-33471 "), ["0446533471", "04465-33471"])
    }

    func vinEnvelope(car: String): String {
        let response = JsonObject()
        response.put("ok", JsonBool(true))
        response.put("status_code", JsonInt(200))
        response.put("response_text", JsonString("{\"car\": ${car}}"))
        response.toString()
    }

    @TestCase
    func recognizesVinsExactlyLikeCarMax(): Unit {
        let complete = "{\"id\": 12345, \"name\": \"CAMRY/HYBRID\", \"brand\": \"TOYOTA\", \"catalog\": \"TOYOTA00\", \"ssd\": \"encrypted-ssd-value\", \"attributes\": [{\"key\": \"date\", \"value\": \"05.2013\"}]}"
        python.answer("rossko_vin", stdout: vinEnvelope(complete))
        let stages = ArrayList<String>()
        let car = recognizeVin(db, "1hgcm82633a004352", onStage: { stage: String => stages.add(stage) })
        @Expect(car.vin, "1HGCM82633A004352")
        @Expect(car.model, "CAMRY/HYBRID")
        @Expect(car.year, Some(2013))
        @Expect(car.ssd, "encrypted-ssd-value")
        @Expect(stages.toArray(), ["auth", "lookup", "parse"])
        python.answer("rossko_vin", stdout: vinEnvelope(complete.replace("05.2013", "3020")))
        @Expect(recognizeVin(db, "1HGCM82633A004352").year, None<Int64>)
        let reasons = [("not json{", "malformed_response"),
            ("{\"ok\": true, \"response_text\": \"not-json\"}", "malformed_response"),
            ("{\"ok\": false, \"status_code\": 500, \"error\": \"HTTP 500\"}", "network_error"),
            ("{\"ok\": false, \"error\": \"HTTP 404\", \"retryable\": false, \"reason\": \"vin_not_found\"}", "unknown_vin"),
            ("{\"ok\": true, \"response_text\": \"{}\"}", "unknown_vin"),
            (vinEnvelope("{\"id\": 1, \"name\": \"CAMRY\", \"brand\": \"TOYOTA\"}"), "incomplete_data"),
            (vinEnvelope(complete.replace("\"TOYOTA\"", "\"${"A" * 121}\"")), "malformed_response"),
            (vinEnvelope(complete.replace("\"TOYOTA00\"", "\"${"C" * 129}\"")), "malformed_response"),
            (vinEnvelope(complete.replace("CAMRY/HYBRID", "CAMRY\u{0}INJECTED")), "malformed_response")]
        for ((stdout, reason) in reasons) {
            python.answer("rossko_vin", stdout: stdout)
            @Expect(failureOf({ => recognizeVin(db, "1HGCM82633A004352") })?.code, Some(reason))
        }
        @Expect(failureOf({ => recognizeVin(db, "1HGCM82633A004352", deadline: deadlineIn(Duration.Zero)) })?.code, Some("timeout"))
        db.exec("truncate rossko_auth")
        python.answer("rossko_auth", stderr: "boom", exit: 1)
        @Expect(failureOf({ => recognizeVin(db, "1HGCM82633A004352") })?.code, Some("missing_auth"))
    }
}
