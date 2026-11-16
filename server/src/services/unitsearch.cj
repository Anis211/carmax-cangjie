package carmax_server.services

import std.collection.*
import std.env.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*
import carmax_server.vendors.*

const UNIT_LOOKAHEAD = 3
const VISUAL_MIN_CONFIDENCE = 0.5
const VISUAL_CALL_BUDGET_MILLIS = 45_000
const MAX_IMAGE_URL_CHARS = 2048
const MAX_VISUAL_REASON_CHARS = 240
const MAX_LOGGED_LABELS = 25
let RELEVANT_FEATURES = ["Ось установки", "Сторона установки", "Ассортимент"]
const IDENTITY_SYSTEM = "Reply with JSON only -- no prose, no markdown fences."
const PART_REPLY_FORMAT = "RETURN ONLY VALID JSON: array of 1-3 exact rosskoParts objects, best match first, OR []."
const VISUAL_SYSTEM = "You visually inspect an automotive exploded-diagram (schematic) image to find one specific part described " +
    "by the search intent. The diagram has numbered callouts; LABELS lists each callout's code and the catalog's name for it. " +
    "Identify the part by its shape, position, and function IN THE IMAGE -- never by trusting the catalog name text alone. " +
    "Return JSON only: {\"found\":true|false,\"codeOnImage\":\"the matching callout code, or empty string if not found\"," +
    "\"confidence\":0.0,\"reason\":\"short visual reason\"}. Use found:false whenever the part is not visibly present on this " +
    "diagram or you are not reasonably confident."

public struct CatalogVehicle {
    public CatalogVehicle(public let ssd: String, public let vehicleId: String, public let catalogId: String) {}
}

public type ImageCheck = (String, JsonArray, SearchIntent) -> String

public class VisualMatch {
    public VisualMatch(public let found: Bool, public let codeOnImage: String, public let reason: String,
        public let confidence!: ?Float64 = None) {}

    static func none(reason: String, confidence!: ?Float64 = None): VisualMatch {
        VisualMatch(false, "", reason, confidence: confidence)
    }
}

public class UnitSearchResult {
    public var parsed: ?JsonObject = None
    public var candidates: Array<JsonObject> = []
    public var diagramSelection: ?JsonObject = None
    public var raw = "null"
    public var context: ?JsonObject = None
    public var stopped = false
    public let unitsRead = ArrayList<JsonObject>()
}

class PreparedUnit {
    var info: ?JsonObject = None
    var raw: ?String = None
    var candidates: Array<JsonObject> = []
    var diagramSelection: ?JsonObject = None
    var imageUrl = ""
    var jevPicked: ?HashSet<String> = None
    var gateRejected = false

    PreparedUnit(let group: CatalogGroup, let unit: JsonObject) {}

    func unitId(): String {
        jsonScalar(unit.get("id"))
    }

    func rosskoParts(): Array<JsonObject> {
        info.map { parsed: JsonObject => jsonObjects(parsed.get("rosskoParts")).toArray() } ?? []
    }

    func diagramParts(): Array<JsonObject> {
        info.map { parsed: JsonObject => jsonObjects(parsed.get("parts")).toArray() } ?? []
    }
}

public func compressParts(parts: Array<JsonObject>): JsonArray {
    let compressed = JsonArray()
    for (part in parts) {
        let id = jsonScalar(part.get("id")).trimAscii()
        let number = jsonScalar(part.get("partNumber")).trimAscii()
        let name = partDisplayName(part).trimAscii()
        if (id == "" || number == "" || name == "") {
            continue
        }
        let row = jsonObjectOf([("id", JsonString(id)), ("partNumber", JsonString(number)), ("goodsName", JsonString(name))])
        let features = jsonObjects(part.get("features")) |> filter { f: JsonObject => RELEVANT_FEATURES.contains(jsonText(f, "name")) } |>
            map { f: JsonObject => (f as JsonValue).getOrThrow() } |> collectArrayList
        if (!features.isEmpty()) {
            row.put("features", JsonArray(features))
        }
        compressed.add(row)
    }
    compressed
}

public func parsePartListResponse(raw: String): Array<JsonObject> {
    var cleaned = raw.trimAscii()
    for (fence in ["```json", "```JSON", "```"] where cleaned.startsWith(fence) && cleaned.endsWith("```") && cleaned.size >= fence.size + 3) {
        cleaned = cleaned[fence.size..cleaned.size - 3].trimAscii()
        break
    }
    if (["null", "\"null\"", "\"\"", "[]", ""].contains(cleaned)) {
        return []
    }
    let parsed = try {
        JsonValue.fromStr(cleaned)
    } catch (_: Exception) {
        match ((sliceJson(cleaned, "[", "]"), sliceJson(cleaned, "{", "}"))) {
            case (Some(found), _) => found
            case (None, Some(found)) => found
            case _ =>
                println("[MATCH] Failed to parse part-list response: ${clipLog(cleaned)}")
                return []
        }
    }
    match (parsed) {
        case list: JsonArray => jsonObjects(list).toArray()
        case object: JsonObject => [object]
        case _ => []
    }
}

func sliceJson(text: String, open: String, close: String): ?JsonValue {
    let start = text.indexOf(open) ?? return None
    let end = text.lastIndexOf(close) ?? return None
    if (end <= start) {
        return None
    }
    try { JsonValue.fromStr(text[start..end + 1]) } catch (_: Exception) { None }
}

func clipLog(text: String): String {
    let runes = text.toRuneArray()
    if (runes.size <= 200) { text } else { String(runes[..200]) }
}

func validImageUrl(url: String): Bool {
    url.size > 0 && url.size <= MAX_IMAGE_URL_CHARS && (url.startsWith("https://") || url.startsWith("http://")) &&
        url.indexOf("://").map { at: Int64 => url.size > at + 3 } == Some(true)
}

public func diagramLabels(parts: Array<JsonObject>, unitId: String): JsonArray {
    let scoped = parts |> filter { part: JsonObject => unitId == "" || jsonScalar(part.get("unitId")) == unitId } |> collectArray
    let source = if (scoped.isEmpty()) { parts } else { scoped }
    let seen = HashSet<String>()
    let labels = JsonArray()
    for (part in source) {
        let code = jsonText(part, "codeOnImage").trimAscii()
        let name = partDisplayName(part).trimAscii()
        if (code != "" && name != "" && seen.add(code)) {
            labels.add(jsonObjectOf([("codeOnImage", JsonString(code)), ("goodsName", JsonString(name))]))
        }
    }
    labels
}

public func searchPartOnDiagramImage(imageUrl: String, unitId: String, parts: Array<JsonObject>, intent: SearchIntent,
    checkImage: ?ImageCheck): VisualMatch {
    if (!validImageUrl(imageUrl)) {
        return VisualMatch.none("image_url_missing")
    }
    let labels = diagramLabels(parts, unitId)
    if (labels.size() == 0) {
        return VisualMatch.none("no_labeled_parts")
    }
    let check = checkImage ?? return VisualMatch.none("visual_model_failure")
    let listed = String.join(jsonObjects(labels).toArray()[..min(labels.size(), MAX_LOGGED_LABELS)] |>
        map { l: JsonObject => "${jsonText(l, "codeOnImage")}:${jsonText(l, "goodsName")}" } |> collectArray, delimiter: ", ")
    println("[VISUAL] Checking diagram image for unit ${unitId} against ${labels.size()} labeled part name(s): ${listed}")
    let raw = try { check(imageUrl, labels, intent) } catch (e: Exception) {
        return VisualMatch.none(if (e.message.contains("deadline")) { "visual_timeout" } else { "visual_model_failure" })
    }
    let parsed = try { extractJson(raw) } catch (_: Exception) { return VisualMatch.none("malformed_visual_response") }
    let code = jsonText(parsed, "codeOnImage").trimAscii()
    let confidence = match (parsed.get("confidence")) {
        case Some(n: JsonFloat) => Some(min(1.0, max(0.0, n.getValue())))
        case Some(n: JsonInt) => Some(min(1.0, max(0.0, Float64(n.getValue()))))
        case _ => None<Float64>
    }
    let found = match (parsed.get("found")) {
        case Some(flag: JsonBool) => flag.getValue() && code != ""
        case _ => false
    }
    let reason = clipLog(String.join(jsonText(parsed, "reason").split(" ", removeEmpty: true), delimiter: " "))
    if (!found) {
        return VisualMatch.none(if (reason == "") { "visual_no_match" } else { reason }, confidence: confidence)
    }
    if (let Some(c) <- confidence) {
        if (c < VISUAL_MIN_CONFIDENCE) {
            return VisualMatch.none("visual_low_confidence", confidence: c)
        }
    }
    if (!(jsonObjects(labels) |> any { l: JsonObject => jsonText(l, "codeOnImage") == code })) {
        return VisualMatch.none("code_not_on_diagram", confidence: confidence)
    }
    VisualMatch(true, code, reason, confidence: confidence)
}

public func visualCheckWith(agent: ChatAgent): ImageCheck {
    { imageUrl: String, labels: JsonArray, intent: SearchIntent =>
        let text = "SEARCH INTENT (user-derived; the name-based catalog search already failed, so do not trust group/part text " +
            "over what you see): ${intent.json().toString()}\nLABELS ON THIS DIAGRAM (codeOnImage -> catalog name, for anchoring " +
            "your answer to a real callout only):\n${labels.toString()}"
        let content = JsonArray([jsonObjectOf([("type", JsonString("text")), ("text", JsonString(text))]),
            jsonObjectOf([("type", JsonString("image_url")), ("image_url", jsonObjectOf([("url", JsonString(imageUrl)),
                ("detail", JsonString("high"))]))])])
        let messages = ArrayList<JsonObject>([jsonObjectOf([("role", JsonString("system")), ("content", JsonString(VISUAL_SYSTEM))]),
            jsonObjectOf([("role", JsonString("user")), ("content", content)])])
        let model = nonBlankText(getVariable("ROSSKO_VISUAL_MODEL") ?? "") ?? catalogMatchModel()
        let completion = agent.chat(messages, jsonObjectOf([("model", JsonString(model)), ("temperature", JsonInt(0)),
            ("call_budget_ms", JsonInt(VISUAL_CALL_BUDGET_MILLIS))]))
        jsonText(firstMessage(completion), "content")
    }
}

func nonBlankText(value: String): ?String {
    if (value.trimAscii() == "") { None } else { value.trimAscii() }
}

public class UnitSearch {
    public var pickWithJev: (SearchIntent, Array<JsonObject>) -> ?Array<JsonObject> = {
        intent: SearchIntent, parts: Array<JsonObject> => jevPickUnitParts(intent, parts)
    }
    public var identityJev: IdentityJev = { reference: String, names: Array<String> => jevAnalogIdentity(reference, names) }
    public var checkImage: ?ImageCheck = None
    public var stopped: () -> Bool = { => false }
    let query: PartQuery

    public UnitSearch(let vehicle: CatalogVehicle, let intent: SearchIntent, let task: ?TaskModel,
        let fetchUnits: (CatalogGroup) -> Array<JsonObject>, let fetchUnitInfo: (JsonObject) -> ?JsonObject) {
        query = PartQuery.fromIntent(intent)
    }

    public static func live(db: Db, vehicle: CatalogVehicle, intent: SearchIntent, task: ?TaskModel, agent: ?ChatAgent): UnitSearch {
        let search = UnitSearch(vehicle, intent, task, { group: CatalogGroup =>
            let details = rosskoDetails(db, vehicle.ssd, vehicle.vehicleId, vehicle.catalogId, group.id, parentGroupId: group.parentId)
            let units = match (details.get("parsed")) {
                case Some(parsed: JsonObject) => jsonObjects(parsed.get("units")).toArray()
                case _ => Array<JsonObject>()
            }
            if (units.isEmpty()) {
                println("[TOKENS] No units found for group ${group.id}")
            }
            units
        }, { unit: JsonObject =>
            match (rosskoUnit(db, jsonText(unit, "ssd"), vehicle.catalogId, jsonScalar(unit.get("id"))).get("parsed")) {
                case Some(parsed: JsonObject) => parsed
                case _ => None
            }
        })
        search.checkImage = agent.map { a: ChatAgent => visualCheckWith(a) }
        search
    }

    func prepare(group: CatalogGroup, unit: JsonObject, fetched!: ?JsonObject = None, llmOnly!: Bool = false): PreparedUnit {
        let prepared = PreparedUnit(group, unit)
        let info = match (fetched) {
            case Some(known) => known
            case None => fetchUnitInfo(unit) ?? return prepared
        }
        let rows = jsonObjects(info.get("rosskoParts")).toArray()
        if (rows.isEmpty()) {
            println("[TOKENS] No rosskoParts found for unit ${prepared.unitId()}")
            return prepared
        }
        prepared.info = info
        let compatible = filterPartsForQuery(query, rows)
        if (compatible.isEmpty()) {
            println("[MATCH] Component gate rejected all ${rows.size} parts in unit ${prepared.unitId()}; continuing")
            prepared.gateRejected = true
            return prepared
        }
        let jevPicks = if (llmOnly) {
            None<Array<JsonObject>>
        } else {
            try { pickWithJev(intent, compatible) } catch (e: Exception) {
                println("[JEV] unit part pick failed: ${e.message}")
                None<Array<JsonObject>>
            }
        }
        let picked = match (jevPicks) {
            case Some(picks) =>
                prepared.jevPicked = HashSet<String>(picks |> map { p: JsonObject => partKey(p) } |> collectArray)
                println("[TOKENS] Part matching answered by jev in unit ${prepared.unitId()} (${picks.size}/${compatible.size} rows picked); no LLM call")
                prepared.raw = compressParts(picks).toString()
                picks
            case None =>
                let model = task ?? throw AiError(0, "no chat model is configured")
                let prompt = "ORIGINAL QUERY: \"${intent.originalQuery}\"\nSEARCH INTENT:\n${intent.json().toString()}\n" +
                    "SEARCH TERMS:\n${stringsJson(searchTerms(intent)).toString()}\n" +
                    "PARTS (${compressParts(prepared.diagramParts()).size()}):\n${compressParts(prepared.diagramParts()).toString()}\n" +
                    "ROSSKO PARTS (${compressParts(compatible).size()}):\n${compressParts(compatible).toString()}\n\n${PART_REPLY_FORMAT}"
                let reply = model.ask(CATALOG_NAMESPACE, prompt, 0, system: PART_MATCH_PROMPT)
                let raw = if (reply == "") { "null" } else { reply }
                prepared.raw = raw
                parsePartListResponse(raw)
        }
        let provenance = normalizePartCandidates(picked, rows)
        var candidates = selectValidatedPartCandidates(query, picked, rows)
        if (provenance.size > candidates.size) {
            println("[MATCH] Rejected ${provenance.size - candidates.size} provenance-valid but query-incompatible LLM candidate(s) in unit ${prepared.unitId()}")
        }
        let unitMeta = match (info.get("unit")) {
            case Some(meta: JsonObject) => meta
            case _ => JsonObject()
        }
        let imageUrl = toSourceResolution(nonBlankText(jsonText(unitMeta, "imageUrl")) ?? jsonText(unit, "imageUrl"))
        let position = intent.constraints.componentPosition
        let order = orderCandidatesByDiagramPosition(candidates, prepared.diagramParts(), prepared.unitId(), position)
        prepared.diagramSelection = jsonObjectOf([("unitId", JsonString(prepared.unitId())), ("imageUrl", JsonString(imageUrl)),
            ("componentPosition", if (position == "") { JsonNull() } else { JsonString(position) }), ("applied", JsonBool(order.applied)),
            ("changed", JsonBool(order.changed)), ("reason", JsonString(order.reason)),
            ("separation", order.separation.map { s: Float64 => (JsonFloat(s) as JsonValue).getOrThrow() } ?? JsonNull()),
            ("evidence", order.evidence)])
        if (order.applied) {
            candidates = order.ordered
            println("[DIAGRAM] unit ${prepared.unitId()}: \"${position}\" resolved by callout X (${order.reason}, changed=${order.changed})")
        } else if (candidates.size > 1) {
            println("[DIAGRAM] unit ${prepared.unitId()}: keeping name-match order (${order.reason})")
        }
        prepared.candidates = candidates
        prepared.imageUrl = imageUrl
        prepared
    }

    func validate(prepared: PreparedUnit): Array<JsonObject> {
        var candidates = prepared.candidates
        if (candidates.isEmpty()) {
            return []
        }
        let answeredByPick = match (prepared.jevPicked) {
            case Some(keys) => candidates |> all { part: JsonObject => keys.contains(partKey(part)) }
            case None => false
        }
        if (!answeredByPick) {
            let verdict = verifyPartIdentity(intent.originalQuery, candidates |> map { part: JsonObject =>
                IdentityCandidate("", partDisplayName(part))
            } |> collectArray, { prompt: String =>
                let model = task ?? throw AiError(0, "no chat model is configured")
                model.ask(CATALOG_NAMESPACE, prompt, 0, system: IDENTITY_SYSTEM, jsonObject: true)
            }, jev: identityJev)
            if (verdict.applied) {
                let checked = candidates
                candidates = verdict.kept |> map { i: Int64 => checked[i] } |> collectArray
                if (candidates.isEmpty()) {
                    println("[IDENTITY_CHECK] Rejected all candidate(s) in unit ${prepared.unitId()} as a different kind of part than \"${intent.originalQuery}\"")
                    return []
                }
            }
        }
        if (prepared.imageUrl == "") {
            return candidates
        }
        let visual = searchPartOnDiagramImage(prepared.imageUrl, prepared.unitId(), prepared.diagramParts(), intent, checkImage)
        println("[VISUAL_IDENTITY_CHECK] unit ${prepared.unitId()}: found=${visual.found} code=${if (visual.codeOnImage == "") { "-" } else { visual.codeOnImage }}")
        if (!visual.found) {
            return candidates
        }
        let target = try {
            resolvePartSelector(ArrayList<JsonObject>(prepared.diagramParts()), prepared.unitId(), PartSelector.CodeOnImage(visual.codeOnImage))
        } catch (_: SelectionError) {
            return candidates
        }
        if (!candidateMatchesDiagramPart(candidates[0], target.oemCode, target.nsiPartId)) {
            println("[VISUAL_IDENTITY_CHECK] unit ${prepared.unitId()}: diagram evidence points to a different part (oemCode=${target.oemCode}) than the text match \"${jsonScalar(candidates[0].get("partNumber"))}\" -- rejecting")
            return []
        }
        candidates
    }

    public func searchGroups(groups: Array<CatalogGroup>): UnitSearchResult {
        let result = UnitSearchResult()
        let usable = groups |> filter { g: CatalogGroup => g.id != "" } |> collectArray
        let queue = ArrayList<(CatalogGroup, JsonObject)>()
        var start = 0
        while (start < usable.size) {
            let batch = usable[start..min(start + UNIT_LOOKAHEAD, usable.size)]
            let futures = batch |> map { group: CatalogGroup => spawn { unitsOf(group) } } |> collectArray
            for (i in 0..batch.size) {
                for (unit in futures[i].get() where jsonText(unit, "ssd") != "" && jsonScalar(unit.get("id")) != "") {
                    queue.add((batch[i], unit))
                }
            }
            start += UNIT_LOOKAHEAD
        }
        let pending = HashMap<Int64, Future<?PreparedUnit>>()
        for (index in 0..queue.size) {
            for (ahead in index..min(index + UNIT_LOOKAHEAD, queue.size) where !pending.contains(ahead) && !stopped()) {
                let (group, unit) = queue[ahead]
                pending[ahead] = spawn { prepareSafely(group, unit) }
            }
            let next = pending.remove(index) ?? break
            var prepared = next.get() ?? continue
            if (stopped()) {
                break
            }
            if (let Some(raw) <- prepared.raw) {
                result.raw = raw
            }
            let info = prepared.info ?? continue
            result.unitsRead.add(info)
            if (prepared.gateRejected) {
                continue
            }
            result.candidates = prepared.candidates
            result.diagramSelection = prepared.diagramSelection
            var checked = try { validate(prepared) } catch (e: Exception) {
                println("[TOKENS] Error processing unit ${prepared.unitId()}: ${e.message}")
                continue
            }
            if (checked.isEmpty() && prepared.jevPicked.isSome() && !stopped()) {
                println("[MATCH] jev's pick in unit ${prepared.unitId()} did not survive the checks -- asking the LLM for this unit")
                prepared = try { prepare(prepared.group, prepared.unit, fetched: info, llmOnly: true) } catch (e: Exception) {
                    println("[TOKENS] Error processing unit ${prepared.unitId()}: ${e.message}")
                    continue
                }
                if (let Some(raw) <- prepared.raw) {
                    result.raw = raw
                }
                result.candidates = prepared.candidates
                if (let Some(selection) <- prepared.diagramSelection) {
                    result.diagramSelection = selection
                }
                checked = if (prepared.gateRejected || prepared.info.isNone()) { [] } else {
                    try { validate(prepared) } catch (e: Exception) {
                        println("[TOKENS] Error processing unit ${prepared.unitId()}: ${e.message}")
                        continue
                    }
                }
            }
            result.candidates = checked
            if (!checked.isEmpty()) {
                result.parsed = checked[0]
                println("[MATCH] Found matching part: ${nonBlankText(jsonScalar(checked[0].get("partNumber"))) ?? jsonScalar(checked[0].get("id"))}")
                result.context = compatibilityContext(prepared)
                return result
            }
        }
        result.stopped = stopped()
        result
    }

    public func searchGroupsByImage(groups: Array<CatalogGroup>, maxUnits: Int64): (UnitSearchResult, Int64) {
        let result = UnitSearchResult()
        var checked = 0
        for (group in groups where group.id != "") {
            if (checked >= maxUnits || stopped()) {
                break
            }
            println("[VISUAL] Opening leaf group \"${group.name}\" (id=${group.id}) for units...")
            for (unit in unitsOf(group) where jsonText(unit, "ssd") != "" && jsonScalar(unit.get("id")) != "") {
                if (checked >= maxUnits || stopped()) {
                    break
                }
                checked++
                let prepared = PreparedUnit(group, unit)
                let fetched = try { fetchUnitInfo(unit) } catch (e: Exception) {
                    println("[VISUAL] Error processing unit ${prepared.unitId()}: ${e.message}")
                    continue
                }
                let info = fetched ?? continue
                prepared.info = info
                result.unitsRead.add(info)
                if (let Some(part) <- visualMatch(prepared)) {
                    result.parsed = part
                    result.candidates = [part]
                    result.raw = part.toString()
                    result.context = compatibilityContext(prepared)
                    result.diagramSelection = jsonObjectOf([("unitId", JsonString(prepared.unitId())),
                        ("imageUrl", JsonString(prepared.imageUrl)), ("componentPosition", JsonNull()), ("applied", JsonBool(true)),
                        ("changed", JsonBool(false)), ("reason", JsonString("visual_diagram_match")), ("separation", JsonNull())])
                    println("[VISUAL] Found matching part via diagram image: ${jsonScalar(part.get("partNumber"))}")
                    return (result, checked)
                }
            }
        }
        result.stopped = stopped()
        (result, checked)
    }

    func visualMatch(prepared: PreparedUnit): ?JsonObject {
        let diagram = prepared.diagramParts()
        let rows = prepared.rosskoParts()
        if (diagram.isEmpty() || rows.isEmpty()) {
            println("[VISUAL] No diagram parts or rosskoParts found for unit ${prepared.unitId()}")
            return None
        }
        let meta = match (prepared.info.flatMap { parsed: JsonObject => parsed.get("unit") }) {
            case Some(found: JsonObject) => found
            case _ => JsonObject()
        }
        prepared.imageUrl = toSourceResolution(nonBlankText(jsonText(meta, "imageUrl")) ?? jsonText(prepared.unit, "imageUrl"))
        let visual = searchPartOnDiagramImage(prepared.imageUrl, prepared.unitId(), diagram, intent, checkImage)
        println("[VISUAL] unit ${prepared.unitId()}: found=${visual.found} code=${visual.codeOnImage} reason=${visual.reason}")
        if (!visual.found) {
            return None
        }
        let target = try {
            resolvePartSelector(ArrayList<JsonObject>(diagram), prepared.unitId(), PartSelector.CodeOnImage(visual.codeOnImage))
        } catch (e: SelectionError) {
            println("[VISUAL] unit ${prepared.unitId()}: resolvePartSelector failed (${e.code}) for code ${visual.codeOnImage}")
            return None
        }
        let matched = rows |> filter { row: JsonObject => candidateMatchesDiagramPart(row, target.oemCode, target.nsiPartId) } |> first
        let part = match (matched) {
            case Some(found) => found
            case None =>
                println("[VISUAL] unit ${prepared.unitId()}: visual match ${target.oemCode} not found in rosskoParts")
                return None
        }
        if (filterPartsForQuery(query, [part]).isEmpty()) {
            println("[VISUAL] unit ${prepared.unitId()}: visual match ${jsonScalar(part.get("partNumber"))} rejected by directional gate")
            return None
        }
        part
    }

    func unitsOf(group: CatalogGroup): Array<JsonObject> {
        if (stopped()) {
            return []
        }
        try {
            fetchUnits(group)
        } catch (e: Exception) {
            println("[TOKENS] Error processing group ${group.id}: ${e.message}")
            []
        }
    }

    func prepareSafely(group: CatalogGroup, unit: JsonObject): ?PreparedUnit {
        try {
            prepare(group, unit)
        } catch (e: Exception) {
            println("[TOKENS] Error processing unit ${jsonScalar(unit.get("id"))}: ${e.message}")
            None
        }
    }

    func compatibilityContext(prepared: PreparedUnit): JsonObject {
        let context = jsonObjectOf([("unitImageUrl", JsonString(prepared.imageUrl)), ("ssd", JsonString(vehicle.ssd)),
            ("vehicleId", JsonString(vehicle.vehicleId)), ("catalogId", JsonString(vehicle.catalogId)),
            ("groupId", JsonString(prepared.group.id)), ("unitId", JsonString(prepared.unitId())),
            ("unitSsd", JsonString(nonBlankText(jsonText(prepared.unit, "ssd")) ?? vehicle.ssd))])
        if (prepared.group.parentId != "") {
            context.put("parentGroupId", JsonString(prepared.group.parentId))
        }
        context
    }
}
