package carmax_server.services

import std.collection.*
import std.convert.*
import std.time.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.integrations.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*
import carmax_server.vendors.*

public const PRODUCT_PATH = "/api/catalog/product"
public const OFFER_ROW_PRODUCT_PATH = "/api/chat/offer-row-product"
const MAX_PRODUCT_PHOTOS = 6
const MAX_GUID_CHARS = 64
const MAX_ROW_NUMBER = 99
const PRODUCT_CACHE_SECONDS = 12 * 60 * 60
const OEM_CHARACTERISTIC = "oem"
let productRequests = FixedWindowLimiter(40, Duration.minute)
let rowRequests = FixedWindowLimiter(60, Duration.minute)
let RELATED_BUCKETS = [("pair", "Парная деталь"), ("kits", "Комплекты"), ("includedInKits", "Входит в комплекты"),
    ("repairKits", "Ремкомплекты"), ("aggregates", "Состав агрегата"), ("includedInAggregates", "Входит в агрегаты")]

func validGuid(guid: String): Bool {
    guid.size >= 1 && guid.size <= MAX_GUID_CHARS &&
        (guid.toRuneArray() |> all { r: Rune => r.isAsciiLetter() || r.isAsciiNumber() || r == r'_' || r == r'-' })
}

func listOf(value: ?JsonValue): ArrayList<JsonValue> {
    match (value) {
        case Some(list: JsonArray) => list.getItems()
        case _ => ArrayList<JsonValue>()
    }
}

func partRef(entry: JsonObject): JsonObject {
    jsonObjectOf([("guid", JsonString(jsonText(entry, "guid").trimAscii())),
        ("brand", JsonString(jsonText(entry, "brandName").trimAscii())),
        ("article", JsonString(jsonText(entry, "partNumber").trimAscii())),
        ("name", JsonString(jsonText(entry, "goodsName").trimAscii()))])
}

public func productFromCard(bundle: JsonObject): JsonObject {
    let card = (bundle.get("card") ?? JsonObject()) as JsonObject ?? JsonObject()
    let mainPart = (card.get("mainPart") ?? JsonObject()) as JsonObject ?? JsonObject()
    let crosses = (bundle.get("crosses") ?? JsonObject()) as JsonObject ?? JsonObject()
    let mainGuid = jsonText(mainPart, "guid").trimAscii()
    let characteristics = JsonArray()
    let oemReferences = ArrayList<String>()
    for (item in jsonObjects(mainPart.get("characteristics"))) {
        let name = jsonText(item, "name").trimAscii()
        let value = jsonText(item, "value").trimAscii()
        if (name == "" || value == "") {
            continue
        }
        if (name.toAsciiLower() == OEM_CHARACTERISTIC) {
            for (line in value.split("\n") |> map { raw: String => raw.trimAscii() } |> collectArray
                where line != "" && !oemReferences.contains(line)) {
                oemReferences.add(line)
            }
        } else {
            characteristics.add(jsonObjectOf([("name", JsonString(name)), ("value", JsonString(value))]))
        }
    }
    let related = JsonArray()
    for ((bucket, title) in RELATED_BUCKETS) {
        let seen = HashSet<String>()
        let parts = JsonArray()
        for (entry in jsonObjects(crosses.get(bucket))) {
            let ref = partRef(entry)
            let guid = jsonText(ref, "guid")
            let key = if (guid != "") { guid } else { lower("${jsonText(ref, "brand")}|${jsonText(ref, "article")}") }
            if (jsonText(ref, "article") == "" || guid == mainGuid && guid != "" || !seen.add(key)) {
                continue
            }
            parts.add(ref)
        }
        if (parts.size() > 0) {
            related.add(jsonObjectOf([("bucket", JsonString(bucket)), ("title", JsonString(title)), ("parts", parts)]))
        }
    }
    let applicability = JsonArray()
    for (make in jsonObjects(bundle.get("carTypes"))) {
        let makeName = jsonText(make, "name").trimAscii()
        if (makeName == "") {
            continue
        }
        let models = JsonArray()
        for (model in jsonObjects(make.get("carModels"))) {
            let engines = listOf(model.get("engines")) |> filterMap { engine: JsonValue => (engine as JsonString).map {
                text: JsonString => text.getValue().trimAscii() } } |> filter { engine: String => engine != "" } |>
                map { engine: String => (JsonString(engine) as JsonValue).getOrThrow() } |> collectArrayList
            models.add(jsonObjectOf([("name", JsonString(jsonText(model, "name").trimAscii())),
                ("from", JsonString(jsonText(model, "beginDate").trimAscii())), ("to", JsonString(jsonText(model, "endDate").trimAscii())),
                ("engines", JsonArray(engines))]))
        }
        applicability.add(jsonObjectOf([("make", JsonString(makeName)), ("models", models)]))
    }
    let imageSources = ArrayList<String>()
    for (image in listOf(mainPart.get("images"))) {
        let url = toSourceResolution((image as JsonString).map { text: JsonString => text.getValue() } ?? "")
        if (url != "" && !imageSources.contains(url)) {
            imageSources.add(url)
        }
    }
    jsonObjectOf([("guid", JsonString(mainGuid)), ("brand", JsonString(jsonText(mainPart, "brandName").trimAscii())),
        ("article", JsonString(jsonText(mainPart, "partNumber").trimAscii())), ("name", JsonString(jsonText(mainPart, "goodsName").trimAscii())),
        ("category", JsonString(jsonText(mainPart, "marketGroupName").trimAscii())), ("unit", JsonString(jsonText(mainPart, "unit").trimAscii())),
        ("isOriginal", JsonBool(jsonTruthy(mainPart.get("isOriginal")) || jsonText(mainPart, "crossType").trimAscii() == "Original")),
        ("crossType", JsonString(jsonText(mainPart, "crossType").trimAscii())), ("characteristics", characteristics),
        ("oemReferences", JsonArray(oemReferences |> map { line: String => (JsonString(line) as JsonValue).getOrThrow() } |>
            collectArrayList)), ("applicability", applicability), ("related", related),
        ("imageSources", JsonArray(imageSources |> map { url: String => (JsonString(url) as JsonValue).getOrThrow() } |>
            collectArrayList))])
}

public class ProductDetails {
    public ProductDetails(let db: Db, let card!: (String) -> JsonObject = { guid: String => rosskoProductCard(db, guid) },
        let fetch!: (String, Array<(String, String)>) -> WebBytes = fetchOfferPhoto) {}

    public func register(router: Router): Unit {
        router.post(PRODUCT_PATH, product)
        router.post(OFFER_ROW_PRODUCT_PATH, rowProduct)
    }

    func limited(limiter: FixedWindowLimiter, request: Request): ?Response {
        limiter.check("ip:${request.ip}").map { retryAfter: Int64 =>
            fail(429, "Too many requests", data: jsonOf([("code", JsonString("rate_limited")),
                ("retry_after_seconds", JsonInt(retryAfter))]))
        }
    }

    func photos(pictures: Array<String>): (JsonArray, String) {
        if (pictures.isEmpty()) {
            return (JsonArray(), "none")
        }
        let offer = VendorOffer()
        offer.pictures = ArrayList<String>(pictures)
        let stored = try {
            OfferPhotos(db, "", fetch: fetch).materialize(offer, limit: MAX_PRODUCT_PHOTOS)
        } catch (_: Exception) {
            Array<String>()
        }
        (JsonArray(stored |> map { path: String => (JsonString(path) as JsonValue).getOrThrow() } |> collectArrayList),
            if (stored.isEmpty()) { "failed" } else { "ok" })
    }

    func rosskoProduct(guid: String, fallbackPictures: Array<String>): JsonObject {
        let key = "rossko-product:${guid}"
        let product = match (readAiCache(db, key)) {
            case Some(cached) => cached
            case None =>
                let fresh = productFromCard(card(guid))
                writeAiCache(db, key, fresh, ttlVariable: "PRODUCT_CACHE_TTL_SECONDS", defaultSeconds: PRODUCT_CACHE_SECONDS)
                fresh
        }
        let sources = listOf(product.get("imageSources")) |> map { url: JsonValue => jsonScalar(Some(url)) } |> collectArray
        let pictures = if (sources.isEmpty()) { fallbackPictures } else { sources }
        let (stored, status) = photos(pictures)
        let shown = JsonObject()
        for ((name, value) in product.getFields() where name != "imageSources") {
            shown.put(name, value)
        }
        shown.put("photos", stored)
        shown.put("photoStatus", JsonString(status))
        jsonObjectOf([("product", shown), ("source", JsonString("rossko"))])
    }

    func snapshotOffer(navId: String, offerIndex: Int64): VendorOffer {
        if (!isNavId(navId) || offerIndex < 0) {
            throw ApiError(400, "Product request failed", data: jsonOf([("code", JsonString("invalid_request"))]))
        }
        let snapshot = loadOfferNav(db, navId) ??
            throw ApiError(404, "Product request failed", data: jsonOf([("code", JsonString("list_expired"))]))
        if (offerIndex >= snapshot.offers.size) {
            throw ApiError(404, "Product request failed", data: jsonOf([("code", JsonString("no_offer"))]))
        }
        snapshot.offers[offerIndex]
    }

    func product(request: Request): Response {
        if (let Some(refused) <- limited(productRequests, request)) {
            return refused
        }
        let body = request.json()
        let showArticles = jsonTruthy(body.get("showArticles"))
        try {
            let guid = jsonText(body, "guid").trimAscii()
            if (guid != "") {
                if (!validGuid(guid)) {
                    throw ApiError(400, "Product request failed", data: jsonOf([("code", JsonString("invalid_guid"))]))
                }
                return ok(withoutArticles(rosskoProduct(guid, []), showArticles))
            }
            let offer = snapshotOffer(jsonText(body, "navId"), Int64.tryParse(jsonScalar(body.get("offerIndex"))) ?? -1)
            let pictures = offerPictureUrls(offer, limit: MAX_PRODUCT_PHOTOS)
            if (offer.source == "rossko" && validGuid(offer.guid)) {
                return ok(withoutArticles(rosskoProduct(offer.guid, pictures), showArticles))
            }
            let (stored, status) = photos(pictures)
            ok(jsonOf([("product", jsonObjectOf([("guid", JsonString("")), ("brand", JsonString(offer.brand)),
                ("article", JsonString(offer.article)), ("name", JsonString(offer.name)), ("category", JsonString("")),
                ("unit", JsonString("")), ("isOriginal", JsonBool(offer.isOriginal)), ("crossType", JsonString("")),
                ("photos", stored), ("photoStatus", JsonString(status)), ("characteristics", JsonArray()),
                ("oemReferences", JsonArray()), ("applicability", JsonArray()), ("related", JsonArray())])),
                ("source", JsonString("other"))]))
        } catch (e: VendorError) {
            println("[ProductDetails] failed code=${e.code}")
            fail(502, "Catalog is unavailable right now", data: jsonOf([("code", JsonString(e.code)),
                ("retryable", JsonBool(e.retryable))]))
        }
    }

    func rowProduct(request: Request): Response {
        if (let Some(refused) <- limited(rowRequests, request)) {
            return refused
        }
        let body = request.json()
        let navId = jsonText(body, "navId")
        let level = jsonText(body, "level")
        let n = Int64.tryParse(jsonScalar(body.get("n"))) ?? 0
        if (!isNavId(navId) || parseOfferNavLevel(level).isNone() || n < 1 || n > MAX_ROW_NUMBER) {
            return fail(400, "Invalid request", data: jsonOf([("code", JsonString("invalid_request"))]))
        }
        let snapshot = loadOfferNav(db, navId) ??
            return fail(404, "List expired", data: jsonOf([("code", JsonString("list_expired"))]))
        let noRow = fail(404, "No such row", data: jsonOf([("code", JsonString("no_row"))]))
        let view = renderOfferNavLevel(snapshot, level) ?? return noRow
        let offers = if (view.kind == "groups") {
            if (n > view.groups.size) {
                return noRow
            }
            view.groups[n - 1].offers.toArray()
        } else {
            if (n > view.offerIndexes.size || view.offerIndexes[n - 1] < 0) {
                return noRow
            }
            [snapshot.offers[view.offerIndexes[n - 1]]]
        }
        let variants = variantsFor(offers, snapshot.offers)
        if (variants.isEmpty()) {
            return noRow
        }
        if (variants.size == 1) {
            ok(jsonOf([("kind", JsonString("product")), ("variant", variants[0])]))
        } else {
            ok(jsonOf([("kind", JsonString("variants")), ("variants", JsonArray(variants |> map { v: JsonObject =>
                (v as JsonValue).getOrThrow() } |> collectArrayList))]))
        }
    }
}

let ARTICLE_SPEC_WORDS = ["артикул", "oem", "оем", "каталожн", "номер детали", "номер производителя", "номер запчасти",
    "part number", "partnumber"]

func looksLikeArticleSpec(name: String): Bool {
    let folded = lower(name)
    ARTICLE_SPEC_WORDS |> any { word: String => folded.contains(word) }
}

public func withoutArticles(payload: JsonObject, showArticles: Bool): JsonObject {
    if (showArticles) {
        return payload
    }
    if (let Some(product: JsonObject) <- payload.get("product")) {
        product.put("characteristics", JsonArray(jsonObjects(product.get("characteristics")) |> filter { item: JsonObject =>
            !looksLikeArticleSpec(jsonText(item, "name")) } |> map { item: JsonObject => (item as JsonValue).getOrThrow() } |>
            collectArrayList))
        product.put("oemReferences", JsonArray())
    }
    payload
}

public func variantsFor(offers: Array<VendorOffer>, snapshotOffers: Array<VendorOffer>): Array<JsonObject> {
    let order = ArrayList<String>()
    let found = HashMap<String, (Int64, VendorOffer, Int64, ArrayList<String>)>()
    for (offer in offers) {
        let offerIndex = ((0..snapshotOffers.size) |> filter { i: Int64 => refEq(snapshotOffers[i], offer) } |> first) ??
            continue
        let key = if (offer.source == "rossko" && offer.guid != "") { offer.guid } else {
            lower("${offer.brand}|${offer.article}")
        }
        let city = (offer.stocks |> first).map { stock: Stock => cityFromStock(stock) } ?? ""
        match (found.get(key)) {
            case Some((index, first, count, cities)) =>
                if (city != "" && !cities.contains(city)) {
                    cities.add(city)
                }
                found[key] = (index, first, count + 1, cities)
            case None =>
                order.add(key)
                found[key] = (offerIndex, offer, 1, ArrayList<String>(if (city == "") { [] } else { [city] }))
        }
    }
    order.toArray() |> map { key: String =>
        let (offerIndex, offer, count, cities) = found[key]
        jsonObjectOf([("offerIndex", JsonInt(offerIndex)), ("brand", JsonString(offer.brand)), ("article", JsonString(offer.article)),
            ("name", JsonString(offer.name)), ("isOriginal", JsonBool(offer.isOriginal)), ("offerCount", JsonInt(count)),
            ("cities", JsonArray(cities |> map { c: String => (JsonString(c) as JsonValue).getOrThrow() } |> collectArrayList))])
    } |> collectArray
}
