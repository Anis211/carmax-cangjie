package carmax_server.services

import std.collection.*
import std.time.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

const VISUAL_SEARCH_MAX_UNITS = 10

public class CatalogSearchOutcome {
    public var groups: Array<CatalogGroup> = []
    public var groupsRaw = "null"
    public var units = UnitSearchResult()
    public var intent: ?SearchIntent = None
    public var stoppedAt = ""
    public let unitsRead = ArrayList<JsonObject>()
    public let metrics = JsonObject()

    public CatalogSearchOutcome(public let catalog: JsonObject) {}

    public func json(): JsonObject {
        let found = stoppedAt == ""
        let units = this.units
        metrics.put("deadlineReached", JsonBool(stoppedAt != "" && stoppedAt != "interrupted"))
        if (!found) {
            metrics.put("stoppedAtStage", JsonString(stoppedAt))
        }
        jsonObjectOf([("success", JsonBool(true)), ("firstResponseData", groupsJson(groups)),
            ("secondResponseData", if (found) { units.parsed ?? JsonNull() } else { JsonNull() }),
            ("candidateParts", if (found) { objectsJson(units.candidates) } else { JsonArray() }),
            ("diagramSelection", if (found) { units.diagramSelection ?? JsonNull() } else { JsonNull() }),
            ("firstResponseRaw", if (found) { JsonString(groupsRaw) } else { JsonNull() }),
            ("secondResponseRaw", JsonString(if (found) { units.raw } else { "null" })), ("catalogData", catalog),
            ("unitsData", if (found) { objectsJson(units.unitsRead.toArray()) } else { JsonArray() }),
            ("unitsRead", objectsJson(unitsRead.toArray())),
            ("compatibilityContext", if (found) { units.context ?? JsonNull() } else { JsonNull() }),
            ("searchIntent", intent.map { i: SearchIntent => (i.json() as JsonValue).getOrThrow() } ?? JsonNull()),
            ("tokenMetrics", metrics)])
    }
}

func objectsJson(objects: Array<JsonObject>): JsonArray {
    JsonArray(objects |> map { o: JsonObject => (o as JsonValue).getOrThrow() } |> collectArrayList)
}

public func catalogVehicleOf(stored: JsonObject): CatalogVehicle {
    let car = vehicleOf(stored)
    CatalogVehicle(jsonText(car, "ssd"), jsonText(car, "vehicleId"), jsonText(car, "catalogId"))
}

public class CatalogSearchRun {
    public var groupRanker: GroupJevRanker = { query: String, groups: Array<(CatalogGroup, String)> => jevRankGroups(query, groups) }

    public CatalogSearchRun(let task: ?TaskModel, let embeddings: ?Embedder, let unitSearchFor: (CatalogVehicle, SearchIntent) -> UnitSearch,
        let deadline!: ?MonoTime = None) {}

    public static func live(db: Db, agent: ?ChatAgent, budget!: ?Duration = None): CatalogSearchRun {
        let task = agent.map { a: ChatAgent => TaskModel(db, a) }
        CatalogSearchRun(task, embedder(), { vehicle: CatalogVehicle, intent: SearchIntent =>
            UnitSearch.live(db, vehicle, intent, task, agent)
        }, deadline: budget.map { b: Duration => MonoTime.now() + b })
    }

    func stopped(): Bool {
        deadline.map { end: MonoTime => MonoTime.now() >= end } ?? false
    }

    func stop(outcome: CatalogSearchOutcome, stage: String): CatalogSearchOutcome {
        println("[catalogSearch] stopped at ${stage} (deadline) — ${outcome.unitsRead.size} unit page(s) read")
        outcome.stoppedAt = stage
        outcome
    }

    public func run(partName: String, catalog: JsonObject): CatalogSearchOutcome {
        let outcome = CatalogSearchOutcome(catalog)
        let groups = catalogGroups(catalog.get("groups"))
        if (stopped()) {
            return stop(outcome, "catalog")
        }
        println("[AI MATCHER] Matching part: \"${partName.trimAscii()}\" against ${groups.size} groups")
        let intent = catalogSearchIntent(partName, task)
        outcome.intent = intent
        if (stopped()) {
            return stop(outcome, "intent")
        }
        let selection = selectCatalogGroups(intent, groups, task, embeddings, ranker: groupRanker)
        outcome.groups = selection.groups
        outcome.groupsRaw = selection.raw
        let metrics = outcome.metrics
        metrics.put("localGroupLlmSkipped", JsonBool(selection.source == "lexical"))
        metrics.put("localMatchScore", JsonFloat(selection.topScore))
        metrics.put("lexicalGroupCount", JsonInt(selection.lexicalCount))
        metrics.put("embeddingGroupCount", JsonInt(selection.embeddingCount))
        metrics.put("mergedCandidateGroupCount", JsonInt(selection.candidates.size))
        metrics.put("totalGroupCount", JsonInt(groups.size))
        if (stopped()) {
            return stop(outcome, "group_matching")
        }
        let search = unitSearchFor(catalogVehicleOf(catalog), intent)
        search.stopped = { => stopped() }
        var units = search.searchGroups(selection.groups)
        outcome.unitsRead.add(all: units.unitsRead)
        if (units.parsed.isNone() && (units.stopped || stopped())) {
            return stop(outcome, "unit_search")
        }
        var matchSource = if (units.parsed.isSome()) { selection.source } else { "none" }
        let tried = selection.candidates |> map { g: CatalogGroup => g.id } |> collectArray
        var retried: Array<String> = []
        var fallbackUsed = false
        if (units.parsed.isNone() && tried.size < groups.size) {
            fallbackUsed = true
            println("[TOKENS] No match in retrieved set - widening to ${FALLBACK_GROUP_LIMIT} previously unseen groups")
            let widened = widenCatalogGroups(intent, groups, tried, task, embeddings, ranker: groupRanker)
            retried = widened.candidates |> map { g: CatalogGroup => g.id } |> collectArray
            metrics.put("fallbackGroupCount", JsonInt(widened.candidates.size))
            if (!widened.candidates.isEmpty()) {
                outcome.groups = widened.groups
                outcome.groupsRaw = widened.raw
                if (stopped()) {
                    return stop(outcome, "retry_group_matching")
                }
                units = search.searchGroups(widened.groups)
                outcome.unitsRead.add(all: units.unitsRead)
                if (units.parsed.isSome()) {
                    matchSource = "embedding_retry"
                } else if (units.stopped || stopped()) {
                    return stop(outcome, "retry_unit_search")
                }
            }
        }
        metrics.put("fallbackUsed", JsonBool(fallbackUsed))
        var physicalUsed = false
        if (units.parsed.isNone() && !groups.isEmpty()) {
            physicalUsed = true
            println("[PHYSICAL_LOCATION] Name-based matching exhausted - walking the catalog group tree top-down by physical installation location")
            let rankLevel: (Array<String>, Array<CatalogGroup>) -> Array<CatalogGroup> = match (task) {
                case Some(model) => rankTreeLevel(model, intent)
                case None => { _: Array<String>, _: Array<CatalogGroup> => Array<CatalogGroup>() }
            }
            let walk = walkCatalogTree(groups, tried.concat(retried), { path: Array<String>, level: Array<CatalogGroup> =>
                if (stopped()) { Array<CatalogGroup>() } else { rankLevel(path, level) }
            })
            if (stopped()) {
                return stop(outcome, "physical_location")
            }
            metrics.put("physicalLocationGroupCount", JsonInt(walk.leaves.size))
            metrics.put("physicalLocationLevelCalls", JsonInt(walk.levelCalls))
            if (!walk.leaves.isEmpty()) {
                let (visual, checked) = search.searchGroupsByImage(walk.leaves.toArray(), VISUAL_SEARCH_MAX_UNITS)
                outcome.unitsRead.add(all: visual.unitsRead)
                metrics.put("visualSearchUnitsChecked", JsonInt(checked))
                if (visual.parsed.isNone() && (visual.stopped || stopped())) {
                    return stop(outcome, "visual_search")
                }
                if (visual.parsed.isSome()) {
                    units = visual
                    matchSource = "physical_location_visual"
                }
            }
        }
        metrics.put("physicalLocationUsed", JsonBool(physicalUsed))
        metrics.put("matchSource", JsonString(matchSource))
        outcome.units = units
        outcome
    }
}
