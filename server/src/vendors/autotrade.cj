package carmax_server.vendors

import std.collection.*
import stdx.encoding.json.*
import carmax_server.util.*

let AUTOTRADE_ATTEMPT_TIMEOUT = Duration.second * 120
const AUTOTRADE_AUTH_KEY = ":auth_key"
const AUTOTRADE_STRICT = "1"
const AUTOTRADE_CHECK_TRANSIT = "1"
const FIRST_SERVER_ERROR = 500
let AUTOTRADE_COOKIE_DEFAULTS = [("__ddg8_", "5a0zPwNpy82t7lhT"), ("__ddg9_", "123.138.107.3"),
    ("__ddg10_", "1763585193"), ("__ddg1_", "xu64035pkFmwT3b7zaAh"), ("lang", "ru"),
    ("sessid", "nph224ghe9e76pbvnklaa49p07"), ("series", ""), ("logindt", "2025-11-19"), ("referer", "")]

public func autotradeSearch(jar: JsonObject, query: String): JsonObject {
    if (query == "") {
        throw VendorError("missing_query", false)
    }
    let cookies = autotradeCookies(jar)
    let search = autotradeScript("autotrade_json.py", [AUTOTRADE_AUTH_KEY, query].concat(cookies), cookies)
    let items = JsonObject()
    match (search.get("items")) {
        case Some(list: JsonArray) =>
            for (item in jsonObjects(list)) {
                let article = jsonText(item, "article")
                let brand = jsonText(item, "brand_name")
                if (article != "" && brand != "") {
                    let brands = JsonObject()
                    brands.put(brand, JsonInt(1))
                    items.put(article, brands)
                }
            }
        case Some(found) where jsonTruthy(found) => ()
        case _ =>
            let empty = JsonObject()
            empty.put("error", JsonString("No items found in search step"))
            empty.put("raw", search)
            return empty
    }
    if (items.getFields().isEmpty()) {
        let empty = JsonObject()
        empty.put("message", JsonString("No valid items found to check stocks"))
        empty.put("searchResult", search)
        return empty
    }
    autotradeScript("autotrade_stocks.py",
        [AUTOTRADE_AUTH_KEY, items.toString(), AUTOTRADE_STRICT, AUTOTRADE_CHECK_TRANSIT].concat(cookies), cookies)
}

func autotradeCookies(jar: JsonObject): Array<String> {
    let cookies = ArrayList<String>()
    for ((key, fallback) in AUTOTRADE_COOKIE_DEFAULTS) {
        let provided = jsonText(jar, key)
        cookies.add(if (provided != "") { provided } else { fallback })
    }
    cookies.toArray()
}

func autotradeScript(script: String, args: Array<String>, secrets: Array<String>): JsonObject {
    withVendorRetries(isPermanentAutotradeFailure) { =>
        let stdout = runPython(scraper(script), deadline: deadlineIn(AUTOTRADE_ATTEMPT_TIMEOUT), args: args,
            redact: secrets)
        if (stdout == "") {
            throw VendorError("empty_output", true)
        }
        let parsed = try { JsonValue.fromStr(stdout).asObject() } catch (_: Exception) {
            throw VendorError("invalid_json_output", true)
        }
        if (let Some(failed: JsonBool) <- parsed.get("ok")) {
            if (!failed.getValue()) {
                let stage = jsonText(parsed, "stage")
                throw VendorError("autotrade_${if (stage == "") { "request" } else { stage }}_failed", true,
                    payload: parsed)
            }
        }
        parsed
    }
}

func isPermanentAutotradeFailure(error: VendorError): Bool {
    match (error.payload) {
        case payload: JsonObject => match (payload.get("status")) {
            case Some(status: JsonInt) => status.getValue() < FIRST_SERVER_ERROR
            case _ => false
        }
        case _ => false
    }
}
