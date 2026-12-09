package carmax_server.services

import std.collection.*
import std.convert.*
import std.env.*
import std.time.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*
import carmax_server.vendors.*

const MAX_OEM_CANDIDATES = 3
const NOT_FOUND_MARK = "NOT FOUND"
const DEFAULT_CATALOG_SEARCH_MILLIS = 150_000
const CATALOG_ROUTE_MARGIN_MILLIS = 5_000
const MIN_CATALOG_BUDGET_MILLIS = 1_000
let COMPAT_SCORE_BUDGET = Duration.second * 30

public class PartSearchError <: Exception {
    public var context: ?CarContext = None

    public PartSearchError(public let code: String, public let explanation!: String = "") {
        super(code)
    }
}

public class OemResolution {
    public var partNumber = ""
    public var selected: ?JsonObject = None
    public var candidates: Array<JsonObject> = []
    public var catalog: ?CatalogSearchOutcome = None
    public var vinCar: ?JsonObject = None
    public var carContext: ?CarContext = None
    public var fallback: ?OemResult = None
    public var compatibility: ?CompatScore = None
}

public class OemSources {
    public OemSources(
        public let searchCatalog: (String, String) -> CatalogSearchOutcome,
        public let recoverOem: (CarContext, String, String, String) -> (?OemResult, JsonObject),
        public let scoreCompat: (CarContext, String, String, String, String) -> CompatScore,
        public let articleExists: (String) -> Bool,
        public let describeCar: (?JsonObject) -> CarContext,
        public let geminiReady!: () -> Bool = { => geminiConfigured() }
    ) {}

    public static func live(db: Db, agent: ?ChatAgent, client: GenAI, savedCars: Array<JsonObject>, messages: ArrayList<JsonObject>,
        vin: String, budget!: Duration = catalogSearchBudget(None)): OemSources {
        OemSources({ searchVin: String, partName: String =>
            CatalogSearchRun.live(db, agent, budget: Some(budget)).run(partName, vehicleCatalog(db, searchVin))
        }, { context: CarContext, oemVin: String, partName: String, extra: String =>
            recoverOemViaGemini(db, context, oemVin, partName, client, extraInfo: extra)
        }, { context: CarContext, partName: String, oemCode: String, brand: String, guid: String =>
            let deadline = MonoTime.now() + COMPAT_SCORE_BUDGET
            scorePartCompatibility(db, context, partName, oemCode, guid, client, { car: ?ClientCar =>
                verifyOemFitment(oemCode, car, guid, deadline, { cardGuid: String, until: MonoTime => rosskoProductCard(db, cardGuid, deadline: until) })
            }, { rossko: FitmentVerdict, until: MonoTime =>
                verifyFitmentOnWeb(oemCode, partName, context, vin, rossko, until, client)
            }, brand: brand, deadline: deadline, modelOpinion: false)
        }, { article: String =>
            try { !jsonObjects(searchRosskoArticle(db, article).get("products")).isEmpty() } catch (e: Exception) {
                println("[GeminiCompat] existence probe failed (${e.message})")
                false
            }
        }, { vinCar: ?JsonObject =>
            if (vinCar.isNone() && normalizeVin(vin).isSome()) {
                buildVinCarProfile(vin, savedCars, findReferenceVehicleByVin(db, vin), { =>
                    describeSearchCar([], messages, agent, catalogMatchModel()) }, { code: String, known: CarFacts =>
                    if (geminiConfigured()) { decodeVinWithSearch(code, known, client, db: db) } else { None<CarFacts> } }) ??
                    throw CarDetailsNeeded()
            } else {
                resolveSearchCarContext(vinCar, savedCars, vin, messages, agent, catalogMatchModel())
            }
        })
    }
}

public func catalogSearchBudget(enrichmentDeadline: ?MonoTime, reserve!: Duration = Duration.millisecond * envMillis("POST_CATALOG_RESERVE_MS", 100_000)): Duration {
    let configured = Duration.millisecond * envMillis("CATALOG_SEARCH_TIMEOUT_MS", DEFAULT_CATALOG_SEARCH_MILLIS)
    let available = match (enrichmentDeadline) {
        case Some(end) => min(configured, max(Duration.millisecond, end - MonoTime.now() - reserve))
        case None => configured
    }
    max(Duration.millisecond * MIN_CATALOG_BUDGET_MILLIS, available - Duration.millisecond * CATALOG_ROUTE_MARGIN_MILLIS)
}

func envMillis(name: String, fallback: Int64): Int64 {
    match (Int64.tryParse(getVariable(name) ?? "")) {
        case Some(value) where value > 0 => value
        case _ => fallback
    }
}

public func oemListedInVinCatalog(outcome: ?CatalogSearchOutcome, oemCode: String): Bool {
    let target = normalizeArticle(oemCode)
    let read = outcome ?? return false
    target != "" && (read.unitsRead |> any { unit: JsonObject =>
        jsonObjects(unit.get("rosskoParts")).toArray().concat(jsonObjects(unit.get("parts")).toArray()) |> any { part: JsonObject =>
            normalizeArticle(jsonScalar(part.get("partNumber"))) == target
        }
    })
}

func catalogMissReason(outcome: CatalogSearchOutcome, selected: ?JsonObject, partNumber: String): String {
    if (outcome.stoppedAt != "" || outcome.units.parsed.isNone()) {
        "no_second_response"
    } else if (selected.isNone()) {
        "no_candidate"
    } else if (partNumber == NOT_FOUND_MARK || partNumber == "") {
        "not_found"
    } else {
        ""
    }
}

public func resolveOemNumber(sources: OemSources, vin: String, persistableVin: String, partName: String, rawSearchQuery: String):
    OemResolution {
    let resolution = OemResolution()
    let outcome = sources.searchCatalog(vin, partName)
    resolution.catalog = Some(outcome)
    resolution.vinCar = catalogVinCar(outcome.catalog)
    if (outcome.stoppedAt == "") {
        let found = outcome.units.candidates
        resolution.candidates = found[..min(found.size, MAX_OEM_CANDIDATES)]
    }
    resolution.selected = (resolution.candidates |> first) ?? (if (outcome.stoppedAt == "") { outcome.units.parsed } else { None })
    resolution.partNumber = resolution.selected.map { row: JsonObject => jsonScalar(row.get("partNumber")).trimAscii() } ?? ""
    let miss = catalogMissReason(outcome, resolution.selected, resolution.partNumber)
    try {
        if (miss != "") {
            recoverMissingOem(sources, resolution, persistableVin, partName, rawSearchQuery, miss)
        } else {
            checkCatalogOem(sources, resolution, persistableVin, partName, rawSearchQuery)
        }
    } catch (e: PartSearchError) {
        if (e.context.isNone()) {
            e.context = resolution.carContext
        }
        throw e
    }
    resolution
}

public func resolveDescribedOem(sources: OemSources, car: CarContext, partName: String, rawSearchQuery: String): OemResolution {
    let resolution = OemResolution()
    resolution.carContext = car
    try {
        recoverMissingOem(sources, resolution, "", partName, rawSearchQuery, "described_only")
    } catch (e: PartSearchError) {
        e.context = e.context ?? car
        throw e
    }
    resolution
}

func recoverMissingOem(sources: OemSources, resolution: OemResolution, vin: String, partName: String, rawSearchQuery: String,
    reason: String): Unit {
    println("[GeminiOEM] the Rossko OEM searcher found no article (reason=${reason})")
    if (!sources.geminiReady()) {
        println("[GeminiOEM] GEMINI_API_KEY not set — fallback skipped, customer sees not-found")
        throw PartSearchError("no_part_found")
    }
    let context = resolution.carContext ?? (try { sources.describeCar(resolution.vinCar) } catch (_: CarDetailsNeeded) {
        throw PartSearchError("needs_car_details")
    })
    resolution.carContext = context
    let (recovered, diagnostics) = sources.recoverOem(context, vin, partName, rawSearchQuery)
    let found = match (recovered) {
        case Some(result) => result
        case None =>
            let rejected = jsonText(diagnostics, "rejected")
            println("[GeminiOEM] FALLBACK ENDED at gate=${if (rejected == "") { "no_result" } else { rejected }}")
            if (rejected == "part_not_applicable") {
                throw PartSearchError("part_not_applicable", explanation: jsonText(diagnostics, "notApplicableReason"))
            }
            if (jsonText(diagnostics, "neededInfo") != "") {
                throw PartSearchError("needs_part_details", explanation: jsonText(diagnostics, "neededInfo"))
            }
            throw PartSearchError("no_part_found")
    }
    resolution.fallback = found
    resolution.partNumber = found.oem
    println("[GeminiOEM] proceeding to the vendor searchers with ${found.oem} — gates 1 and 2 run after aggregation")
}

func checkCatalogOem(sources: OemSources, resolution: OemResolution, vin: String, partName: String, rawSearchQuery: String): Unit {
    let context = resolution.vinCar.flatMap { car: JsonObject => contextFromVinCar(car) }
    resolution.carContext = context
    let selected = resolution.selected ?? JsonObject()
    let compat = if (oemListedInVinCatalog(resolution.catalog, resolution.partNumber)) {
        let confirmed = CompatScore()
        confirmed.percent = Some(100)
        confirmed.verdict = "confirmed"
        confirmed.source = "vin_catalog"
        confirmed.applied = true
        confirmed
    } else {
        match (context) {
            case Some(car) => sources.scoreCompat(car, partName, resolution.partNumber,
                firstNonBlank([jsonText(selected, "brandName"), jsonText(selected, "brand")]),
                firstNonBlank([jsonScalar(selected.get("nsiPartId")), jsonScalar(selected.get("id")), jsonScalar(selected.get("guid"))]))
            case None => CompatScore.skip("no_car_context")
        }
    }
    resolution.compatibility = compat
    let rejects = compat.applied && (compat.verdict == "rejected" || compat.verdict == "likely_incompatible")
    if (!rejects) {
        return
    }
    if (!compat.source.startsWith("rossko_cartypes")) {
        println("[GeminiCompat] verdict=${compat.verdict} came from ${compat.source} — a model opinion; keeping the catalog's VIN-derived ${resolution.partNumber}")
        return
    }
    println("[GeminiCompat] verdict=${compat.verdict} (source=${compat.source}) — asking the OEM fallback for a second opinion")
    let (second, _) = match (context) {
        case Some(car) => sources.recoverOem(car, vin, partName, rawSearchQuery)
        case None => (None<OemResult>, JsonObject())
    }
    let decision = match (second) {
        case None => "kept_catalog_oem (fallback gave nothing)"
        case Some(other) where normalizeArticle(other.oem) == normalizeArticle(resolution.partNumber) =>
            "kept_catalog_oem (CONFLICT: fallback re-proposed the number the compatibility check rejected)"
        case Some(other) where sources.articleExists(other.oem) =>
            resolution.fallback = other
            resolution.partNumber = other.oem
            resolution.selected = None
            "replaced_with_gemini_oem"
        case Some(_) => "kept_catalog_oem (suggested number not at Rossko)"
    }
    println("[GeminiCompat] decision: ${decision}")
}

func firstNonBlank(values: Array<String>): String {
    (values |> filter { v: String => v.trimAscii() != "" } |> first) ?? ""
}
