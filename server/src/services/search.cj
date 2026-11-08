package carmax_server.services

import std.collection.*
import std.time.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

const MAX_PART_NAME = 200
const VIN_LENGTH = 17

public class Search {
    public Search(let db: Db, let auth: Auth) {}

    public func register(router: Router): Unit {
        router.post("/api/search/warehouse-availability", warehouseAvailability)
    }

    func warehouseAvailability(request: Request): Response {
        auth.requireUser(request)
        let body = request.json()
        let partName = clip(text(body, "partName"), MAX_PART_NAME) ?? ""
        let vin = clip(text(body, "vin").toAsciiUpper(), VIN_LENGTH) ?? ""
        let article = (if (text(body, "article") != "") { text(body, "article") } else { text(body, "oem") }).trimAscii()
        if (article == "" && partName == "") {
            throw ApiError(400, "Provide an article/oem, or a partName to resolve one.")
        }
        if (article != "" && !looksLikeArticle(article)) {
            throw ApiError(400, "That article is not a part-number shape.")
        }
        if (article == "") {
            throw ApiError(503,
                "OEM resolution is unavailable (GEMINI_API_KEY is not set). Send an article/oem directly to scan for it.")
        }
        let started = MonoTime.now()
        let candidate = jsonOf([("oem", JsonString(article)), ("superseded", JsonBool(false)), ("grounded", JsonBool(false)),
            ("reason", JsonNull()), ("source", JsonString("supplied"))])
        let report = buildAvailabilityReport(article, scanArticle(db, article, partName: partName))
        ok(jsonOf([("ok", JsonBool(true)), ("resolved", JsonBool(true)),
            ("partName", if (partName == "") { JsonNull() } else { JsonString(partName) }),
            ("vin", if (vin == "") { JsonNull() } else { JsonString(vin) }),
            ("resolution", jsonOf([("source", JsonString("supplied")), ("candidates", JsonArray([candidate])),
                ("diagnostics", JsonNull()), ("neededInfo", JsonNull())])),
            ("reports", JsonArray([report.toJson()])), ("summary", summarizeScan([report])),
            ("vendorsScanned", JsonArray(SCAN_VENDORS |> map { vendor: String => (JsonString(vendor) as JsonValue).getOrThrow() } |> collectArrayList)),
            ("elapsedMs", JsonInt((MonoTime.now() - started).toMilliseconds()))]))
    }
}
