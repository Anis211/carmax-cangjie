package carmax_server.services

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.parts.*
import carmax_server.util.*

let UNIT_VEHICLE = CatalogVehicle("car-ssd", "veh-1", "KIA2024")
let BUSHINGS = CatalogGroup("484", "Втулки стабилизатора", true, parentId: "481")
let FILTER_UNIT = JsonValue.fromStr("{\"rosskoParts\": [{\"id\": \"F1\", \"partNumber\": \"26300\", \"goodsName\": \"Фильтр масляный\"}]}").asObject()
let BUSHING_UNIT = JsonValue.fromStr("{\"unit\": {\"imageUrl\": \"https://img.laximo.ru/KIA/%size%/a.gif\"}, \"parts\": [" +
    "{\"name\": \"Втулка стабилизатора\", \"oemCode\": \"48815-33100\", \"nsiPartId\": \"NSIN1\", \"codeOnImage\": \"1\", \"unitId\": \"u2\", " +
    "\"imagePositions\": [{\"x1\": 10, \"x2\": 60, \"y1\": 10, \"y2\": 25, \"code\": \"1\"}]}, " +
    "{\"name\": \"Стойка стабилизатора\", \"oemCode\": \"48820-1\", \"nsiPartId\": \"NSIN2\", \"codeOnImage\": \"2\", \"unitId\": \"u2\", " +
    "\"imagePositions\": [{\"x1\": 200, \"x2\": 250, \"y1\": 10, \"y2\": 25, \"code\": \"2\"}]}], " +
    "\"rosskoParts\": [{\"id\": \"NSIN1\", \"partNumber\": \"48815-33100\", \"goodsName\": \"Втулка стабилизатора | перед |\", " +
    "\"features\": [{\"name\": \"Ось установки\", \"value\": \"668\"}, {\"name\": \"Цвет\", \"value\": \"черный\"}]}, " +
    "{\"id\": \"NSIN2\", \"partNumber\": \"48820-1\", \"goodsName\": \"Стойка стабилизатора | перед |\"}]}").asObject()

func unitSearchWith(task: ?TaskModel, visualCode: String): UnitSearch {
    let infos = HashMap<String, JsonObject>([("u1", FILTER_UNIT), ("u2", BUSHING_UNIT)])
    let search = UnitSearch(UNIT_VEHICLE, buildSearchIntent("втулка стабилизатора передняя"), task, { _: CatalogGroup =>
        [jsonObjectOf([("id", JsonString("u1")), ("ssd", JsonString("s1"))]), jsonObjectOf([("id", JsonString("u2")), ("ssd", JsonString("s2"))]),
            jsonObjectOf([("id", JsonString("u3"))])]
    }, { unit: JsonObject => infos.get(jsonText(unit, "id")) })
    search.pickWithJev = { _: SearchIntent, _: Array<JsonObject> => None }
    search.identityJev = { _: String, _: Array<String> => None }
    search.checkImage = { url: String, labels: JsonArray, _: SearchIntent =>
        if (!url.contains("/source/") || labels.size() != 2) {
            throw Exception("unexpected image request")
        }
        "{\"found\": true, \"codeOnImage\": \"${visualCode}\", \"confidence\": 0.9, \"reason\": \"видно на схеме\"}"
    }
    search
}

@Test
class UnitSearchTest {
    @TestCase
    func findsThePartTheModelPickedAndTheChecksConfirm(): Unit {
        let db = freshDb()
        let calls = ArrayList<String>()
        let task = taskWith(db, ["[{\"id\": \"NSIN1\", \"partNumber\": \"48815-33100\"}]", "{\"keepIndexes\": [0]}"], calls)
        let result = unitSearchWith(task, "1").searchGroups([BUSHINGS])
        @Expect(result.parsed.map { p: JsonObject => jsonText(p, "partNumber") }, Some("48815-33100"))
        @Expect(result.unitsRead.size, 2)
        @Expect(calls.size, 2)
        @Expect(calls[1].contains("json_object"), true)
        let context = result.context ?? JsonObject()
        @Expect([jsonText(context, "groupId"), jsonText(context, "parentGroupId"), jsonText(context, "unitId"), jsonText(context, "unitSsd")],
            ["484", "481", "u2", "s2"])
        @Expect(jsonText(context, "unitImageUrl"), "https://img.laximo.ru/KIA/source/a.gif")
        db.close()
    }

    @TestCase
    func rejectsAPickTheDiagramContradicts(): Unit {
        let db = freshDb()
        let task = taskWith(db, ["[{\"id\": \"NSIN1\", \"partNumber\": \"48815-33100\"}]", "{\"keepIndexes\": [0]}"], ArrayList<String>())
        let result = unitSearchWith(task, "2").searchGroups([BUSHINGS])
        @Expect(result.parsed.isNone(), true)
        @Expect(result.candidates.size, 0)
        @Expect(result.stopped, false)
        db.close()
    }

    @TestCase
    func trustsAJevPickWithoutAskingTheModel(): Unit {
        let search = unitSearchWith(None, "1")
        search.pickWithJev = { _: SearchIntent, parts: Array<JsonObject> => [parts[0]] }
        search.checkImage = None
        let result = search.searchGroups([BUSHINGS])
        @Expect(result.parsed.map { p: JsonObject => jsonText(p, "id") }, Some("NSIN1"))
        @Expect(result.raw.contains("48815-33100"), true)
    }

    @TestCase
    func readsWhateverTheModelReturnsForParts(): Unit {
        @Expect(parsePartListResponse("```json\n[{\"id\": \"1\"}]\n```").size, 1)
        @Expect(parsePartListResponse("{\"id\": \"1\"}").size, 1)
        @Expect(parsePartListResponse("Ответ: [{\"id\": \"1\"}, {\"id\": \"2\"}]").size, 2)
        for (empty in ["null", "[]", "\"\"", "nothing"]) {
            @Expect(parsePartListResponse(empty).size, 0)
        }
        let compressed = compressParts(jsonObjects(BUSHING_UNIT.get("rosskoParts")).toArray())
        @Expect(jsonObjects(jsonObjects(compressed)[0].get("features")).size, 1)
        let labels = diagramLabels(jsonObjects(BUSHING_UNIT.get("parts")).toArray(), "u2")
        @Expect(labels.size(), 2)
        @Expect(searchPartOnDiagramImage("ftp://x", "u2", [], buildSearchIntent("x"), None).reason, "image_url_missing")
    }
}
