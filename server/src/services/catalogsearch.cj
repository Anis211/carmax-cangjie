package carmax_server.services

import std.collection.*
import std.sort.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.parts.*
import carmax_server.util.*

const LEXICAL_CANDIDATE_LIMIT = 8
const LOCAL_MATCH_SKIP_THRESHOLD = 0.9
const MERGED_CANDIDATE_LIMIT = 30
public const FALLBACK_GROUP_LIMIT = 30
const CATALOG_NAMESPACE = "catalog"
const INTENT_SYSTEM = "You decompose Russian automotive part requests into strict structured JSON. Preserve modifier scope " +
    "and never confuse a component's nested position with the vehicle axle."
const GROUP_REPLY_FORMAT = "RETURN ONLY VALID JSON: array of {group, accuracy} objects."

public type GroupJevRanker = (String, Array<(CatalogGroup, String)>) -> ?Array<String>

public class GroupSelection {
    public var groups: Array<CatalogGroup> = []
    public var candidates: Array<CatalogGroup> = []
    public var raw = "[]"
    public var source = "none"
    public var lexicalCount = 0
    public var embeddingCount = 0
    public var embeddingTokens = 0
    public var topScore = 0.0
}

public func catalogSearchIntent(partName: String, task: ?TaskModel): SearchIntent {
    match (task) {
        case Some(model) => buildSearchIntent(partName.trimAscii(),
            stage: { prompt: String => model.ask(CATALOG_NAMESPACE, prompt, 0, system: INTENT_SYSTEM) })
        case None => buildSearchIntent(partName.trimAscii())
    }
}

public func shouldSkipGroupLlm(topScore: Float64, headRecognized: Bool): Bool {
    headRecognized && topScore >= LOCAL_MATCH_SKIP_THRESHOLD
}

public func rankGroupsByEmbedding(intent: SearchIntent, groups: Array<CatalogGroup>, excluded: HashSet<String>, limit: Int64,
    embedder: Embedder): (Array<CatalogGroup>, Int64) {
    let eligible = groups |> filter { g: CatalogGroup => g.isLink && !excluded.contains(g.id) } |> collectArray
    if (eligible.isEmpty()) {
        return ([], 0)
    }
    let terms = searchTerms(intent)
    let (vectors, tokens) = embedder.embed(terms.concat(eligible |> map { g: CatalogGroup => g.name } |> collectArray))
    let queries = ArrayList<Array<Float64>>()
    for (index in 0..terms.size) {
        if (let Some(vector) <- vectors[index]) {
            queries.add(vector)
        }
    }
    let scored = ArrayList<(CatalogGroup, Float64)>()
    for (index in 0..eligible.size) {
        let vector = vectors[terms.size + index] ?? continue
        var best: ?Float64 = None
        for (query in queries) {
            if (let Some(score) <- cosineSimilarity(query, vector)) {
                best = max(best ?? score, score)
            }
        }
        if (let Some(score) <- best) {
            scored.add((eligible[index], score))
        }
    }
    sort(scored, by: { a: (CatalogGroup, Float64), b: (CatalogGroup, Float64) => b[1].compare(a[1]) }, stable: true)
    (scored.toArray()[..min(scored.size, max(0, limit))] |> map { e: (CatalogGroup, Float64) => e[0] } |> collectArray, tokens)
}

public func retrieveByEmbedding(intent: SearchIntent, groups: Array<CatalogGroup>, excluded: HashSet<String>, limit: Int64,
    embedder: ?Embedder): (Array<CatalogGroup>, Int64) {
    try {
        let ready = embedder ?? throw AiError(0, "no embedding provider is configured")
        rankGroupsByEmbedding(intent, groups, excluded, limit, ready)
    } catch (e: Exception) {
        println("[EMBEDDINGS] Semantic ranking failed; using lexical + bounded catalog order: ${e.message}")
        let unseen = groups |> filter { g: CatalogGroup => g.isLink && !excluded.contains(g.id) } |> collectArray
        (unseen[..min(unseen.size, limit)], 0)
    }
}

func mergeCandidateGroups(first: Array<CatalogGroup>, second: Array<CatalogGroup>, limit: Int64): Array<CatalogGroup> {
    let merged = ArrayList<CatalogGroup>()
    let seen = HashSet<String>()
    for (group in first.concat(second) where merged.size < limit) {
        if (seen.add(group.id)) {
            merged.add(group)
        }
    }
    merged.toArray()
}

public func rankGroupsWithJev(partQuery: String, groups: Array<CatalogGroup>, allGroups: Array<CatalogGroup>,
    ranker: GroupJevRanker): ?Array<CatalogGroup> {
    if (groups.isEmpty()) {
        return None
    }
    let namesById = HashMap<String, String>()
    for (group in allGroups) {
        namesById[group.id] = group.name
    }
    let ranked = try {
        ranker(partQuery, groups |> map { g: CatalogGroup =>
            (g, if (g.parentId == "") { "" } else { namesById.get(g.parentId) ?? "" })
        } |> collectArray) ?? return None
    } catch (e: Exception) {
        println("[JEV] group ranking failed: ${e.message}")
        return None
    }
    let byId = HashMap<String, CatalogGroup>()
    for (group in groups) {
        byId[group.id] = group
    }
    let hydrated = ranked |> map { id: String => byId.get(id) } |> filter { g: ?CatalogGroup => g.isSome() } |>
        map { g: ?CatalogGroup => g.getOrThrow() } |> collectArray
    if (hydrated.isEmpty()) { None } else { hydrated }
}

func stringsJson(values: Array<String>): JsonArray {
    JsonArray(values |> map { v: String => (JsonString(v) as JsonValue).getOrThrow() } |> collectArrayList)
}

public func matchGroupsWithModel(task: TaskModel, intent: SearchIntent, groups: Array<CatalogGroup>): (Array<CatalogGroup>, String) {
    let prompt = "ORIGINAL QUERY: \"${intent.originalQuery}\"\nSEARCH INTENT:\n${intent.json().toString()}\n" +
        "SEARCH TERMS:\n${stringsJson(searchTerms(intent)).toString()}\nGROUPS (${groups.size}):\n${groupsJson(groups).toString()}\n\n" +
        GROUP_REPLY_FORMAT
    let reply = task.ask(CATALOG_NAMESPACE, prompt, 0, system: GROUP_MATCH_PROMPT)
    let raw = if (reply == "") { "null" } else { reply }
    (parseGroupListResponse(raw), raw)
}

func pickGroups(selection: GroupSelection, intent: SearchIntent, allGroups: Array<CatalogGroup>, task: ?TaskModel,
    ranker: GroupJevRanker): Unit {
    if (selection.candidates.isEmpty()) {
        println("[TOKENS] No candidate groups retrieved; skipping group matching LLM call")
        return
    }
    if (let Some(ranked) <- rankGroupsWithJev(intent.originalQuery, selection.candidates, allGroups, ranker)) {
        println("[TOKENS] Group matching answered by jev (${ranked.size}/${selection.candidates.size} groups kept); no LLM call")
        selection.groups = ranked
        selection.raw = groupsJson(ranked).toString()
        selection.source = "jev"
        return
    }
    let model = task ?? throw AiError(0, "no chat model is configured")
    let (groups, raw) = matchGroupsWithModel(model, intent, selection.candidates)
    selection.groups = groups
    selection.raw = raw
    selection.source = "name_llm"
}

public func selectCatalogGroups(intent: SearchIntent, allGroups: Array<CatalogGroup>, task: ?TaskModel, embedder: ?Embedder,
    ranker!: GroupJevRanker = { query: String, groups: Array<(CatalogGroup, String)> => jevRankGroups(query, groups) }):
    GroupSelection {
    let selection = GroupSelection()
    let (lexical, topScore) = rankGroupsByIntent(intent, allGroups, limit: LEXICAL_CANDIDATE_LIMIT)
    selection.lexicalCount = lexical.size
    selection.topScore = topScore
    if (!lexical.isEmpty() && shouldSkipGroupLlm(topScore, hasRecognizedHead(intent))) {
        println("[TOKENS] Skipping group matching LLM call; local score ${topScore} >= ${LOCAL_MATCH_SKIP_THRESHOLD}")
        selection.candidates = lexical
        selection.groups = lexical
        selection.raw = groupsJson(lexical).toString()
        selection.source = "lexical"
        return selection
    }
    let (embedded, tokens) = retrieveByEmbedding(intent, allGroups, HashSet<String>(lexical |> map { g: CatalogGroup => g.id } |> collectArray),
        MERGED_CANDIDATE_LIMIT, embedder)
    selection.embeddingCount = embedded.size
    selection.embeddingTokens = tokens
    selection.candidates = mergeCandidateGroups(lexical, embedded, MERGED_CANDIDATE_LIMIT)
    println("[TOKENS] Retrieved ${selection.candidates.size} candidate groups out of ${allGroups.size} " +
        "(lexical=${lexical.size} topScore=${topScore}, embedding=${embedded.size})")
    pickGroups(selection, intent, allGroups, task, ranker)
    selection
}

public func widenCatalogGroups(intent: SearchIntent, allGroups: Array<CatalogGroup>, tried: Array<String>, task: ?TaskModel,
    embedder: ?Embedder, ranker!: GroupJevRanker = { query: String, groups: Array<(CatalogGroup, String)> => jevRankGroups(query, groups) }):
    GroupSelection {
    let selection = GroupSelection()
    let (widened, tokens) = retrieveByEmbedding(intent, allGroups, HashSet<String>(tried), FALLBACK_GROUP_LIMIT, embedder)
    selection.embeddingCount = widened.size
    selection.embeddingTokens = tokens
    selection.candidates = widened
    println("[TOKENS] Retry retrieved ${widened.size} groups, used ${tokens} tokens")
    if (!widened.isEmpty()) {
        pickGroups(selection, intent, allGroups, task, ranker)
    }
    selection
}

public func rankTreeLevel(task: TaskModel, intent: SearchIntent): (Array<String>, Array<CatalogGroup>) -> Array<CatalogGroup> {
    { path: Array<String>, groups: Array<CatalogGroup> =>
        let prompt = "ORIGINAL QUERY: \"${intent.originalQuery}\"\nPATH SO FAR: ${stringsJson(path).toString()}\n" +
            "GROUPS (${groups.size}):\n${groupsJson(groups).toString()}\n\n${GROUP_REPLY_FORMAT}"
        let reply = task.ask(CATALOG_NAMESPACE, prompt, 0, system: TREE_LEVEL_PROMPT)
        parseRankedGroupPicks(if (reply == "") { "null" } else { reply })
    }
}

public func walkCatalogTree(allGroups: Array<CatalogGroup>, tried: Array<String>,
    rankLevel: (Array<String>, Array<CatalogGroup>) -> Array<CatalogGroup>): LeafWalk {
    LeafWalk(groupChildIndex(allGroups), HashSet<String>(tried), rankLevel).run()
}
