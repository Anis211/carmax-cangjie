package carmax_server.parts

import std.collection.*
import stdx.encoding.json.*
import carmax_server.util.*

const MIN_GROUP_NAME_CHARS = 2
public const HIERARCHY_MAX_DEPTH = 6
public const HIERARCHY_ROOT_TOP_K = 2
public const HIERARCHY_LEAF_LIMIT = 5
public const HIERARCHY_MAX_LEVEL_CALLS = 20

public class CatalogGroup {
    public CatalogGroup(public let id: String, public let name: String, public let isLink: Bool, public let parentId!: String = "") {}

    public func json(): JsonObject {
        let fields = ArrayList<(String, JsonValue)>([("id", JsonString(id)), ("name", JsonString(name)), ("isLink", JsonBool(isLink))])
        if (parentId != "") {
            fields.add(("parentId", JsonString(parentId)))
        }
        jsonObjectOf(fields.toArray())
    }

    public static func fromJson(value: JsonValue, strict!: Bool = false): ?CatalogGroup {
        let group = match (value) {
            case found: JsonObject => found
            case _ => return None
        }
        let link = match (either(group, "isLink", "is_link")) {
            case Some(flag: JsonBool) => flag.getValue()
            case _ => return None
        }
        if (strict && !(isJsonString(group.get("id")) && isJsonString(group.get("name")))) {
            return None
        }
        let id = jsonScalar(group.get("id")).trimAscii()
        let name = jsonScalar(group.get("name")).trimAscii()
        let parent = jsonScalar(either(group, "parentId", "parent_id")).trimAscii()
        if (id == "" || name.toRuneArray().size < MIN_GROUP_NAME_CHARS) {
            return None
        }
        CatalogGroup(id, name, link, parentId: parent)
    }
}

func either(object: JsonObject, key: String, alias: String): ?JsonValue {
    match (object.get(key)) {
        case Some(value) => value
        case None => object.get(alias)
    }
}

func isJsonString(value: ?JsonValue): Bool {
    match (value) {
        case Some(_: JsonString) => true
        case _ => false
    }
}

public func catalogGroups(raw: ?JsonValue): Array<CatalogGroup> {
    match (raw) {
        case Some(list: JsonArray) => list.getItems() |> map { item: JsonValue => CatalogGroup.fromJson(item) } |>
            filter { g: ?CatalogGroup => g.isSome() } |> map { g: ?CatalogGroup => g.getOrThrow() } |> collectArray
        case _ => []
    }
}

public func groupsJson(groups: Array<CatalogGroup>): JsonArray {
    JsonArray(groups |> map { g: CatalogGroup => (g.json() as JsonValue).getOrThrow() } |> collectArrayList)
}

func groupJsonDocument(raw: String): ?JsonValue {
    var cleaned = raw.trimAscii()
    for (fence in ["```json", "```JSON", "```"] where cleaned.startsWith(fence) && cleaned.endsWith("```") && cleaned.size >= fence.size + 3) {
        cleaned = cleaned[fence.size..cleaned.size - 3].trimAscii()
        break
    }
    if (["null", "\"null\"", "\"\"", "", "none", "[]"].contains(cleaned.toAsciiLower())) {
        return None
    }
    try {
        return JsonValue.fromStr(cleaned)
    } catch (_: Exception) {}
    let start = cleaned.indexOf("[") ?? return None
    let end = cleaned.lastIndexOf("]") ?? return None
    if (end <= start) {
        return None
    }
    try {
        JsonValue.fromStr(cleaned[start..end + 1])
    } catch (_: Exception) {
        println("[CatalogGroups] group reply is not JSON: ${clip(cleaned)}")
        None
    }
}

func clip(text: String): String {
    let runes = text.toRuneArray()
    if (runes.size <= 200) { text } else { String(runes[..200]) }
}

func unwrapGroup(item: JsonValue): JsonValue {
    match (item) {
        case wrapper: JsonObject => match (wrapper.get("group")) {
            case Some(inner: JsonObject) => inner
            case _ => item
        }
        case _ => item
    }
}

public func parseGroupListResponse(raw: String): Array<CatalogGroup> {
    let parsed = groupJsonDocument(raw) ?? return []
    let items = match (parsed) {
        case list: JsonArray => list.getItems().toArray()
        case single: JsonObject => [(single as JsonValue).getOrThrow()]
        case _ => return []
    }
    let groups = ArrayList<CatalogGroup>()
    for (item in items) {
        if (let Some(group) <- CatalogGroup.fromJson(unwrapGroup(item), strict: true)) {
            groups.add(group)
        }
    }
    groups.toArray()
}

public func parseRankedGroupPicks(raw: String): Array<CatalogGroup> {
    match (groupJsonDocument(raw)) {
        case Some(list: JsonArray) => parseGroupListResponse(list.toString())
        case _ => []
    }
}

public func groupChildIndex(groups: Array<CatalogGroup>): HashMap<String, ArrayList<CatalogGroup>> {
    let byParent = HashMap<String, ArrayList<CatalogGroup>>()
    for (group in groups) {
        if (!byParent.contains(group.parentId)) {
            byParent[group.parentId] = ArrayList<CatalogGroup>()
        }
        byParent[group.parentId].add(group)
    }
    byParent
}

public class LeafWalk {
    public let leaves = ArrayList<CatalogGroup>()
    public var levelCalls = 0
    let seen = HashSet<String>()

    public LeafWalk(let childIndex: HashMap<String, ArrayList<CatalogGroup>>, let excluded: HashSet<String>,
        let rankLevel: (Array<String>, Array<CatalogGroup>) -> Array<CatalogGroup>) {}

    public func run(): LeafWalk {
        descend(childIndex.get("").map { l: ArrayList<CatalogGroup> => l.toArray() } ?? [], 1, [])
        this
    }

    func descend(level: Array<CatalogGroup>, depth: Int64, path: Array<String>): Unit {
        if (leaves.size >= HIERARCHY_LEAF_LIMIT || levelCalls >= HIERARCHY_MAX_LEVEL_CALLS || level.isEmpty()) {
            return
        }
        let pathLabel = if (path.isEmpty()) { "(root)" } else { String.join(path, delimiter: " -> ") }
        if (depth > HIERARCHY_MAX_DEPTH) {
            println("[PHYSICAL_LOCATION] path=\"${pathLabel}\" hit max depth (${HIERARCHY_MAX_DEPTH}) -- stopping this branch")
            return
        }
        println("[PHYSICAL_LOCATION][depth ${depth}] path=\"${pathLabel}\" checking ${level.size} group name(s)")
        let picks = if (level.size == 1) {
            level
        } else {
            levelCalls++
            let ranked = rankLevel(path, level)
            let topK = if (depth == 1) { HIERARCHY_ROOT_TOP_K } else { 1 }
            ranked[..min(ranked.size, topK)]
        }
        let picked = if (picks.isEmpty()) { "none" } else { String.join(picks |> map { g: CatalogGroup => g.name } |> collectArray, delimiter: ", ") }
        println("[PHYSICAL_LOCATION][depth ${depth}] path=\"${pathLabel}\" AI picked: ${picked}")
        for (group in picks) {
            if (leaves.size >= HIERARCHY_LEAF_LIMIT) {
                return
            }
            if (group.isLink) {
                if (excluded.contains(group.id)) {
                    println("[PHYSICAL_LOCATION] leaf \"${group.name}\" (id=${group.id}) was already tried by name-based search -- skipping")
                } else if (seen.add(group.id)) {
                    leaves.add(group)
                }
                continue
            }
            let children = childIndex.get(group.id).map { l: ArrayList<CatalogGroup> => l.toArray() } ?? []
            if (children.isEmpty()) {
                println("[PHYSICAL_LOCATION] branch \"${group.name}\" (id=${group.id}) has no children in this catalog -- dead end")
                continue
            }
            descend(children, depth + 1, path.concat([group.name]))
        }
    }
}
