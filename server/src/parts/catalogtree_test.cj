package carmax_server.parts

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*

func idsOf(groups: Array<CatalogGroup>): Array<String> {
    groups |> map { g: CatalogGroup => g.id } |> collectArray
}

@Test
class CatalogTreeTest {
    @TestCase
    func readsGroupsInEitherKeyStyle(): Unit {
        let raw = JsonValue.fromStr("[{\"id\": 5, \"name\": \" Свечи \", \"isLink\": true, \"parentId\": \"1\"}, " +
            "{\"id\": \"6\", \"name\": \"Бампер\", \"is_link\": false, \"parent_id\": null}, {\"id\": \"7\", \"name\": \"Я\", \"isLink\": true}, " +
            "{\"id\": \"8\", \"name\": \"Фары\"}]")
        let groups = catalogGroups(raw)
        @Expect(idsOf(groups), ["5", "6"])
        @Expect(groups[0].name, "Свечи")
        @Expect(groups[0].parentId, "1")
        @Expect(groups[1].parentId, "")
        @Expect(groups[0].json().toString().contains("parentId"), true)
        @Expect(catalogGroups(None).size, 0)
    }

    @TestCase
    func parsesWhateverShapeTheModelReturns(): Unit {
        let wrapped = "```json\n[{\"group\": {\"id\": \"484\", \"name\": \"Стойки стабилизатора\", \"isLink\": true}, \"accuracy\": 0.95}, " +
            "{\"id\": \"482\", \"name\": \"Стабилизатор\", \"isLink\": true}, {\"id\": 9, \"name\": \"Число\", \"isLink\": true}]\n```"
        @Expect(idsOf(parseGroupListResponse(wrapped)), ["484", "482"])
        @Expect(idsOf(parseGroupListResponse("{\"id\": \"1\", \"name\": \"Фильтры\", \"isLink\": true}")), ["1"])
        @Expect(idsOf(parseGroupListResponse("Вот ответ: [{\"id\": \"2\", \"name\": \"Колодки\", \"isLink\": true}] готово")), ["2"])
        for (empty in ["[]", "null", "None", "", "not json"]) {
            @Expect(parseGroupListResponse(empty).size, 0)
        }
        @Expect(idsOf(parseRankedGroupPicks("[{\"group\": {\"id\": \"3\", \"name\": \"Двигатель\", \"isLink\": false}, \"accuracy\": 0.7}]")), ["3"])
        @Expect(parseRankedGroupPicks("{\"id\": \"3\", \"name\": \"Двигатель\", \"isLink\": false}").size, 0)
    }

    @TestCase
    func walksTheTreeByPhysicalLocation(): Unit {
        let groups = [CatalogGroup("1", "Двигатель", false), CatalogGroup("2", "Кузов", false),
            CatalogGroup("11", "Свечи", true, parentId: "1"), CatalogGroup("12", "Катушки", true, parentId: "1"),
            CatalogGroup("21", "Бампер", true, parentId: "2"), CatalogGroup("3", "Салон", false)]
        let paths = ArrayList<String>()
        let rankLevel = { path: Array<String>, level: Array<CatalogGroup> =>
            paths.add(String.join(path, delimiter: "/"))
            match (path.size) {
                case 0 => [level[0], level[1]]
                case _ => [level[1], level[0]]
            }
        }
        let walk = LeafWalk(groupChildIndex(groups), HashSet<String>(["21"]), rankLevel).run()
        @Expect(idsOf(walk.leaves.toArray()), ["12"])
        @Expect(walk.levelCalls, 2)
        @Expect(paths.toArray(), ["", "Двигатель"])
    }
}
