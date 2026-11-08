package carmax_server.vendors

import std.collection.*
import stdx.encoding.json.*
import carmax_server.util.*

let ALATRADE_ATTEMPT_TIMEOUT = Duration.second * 180

public func alatradeSearch(auth: AlatradeAuth, partNumber: String, partName!: String = ""): JsonObject {
    let products = withVendorRetries({ _: VendorError => false }) { =>
        lastJsonDocument(runPython(scraper("alatrade_analogs.py"), deadline: deadlineIn(ALATRADE_ATTEMPT_TIMEOUT),
            args: [partNumber, auth.ci, auth.rem, partName], redact: [auth.ci, auth.rem]))
    }
    let result = JsonObject()
    match (products) {
        case list: JsonArray where partName != "" =>
            let filtered = sortPartsByName(jsonObjects(list), partName, dropUnrelated: true)
            result.put("analogs", JsonArray(filtered |> map { part: JsonObject => (part as JsonValue).getOrThrow() } |> collectArrayList))
            result.put("returned", JsonInt(filtered.size))
        case list: JsonArray =>
            result.put("analogs", list)
            result.put("returned", JsonInt(list.size()))
        case other => result.put("analogs", other)
    }
    result.put("attempts", JsonInt(LADDER_ATTEMPTS))
    result
}

func lastJsonDocument(stdout: String): JsonValue {
    if (stdout == "") {
        throw VendorError("empty_output", true)
    }
    try {
        return JsonValue.fromStr(stdout)
    } catch (_: Exception) {}
    let lines = stdout.split("\n") |> map { line: String => line.trimAscii() } |> filter { line: String => line != "" } |> collectArray
    if (lines.isEmpty()) {
        throw VendorError("no_json_line", true)
    }
    let last = try { JsonValue.fromStr(lines[lines.size - 1]) } catch (_: Exception) {
        throw VendorError("invalid_json_output", true)
    }
    if (let Some(list) <- (last as JsonArray)) {
        if (list.size() == 0) {
            throw VendorError("empty_array", true)
        }
    }
    last
}
