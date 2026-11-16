package carmax_server.parts

import std.collection.*
import std.math.*
import std.sort.*
import stdx.encoding.json.*
import carmax_server.util.*

public const MIN_DIAGRAM_SEPARATION_PX = 8.0

public func candidateMatchesDiagramPart(candidate: JsonObject, oemCode: String, nsiPartId: String): Bool {
    let candidateArticle = normalizeArticle(nonBlank(jsonScalar(candidate.get("partNumber"))) ?? jsonScalar(candidate.get("oemCode")))
    let partArticle = normalizeArticle(oemCode)
    if (candidateArticle == "" || candidateArticle != partArticle) {
        return false
    }
    let candidateId = (nonBlank(jsonScalar(candidate.get("id"))) ?? jsonScalar(candidate.get("nsiPartId"))).trimAscii()
    let partNsiId = nsiPartId.trimAscii()
    if (isNsiId(candidateId) && partNsiId != "") { candidateId == partNsiId } else { true }
}

func nonBlank(value: String): ?String {
    if (value.trimAscii() == "") { None } else { value }
}

func isNsiId(value: String): Bool {
    let upper = value.toAsciiUpper()
    upper.size > 3 && upper.startsWith("NSI") && (upper[3..].toRuneArray() |> all { r: Rune => r.isAsciiLetter() || r.isAsciiNumber() })
}

struct CalloutGeometry {
    CalloutGeometry(let centerX: Float64, let centerY: Float64, let rectangles: Int64, let codes: Array<String>) {}
}

func rectangleOf(position: JsonObject): ?(Float64, Float64, Float64, Float64) {
    let coordinates = ["x1", "x2", "y1", "y2"] |> map { key: String => numberOf(position.get(key)) } |> collectArray
    if (coordinates |> any { c: ?Float64 => c.isNone() }) {
        return None
    }
    (coordinates[0].getOrThrow(), coordinates[1].getOrThrow(), coordinates[2].getOrThrow(), coordinates[3].getOrThrow())
}

func numberOf(value: ?JsonValue): ?Float64 {
    match (value) {
        case Some(n: JsonInt) => Float64(n.getValue())
        case Some(n: JsonFloat) where !n.getValue().isNaN() && !n.getValue().isInf() => n.getValue()
        case _ => None
    }
}

func calloutGeometry(candidate: JsonObject, diagramParts: Array<JsonObject>): ?CalloutGeometry {
    var sumX = 0.0
    var sumY = 0.0
    var count = 0
    let codes = ArrayList<String>()
    let addCode = { code: String =>
        if (code.trimAscii() != "" && !codes.contains(code.trimAscii())) {
            codes.add(code.trimAscii())
        }
    }
    for (part in diagramParts where candidateMatchesDiagramPart(candidate, jsonScalar(part.get("oemCode")), jsonScalar(part.get("nsiPartId")))) {
        addCode(jsonText(part, "codeOnImage"))
        for (position in jsonObjects(part.get("imagePositions"))) {
            let (x1, x2, y1, y2) = rectangleOf(position) ?? continue
            sumX += (x1 + x2) / 2.0
            sumY += (y1 + y2) / 2.0
            count++
            addCode(jsonText(position, "code"))
        }
    }
    if (count == 0) {
        return None
    }
    CalloutGeometry(sumX / Float64(count), sumY / Float64(count), count, codes.toArray())
}

func partsForUnit(diagramParts: Array<JsonObject>, unitId: String): Array<JsonObject> {
    if (unitId == "") {
        return diagramParts
    }
    let scoped = diagramParts |> filter { part: JsonObject => jsonScalar(part.get("unitId")) == unitId } |> collectArray
    if (scoped.isEmpty()) { diagramParts } else { scoped }
}

public class DiagramOrder {
    public DiagramOrder(public let ordered: Array<JsonObject>, public let applied: Bool, public let changed: Bool,
        public let reason: String, public let separation: ?Float64, public let evidence: JsonArray) {}

    public static func unchanged(candidates: Array<JsonObject>, reason: String): DiagramOrder {
        DiagramOrder(candidates, false, false, reason, None, JsonArray())
    }
}

public func orderCandidatesByDiagramPosition(candidates: Array<JsonObject>, diagramParts: Array<JsonObject>, unitId: String,
    componentPosition: String, minimumSeparation!: Float64 = MIN_DIAGRAM_SEPARATION_PX): DiagramOrder {
    let direction = match (componentPosition) {
        case "front" => 1.0
        case "rear" => -1.0
        case _ => return DiagramOrder.unchanged(candidates, "no_component_position")
    }
    if (candidates.size < 2) {
        return DiagramOrder.unchanged(candidates, "single_candidate")
    }
    let parts = partsForUnit(diagramParts, unitId)
    if (parts.isEmpty()) {
        return DiagramOrder.unchanged(candidates, "no_diagram_parts")
    }
    let positioned = ArrayList<(JsonObject, CalloutGeometry)>()
    let unpositioned = ArrayList<JsonObject>()
    for (candidate in candidates) {
        match (calloutGeometry(candidate, parts)) {
            case Some(geometry) => positioned.add((candidate, geometry))
            case None => unpositioned.add(candidate)
        }
    }
    if (positioned.size < 2) {
        return DiagramOrder.unchanged(candidates, "insufficient_diagram_evidence")
    }
    sort(positioned, by: { a: (JsonObject, CalloutGeometry), b: (JsonObject, CalloutGeometry) =>
        (direction * a[1].centerX).compare(direction * b[1].centerX)
    }, stable: true)
    let separation = abs(positioned[0][1].centerX - positioned[1][1].centerX)
    if (separation < minimumSeparation) {
        return DiagramOrder.unchanged(candidates, "diagram_positions_indistinct")
    }
    let ordered = (positioned |> map { e: (JsonObject, CalloutGeometry) => e[0] } |> collectArray).concat(unpositioned.toArray())
    let changed = (0..ordered.size) |> any { i: Int64 => !refEq(ordered[i], candidates[i]) }
    let evidence = JsonArray()
    for (rank in 0..positioned.size) {
        let (candidate, geometry) = positioned[rank]
        evidence.add(jsonObjectOf([("rank", JsonInt(rank + 1)), ("partNumber", JsonString(jsonScalar(candidate.get("partNumber")))),
            ("goodsName", JsonString(jsonText(candidate, "goodsName"))),
            ("codes", JsonArray(geometry.codes |> map { c: String => (JsonString(c) as JsonValue).getOrThrow() } |> collectArrayList)),
            ("centerX", JsonInt(Int64(round(geometry.centerX)))), ("centerY", JsonInt(Int64(round(geometry.centerY)))),
            ("callouts", JsonInt(geometry.rectangles))]))
    }
    let reason = if (componentPosition == "rear") { "rightmost_callout_is_rear" } else { "leftmost_callout_is_front" }
    DiagramOrder(ordered, true, changed, reason, separation, evidence)
}
