package carmax_server.services

import std.collection.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.parts.*
import carmax_server.util.*

let RUN_CATALOG = JsonValue.fromStr("{\"vehicle\": {\"ssd\": \"car-ssd\", \"vehicleId\": \"veh-1\", \"catalogId\": \"KIA2024\"}, " +
    "\"groups\": [{\"id\": \"481\", \"name\": \"Подвеска\", \"is_link\": false, \"parent_id\": null}, " +
    "{\"id\": \"484\", \"name\": \"Втулки стабилизатора\", \"is_link\": true, \"parent_id\": \"481\"}, " +
    "{\"id\": \"490\", \"name\": \"Прочее\", \"is_link\": true, \"parent_id\": \"481\"}]}").asObject()

func runWith(unitsByGroup: HashMap<String, Array<JsonObject>>, deadline!: ?MonoTime = None): CatalogSearchRun {
    CatalogSearchRun(None, None, { vehicle: CatalogVehicle, intent: SearchIntent =>
        let search = UnitSearch(vehicle, intent, None, { group: CatalogGroup => unitsByGroup.get(group.id) ?? [] },
            { unit: JsonObject => if (jsonText(unit, "id") == "u2") { BUSHING_UNIT } else { FILTER_UNIT } })
        search.pickWithJev = { _: SearchIntent, parts: Array<JsonObject> => [parts[0]] }
        search
    }, deadline: deadline)
}

let BUSHING_UNITS = [jsonObjectOf([("id", JsonString("u2")), ("ssd", JsonString("s2"))])]

@Test
class CatalogRunTest {
    @TestCase
    func answersFromTheLexicalMatchWithoutAnyModel(): Unit {
        let outcome = runWith(HashMap<String, Array<JsonObject>>([("484", BUSHING_UNITS)])).run("втулка стабилизатора передняя", RUN_CATALOG)
        let json = outcome.json()
        @Expect(jsonText(json.get("secondResponseData").getOrThrow().asObject(), "partNumber"), "48815-33100")
        @Expect(jsonText(outcome.metrics, "matchSource"), "lexical")
        @Expect(jsonText(json.get("compatibilityContext").getOrThrow().asObject(), "groupId"), "484")
        @Expect(jsonTruthy(json.get("success")), true)
    }

    @TestCase
    func stopsWhenTheBudgetRunsOut(): Unit {
        let outcome = runWith(HashMap<String, Array<JsonObject>>(), deadline: MonoTime.now() - Duration.second)
            .run("втулка стабилизатора", RUN_CATALOG)
        let json = outcome.json()
        @Expect(outcome.stoppedAt, "catalog")
        @Expect(jsonText(outcome.metrics, "stoppedAtStage"), "catalog")
        @Expect(json.get("secondResponseData").map { v: JsonValue => v is JsonNull } ?? false, true)
    }

    @TestCase
    func widensToUntriedGroupsBeforeGivingUp(): Unit {
        let run = runWith(HashMap<String, Array<JsonObject>>([("490", BUSHING_UNITS)]))
        let asked = ArrayList<String>()
        run.groupRanker = { _: String, groups: Array<(CatalogGroup, String)> =>
            for ((group, _) in groups) {
                asked.add(group.id)
            }
            Some(["490"])
        }
        let outcome = run.run("втулка стабилизатора передняя", RUN_CATALOG)
        @Expect(asked.toArray(), ["490"])
        @Expect(jsonText(outcome.metrics, "matchSource"), "embedding_retry")
        @Expect(outcome.units.parsed.isSome(), true)
        let empty = runWith(HashMap<String, Array<JsonObject>>())
        empty.groupRanker = { _: String, _: Array<(CatalogGroup, String)> => Some(["490"]) }
        let none = empty.run("втулка стабилизатора передняя", RUN_CATALOG)
        @Expect(jsonText(none.metrics, "matchSource"), "none")
        @Expect(jsonTruthy(none.metrics.get("fallbackUsed")) && jsonTruthy(none.metrics.get("physicalLocationUsed")), true)
        @Expect(none.stoppedAt, "")
    }

    @TestCase
    func findsAPartOnLeafDiagramsByImage(): Unit {
        let (found, checked) = unitSearchWith(None, "1").searchGroupsByImage([BUSHINGS], 10)
        @Expect(found.parsed.map { p: JsonObject => jsonText(p, "id") }, Some("NSIN1"))
        @Expect(checked, 2)
        @Expect(jsonText(found.diagramSelection ?? JsonObject(), "reason"), "visual_diagram_match")
        let (wrongKind, _) = unitSearchWith(None, "2").searchGroupsByImage([BUSHINGS], 10)
        @Expect(wrongKind.parsed.isNone(), true)
        let (capped, cappedChecked) = unitSearchWith(None, "1").searchGroupsByImage([BUSHINGS], 1)
        @Expect((capped.parsed.isNone(), cappedChecked) == (true, 1), true)
    }
}
