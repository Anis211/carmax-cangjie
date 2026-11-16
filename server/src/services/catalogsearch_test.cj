package carmax_server.services

import std.collection.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.integrations.*
import carmax_server.parts.*
import carmax_server.util.*

let SENSOR = CatalogGroup("31", "Датчик кислорода", true, parentId: "3")
let RADIATOR = CatalogGroup("41", "Радиатор", true, parentId: "4")
let PLUGS = CatalogGroup("11", "Свечи зажигания", true, parentId: "1")
let ENGINE = CatalogGroup("1", "Двигатель", false)
let NO_JEV: GroupJevRanker = { _: String, _: Array<(CatalogGroup, String)> => None }

func groupIds(groups: Array<CatalogGroup>): Array<String> {
    groups |> map { g: CatalogGroup => g.id } |> collectArray
}

func directionalEmbedder(): Embedder {
    let transport = { _: String, body: String, _: Array<(String, String)>, _: Duration =>
        let inputs = match (JsonValue.fromStr(body).asObject().get("input")) {
            case Some(list: JsonArray) => list.getItems() |> map { v: JsonValue => jsonScalar(v) } |> collectArray
            case _ => Array<String>()
        }
        let items = ArrayList<String>()
        for (i in 0..inputs.size) {
            let vector = if (inputs[i].contains("Радиатор")) { "[0.0, 1.0]" } else { "[1.0, 0.1]" }
            items.add("{\"index\": ${i}, \"embedding\": ${vector}}")
        }
        WebReply(200, "{\"data\": [${String.join(items.toArray(), delimiter: ", ")}], \"usage\": {\"total_tokens\": 4}}")
    }
    Embedder("openai", "https://emb.example/v1", "catalog-test-embedding", "sk-test", None, transport)
}

@Test
class CatalogSearchTest {
    @TestCase
    func trustsADecisiveLexicalMatch(): Unit {
        let selection = selectCatalogGroups(catalogSearchIntent("свечи зажигания", None), [ENGINE, RADIATOR, PLUGS], None, None,
            ranker: NO_JEV)
        @Expect(selection.source, "lexical")
        @Expect(groupIds(selection.groups), ["11"])
        @Expect(shouldSkipGroupLlm(1.2, false), false)
    }

    @TestCase
    func asksJevBeforeTheModel(): Unit {
        let db = freshDb()
        let calls = ArrayList<String>()
        let task = taskWith(db, ["[]"], calls)
        let parents = ArrayList<String>()
        let jev: GroupJevRanker = { _: String, groups: Array<(CatalogGroup, String)> =>
            for ((_, parent) in groups) {
                parents.add(parent)
            }
            ["41"]
        }
        let all = [ENGINE, CatalogGroup("4", "Охлаждение", false), RADIATOR, SENSOR]
        let selection = selectCatalogGroups(buildSearchIntent("лямбда зонд"), all, Some(task), None, ranker: jev)
        @Expect(selection.source, "jev")
        @Expect(groupIds(selection.groups), ["41"])
        @Expect(groupIds(selection.candidates), ["41", "31"])
        @Expect(parents.toArray(), ["Охлаждение", ""])
        @Expect(calls.size, 0)
        db.close()
    }

    @TestCase
    func letsTheModelPickAmongRetrievedGroups(): Unit {
        let db = freshDb()
        let calls = ArrayList<String>()
        let task = taskWith(db, ["[{\"group\": {\"id\": \"31\", \"name\": \"Датчик кислорода\", \"isLink\": true}, \"accuracy\": 0.9}]"],
            calls)
        let selection = selectCatalogGroups(buildSearchIntent("лямбда зонд"), [RADIATOR, SENSOR], Some(task), directionalEmbedder(),
            ranker: NO_JEV)
        @Expect(selection.source, "name_llm")
        @Expect(groupIds(selection.candidates), ["31", "41"])
        @Expect(groupIds(selection.groups), ["31"])
        @Expect(selection.embeddingTokens, 4)
        @Expect(calls.size, 1)
        @Expect(calls[0].contains("GROUPS (2)") && calls[0].contains("\"system\""), true)
        let none = selectCatalogGroups(buildSearchIntent("лямбда зонд"), [ENGINE], Some(task), None, ranker: NO_JEV)
        @Expect(none.source, "none")
        @Expect(calls.size, 1)
        db.close()
    }

    @TestCase
    func widensOnlyToGroupsNotTriedYet(): Unit {
        let widened = widenCatalogGroups(buildSearchIntent("лямбда зонд"), [RADIATOR, SENSOR, PLUGS], ["31"], None,
            directionalEmbedder(), ranker: { _: String, _: Array<(CatalogGroup, String)> => Some(["11"]) })
        @Expect(groupIds(widened.candidates), ["11", "41"])
        @Expect(widened.source, "jev")
        let (fallback, tokens) = retrieveByEmbedding(buildSearchIntent("лямбда зонд"), [ENGINE, RADIATOR, SENSOR],
            HashSet<String>(["41"]), FALLBACK_GROUP_LIMIT, None)
        @Expect(groupIds(fallback), ["31"])
        @Expect(tokens, 0)
    }

    @TestCase
    func walksTheTreeWithTheModel(): Unit {
        let db = freshDb()
        let calls = ArrayList<String>()
        let task = taskWith(db, ["[{\"group\": {\"id\": \"1\", \"name\": \"Двигатель\", \"isLink\": false}, \"accuracy\": 0.8}]"], calls)
        let all = [ENGINE, CatalogGroup("4", "Охлаждение", false), PLUGS, RADIATOR]
        let walk = walkCatalogTree(all, [], rankTreeLevel(task, buildSearchIntent("лямбда зонд")))
        @Expect(groupIds(walk.leaves.toArray()), ["11"])
        @Expect(walk.levelCalls, 1)
        @Expect(calls[0].contains("PATH SO FAR: []"), true)
        db.close()
    }
}
