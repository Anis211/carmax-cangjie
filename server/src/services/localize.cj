package carmax_server.services

import std.collection.*
import std.sync.*
import std.time.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.http.*
import carmax_server.parts.*

let LOCALIZED_PREFIXES = ["/api/account", "/api/chat", "/api/maxi"]
let UNLOCALIZED_PATHS = ["/api/account/profile"]
let ROUND_TRIP_KEYS = HashSet<String>(["reply", "query", "queryText", "rawSearchQuery", "vehicleSearchToken", "nonce",
    "token", "code", "status", "kind", "stage", "id", "key", "value", "vin", "plate", "phone", "email"])
const TRANSLATION_BATCH = 80
const TRANSLATION_SECONDS = 30
const TRANSLATION_MODEL = "google/gemini-3.5-flash-lite"
const TRANSLATION_RULES = "You translate texts from the Carmax auto parts shop and car repair service in Astana into Simplified Chinese " +
    "for its mobile app. Translate each Russian string of the given JSON array. Keep unchanged: people's names, brand and " +
    "model names, part numbers, VIN, licence plates, prices and the ₸ sign, emoji, line breaks and list numbering. " +
    "Use: артикул = 零件号, запчасть = 配件, аналог = 替代件, оригинал = 原厂件, ремонт = 维修, визит = 到店, бокс = 工位, " +
    "мастер = 技师, заказ = 订单, гараж = 车库. Answer with one JSON object mapping each Russian string to its translation."

let translations = HashMap<String, String>()
let translationsLock = Mutex()

public func wantsChinese(request: Request): Bool {
    (request.header("accept-language") ?? "").trimAscii().toAsciiLower().startsWith("zh")
}

public func localizeResponse(request: Request, response: Response): Response {
    let localized = LOCALIZED_PREFIXES |> any { prefix: String => request.path.startsWith(prefix) }
    if (!wantsChinese(request) || response.bytes.isSome() || !localized || UNLOCALIZED_PATHS.contains(request.path)) {
        return response
    }
    Response(response.status, localizedBody(response.body), headers: response.headers)
}

func localizedBody(body: String): String {
    let parsed = try { JsonValue.fromStr(body) } catch (_: Exception) { return body }
    let found = HashSet<String>()
    collectRussian(parsed, "", found)
    if (found.isEmpty()) {
        return body
    }
    translateAll(found.toArray())
    rebuilt(parsed, "").toString()
}

func collectRussian(value: JsonValue, key: String, found: HashSet<String>): Unit {
    match (value) {
        case text: JsonString => if (!ROUND_TRIP_KEYS.contains(key) && hasCyrillic(text.getValue())) {
            found.add(text.getValue())
        }
        case object: JsonObject => for ((name, item) in object.getFields()) {
            collectRussian(item, name, found)
        }
        case list: JsonArray => for (item in list.getItems()) {
            collectRussian(item, key, found)
        }
        case _ => ()
    }
}

func rebuilt(value: JsonValue, key: String): JsonValue {
    match (value) {
        case text: JsonString where !ROUND_TRIP_KEYS.contains(key) =>
            JsonString(synchronized(translationsLock) { translations.get(text.getValue()) } ?? text.getValue())
        case object: JsonObject =>
            let copy = JsonObject()
            for ((name, item) in object.getFields()) {
                copy.put(name, rebuilt(item, name))
            }
            copy
        case list: JsonArray => JsonArray(list.getItems() |> map { item: JsonValue => rebuilt(item, key) } |> collectArray)
        case _ => value
    }
}

func translateAll(texts: Array<String>): Unit {
    let missing = synchronized(translationsLock) { texts |> filter { text: String => !translations.contains(text) } |> collectArray }
    var start = 0
    while (start < missing.size) {
        let batch = missing[start..min(start + TRANSLATION_BATCH, missing.size)]
        start += TRANSLATION_BATCH
        let sources = ArrayList<JsonValue>()
        for (text in batch) {
            sources.add(JsonString(text))
        }
        let request = GenRequest(JsonArray(sources).toString())
        request.systemInstruction = TRANSLATION_RULES
        request.model = TRANSLATION_MODEL
        request.responseMimeType = "application/json"
        request.temperature = 0.1
        request.deadline = MonoTime.now() + Duration.second * TRANSLATION_SECONDS
        request.meta.put("stage", JsonString("translate_reply"))
        let answer = try { extractJson(genaiClient().generate(request).text) } catch (e: Exception) {
            println("[Localize] translation failed: ${e.message}")
            continue
        }
        synchronized(translationsLock) {
            for (text in batch) {
                match (answer.get(text)) {
                    case Some(translated) where translated is JsonString => translations[text] = translated.asString().getValue()
                    case _ => ()
                }
            }
        }
    }
}
