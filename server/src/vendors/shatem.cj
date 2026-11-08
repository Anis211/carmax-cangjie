package carmax_server.vendors

import std.collection.*
import std.env.*
import std.regex.*
import stdx.encoding.json.*
import carmax_server.util.*

let SHATEM_ATTEMPT_TIMEOUT = Duration.second * 120
let AUTH_FAILURE = Regex("(?:HTTP|required)\\s*(?:401|403)|auth", [IgnoreCase])
let AUTH_REQUIRED = Regex("auth required", [IgnoreCase])

public func shatemProxyEnv(): Array<(String, String)> {
    let proxy = (getVariable("SHATEM_PROXY_URL") ?? "").trimAscii()
    if (proxy == "") {
        return []
    }
    [("HTTPS_PROXY", proxy), ("HTTP_PROXY", proxy), ("https_proxy", proxy), ("http_proxy", proxy)]
}

public func shatemSearch(auth: ShatemAuth, partNumber: String, agreement!: String = "", carData!: String = "{}"): JsonObject {
    let tokens = [auth.antiforgery, auth.accessToken, auth.refreshToken]
    let selection = shatemScript("shatem_part_selector.py",
        [partNumber, if (carData == "") { "{}" } else { carData }].concat(tokens), tokens)
    let selectionError = jsonText(selection, "error")
    if (selectionError != "") {
        if (AUTH_FAILURE.find(selectionError).isSome()) {
            throw VendorError("auth_expired", true, payload: selection)
        }
        throw VendorError("selection_failed", false, payload: selection)
    }
    let selected = match (selection.get("selected_part")) {
        case Some(part: JsonObject) where jsonTruthy(part.get("partId")) => part
        case _ =>
            let details = JsonObject()
            details.put("query", JsonString(partNumber))
            details.put("parts_found", selection.get("parts_found") ?? JsonNull())
            throw VendorError("no_suitable_part", false, payload: details)
    }
    let analogs = shatemScript("shatem_analogs.py",
        [jsonScalar(selected.get("partId")), agreement].concat(tokens).concat(
            [jsonScalar(selected.get("article")), jsonScalar(selected.get("tradeMark"))]), tokens)
    if (jsonText(analogs, "error") != "") {
        throw VendorError("analogs_failed", false, payload: analogs)
    }
    for (key in ["original_prices", "analogs_prices"]) {
        if (let Some(prices: JsonObject) <- analogs.get(key)) {
            if (AUTH_REQUIRED.find(jsonText(prices, "error")).isSome()) {
                throw VendorError("auth_expired", true, payload: prices)
            }
        }
    }
    let analogRows = jsonObjects(analogs.get("analogs_prices"))
    let originalRows = jsonObjects(analogs.get("original_prices"))
    let result = JsonObject()
    result.put("searched_number", JsonString(partNumber))
    result.put("selected_part", selected)
    result.put("selection_reason", selection.get("selection_reason") ?? JsonNull())
    result.put("analogs", flattenShatemRows(analogRows, selected, false))
    result.put("original_offers", flattenShatemRows(originalRows, selected, true))
    result.put("analogs_raw", JsonArray(analogRows |> map { row: JsonObject => (row as JsonValue).getOrThrow() } |> collectArrayList))
    result.put("analogs_media", analogs.get("analogs_media") ?? JsonArray())
    result.put("original_prices", analogs.get("original_prices") ?? JsonNull())
    result.put("attempts", JsonInt(LADDER_ATTEMPTS))
    result
}

func shatemScript(script: String, args: Array<String>, secrets: Array<String>): JsonObject {
    withVendorRetries({ _: VendorError => false }) { =>
        let stdout = runPython(scraper(script), deadline: deadlineIn(SHATEM_ATTEMPT_TIMEOUT), args: args,
            env: shatemProxyEnv(), redact: secrets)
        if (stdout == "") {
            throw VendorError("empty_output", true)
        }
        try {
            JsonValue.fromStr(stdout).asObject()
        } catch (_: Exception) {
            throw VendorError("invalid_json_output", true)
        }
    }
}

func flattenShatemRows(rows: ArrayList<JsonObject>, selected: JsonObject, isOriginal: Bool): JsonArray {
    let offers = ArrayList<JsonValue>()
    for (row in rows) {
        let info = match (row.get("partInfo")) {
            case Some(found: JsonObject) => found
            case _ => selected
        }
        for (price in jsonObjects(row.get("prices"))) {
            let firstDelivery = match ((price.get("deliveryInfo") ?? JsonNull())) {
                case delivery: JsonObject => jsonObjects(delivery.get("deliveryDateTimes")).iterator().next()
                case _ => None<JsonObject>
            }
            let offer = JsonObject()
            offer.put("name", firstTruthy(info, ["description", "descriptionFormatted"]))
            offer.put("article", firstTruthy(info, ["article", "itemNumber"]))
            offer.put("brand", firstTruthy(info, ["tradeMarkName"]))
            copyPresent(info, "id", offer, "guid")
            copyPresent(price, "price", offer, "price")
            copyPresent(price, "currencyCode", offer, "currency")
            offer.put("city", JsonString(jsonText(price, "city").trimAscii()))
            copyPresent(price, "availability", offer, "availability")
            copyPresent(price, "inventory", offer, "inventory")
            copyPresent(price, "location", offer, "location")
            offer.put("deliveryDate", firstDelivery.map { d: JsonObject => firstTruthy(d, ["deliveryDate"], fallback: JsonNull()) } ?? JsonNull())
            offer.put("deliveryTime", firstDelivery.map { d: JsonObject => firstTruthy(d, ["deliveryTime"], fallback: JsonNull()) } ?? JsonNull())
            offer.put("isOriginal", JsonBool(isOriginal))
            offer.put("source", JsonString("shatem"))
            offers.add(offer)
        }
    }
    JsonArray(offers)
}

func firstTruthy(source: JsonObject, keys: Array<String>, fallback!: JsonValue = JsonString("")): JsonValue {
    for (key in keys where jsonTruthy(source.get(key))) {
        return source.get(key).getOrThrow()
    }
    fallback
}

func copyPresent(source: JsonObject, key: String, target: JsonObject, targetKey: String): Unit {
    if (let Some(value) <- source.get(key)) {
        target.put(targetKey, value)
    }
}
