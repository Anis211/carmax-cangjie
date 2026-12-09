package carmax_server.parts

import std.collection.*
import std.convert.*
import std.sort.*
import std.time.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.util.*

public let VENDOR_PRIORITY = ["rossko", "alatrade", "shatem", "autotrade"]
public const MAX_MATCHES = 5
const DEFAULT_CURRENCY = "KZT"
const UNKNOWN_SOURCE = "unknown"
const LAST_MILLISECOND_OF_DAY = 86_399_999

public class Stock {
    public var partPrice: JsonValue = JsonNull()
    public var place = ""
    public var city = ""
    public var location = ""
    public var currency = DEFAULT_CURRENCY
    public var availability: JsonValue = JsonNull()
    public var inventory: JsonValue = JsonNull()
    public var deliveryStart = ""
    public var deliveryEnd = ""
    public var vendorPartPrice: ?Float64 = None
    public var listPartPrice: ?Float64 = None
    public var multiplicity = 1

    public func key(): String {
        "${place.trimAscii().toLower()}|${city.trimAscii().toLower()}|${location.trimAscii().toLower()}|${partPrice.toString()}|${deliveryStart}|${deliveryEnd}"
    }
}

public class VendorOffer {
    public var source = ""
    public var sources = ArrayList<String>()
    public var isOriginal = false
    public var originalId: JsonValue = JsonNull()
    public var article = ""
    public var brand = ""
    public var name = ""
    public var guid = ""
    public var pictures = ArrayList<String>()
    public var stocks = ArrayList<Stock>()
    public var compatibility: JsonValue = JsonNull()
    public var evidence: JsonValue = JsonNull()
    public var cached = false
    public var previouslyShown = false
    public var storedCompatibility: JsonValue = JsonNull()
    public var compatibilityCaution = false
}

public class OriginalPart {
    public OriginalPart(public let name: String, public let brand: String, public let guid: String, public let article: String) {}
}

public class VendorResult {
    VendorResult(public let original: ?OriginalPart, public let analogs: ArrayList<VendorOffer>,
        public let failed!: Bool = false) {}
}

public class MergedOffers {
    public MergedOffers(public let original: ?OriginalPart, public let analogs: ArrayList<VendorOffer>,
        public let stocklessDiscardCount: Int64, public let stocklessDiscardBySource: HashMap<String, Int64>) {}
}

public class RankedOffer {
    public var source = ""
    public var sources = ArrayList<String>()
    public var brand = ""
    public var article = ""
    public var name = ""
    public var guid = ""
    public var price = 0.0
    public var vendorPrice = 0.0
    public var currency = DEFAULT_CURRENCY
    public var availability = 0.0
    public var deliveryStart: ?String = None
    public var deliveryEnd: ?String = None
    public var stock = Stock()
    public var isOriginal = false
    public var compatibility: JsonValue = JsonNull()
    public var evidence: JsonValue = JsonNull()
    public var pictures = ArrayList<String>()
    public var rawOffer = VendorOffer()
    public var cached = false
}

public func mapRosskoOffers(payload: JsonObject, requestedArticle: String): VendorResult {
    let products = collectionValues(payload.get("products"))
    let requested = normalizeArticle(requestedArticle)
    var originalProduct: ?JsonObject = None
    for (product in products where normalizeArticle(jsonScalar(product.get("article"))) == requested) {
        originalProduct = product
        break
    }
    if (originalProduct.isNone() && !products.isEmpty()) {
        originalProduct = products[0]
    }
    let original = originalProduct.map { product: JsonObject =>
        let article = first(product, ["article"])
        OriginalPart(jsonScalar(product.get("name")), jsonScalar(product.get("brand")), jsonScalar(first(product, ["id", "guid"])),
            if (article.isNone()) { requestedArticle } else { jsonScalar(article) })
    }
    let analogs = ArrayList<VendorOffer>()
    for (product in products where !collectionValues(product.get("stocks")).isEmpty()) {
        let isLead = match (originalProduct) {
            case Some(lead) => refEq(lead, product)
            case None => false
        }
        analogs.add(rosskoOffer(product, normalizeArticle(jsonScalar(product.get("article"))) == requested || isLead))
    }
    for (item in collectionValues(payload.get("analogs"))) {
        analogs.add(rosskoOffer(item, normalizeArticle(jsonScalar(item.get("article"))) == requested))
    }
    VendorResult(original, analogs)
}

public func mapAlatradeOffers(payload: JsonValue, requestedArticle: String): VendorResult {
    let requested = normalizeArticle(requestedArticle)
    let rows = match (payload) {
        case object: JsonObject => collectionValues(first(object, ["analogs", "items"]) ?? Some(payload))
        case _ => collectionValues(Some(payload))
    }
    let analogs = ArrayList<VendorOffer>()
    for (item in rows) {
        let offer = VendorOffer()
        offer.source = "alatrade"
        offer.article = jsonScalar(first(item, ["PIN", "article"]))
        offer.isOriginal = normalizeArticle(offer.article) == requested
        offer.originalId = first(item, ["RVALUE", "id"]) ?? JsonNull()
        offer.brand = jsonScalar(first(item, ["BRAND", "brand"]))
        offer.name = jsonScalar(first(item, ["NAME", "name"]))
        offer.guid = jsonScalar(first(item, ["guid"]))
        offer.pictures = pictureList(first(item, ["IMAGES_FULL", "images"]))
        let stock = Stock()
        stock.partPrice = numberOrValue(first(item, ["PRICER1", "price"]))
        stock.place = jsonScalar(first(item, ["SNAME", "place"]))
        stock.city = jsonScalar(first(item, ["CITY", "city"]))
        stock.location = jsonScalar(first(item, ["LOCATION", "location"]))
        stock.currency = jsonScalar(first(item, ["currency"])) |> orDefault(DEFAULT_CURRENCY)
        stock.availability = first(item, ["availability", "quantity"]) ?? JsonNull()
        stock.deliveryStart = jsonScalar(first(item, ["DLVDT", "deliveryDate"]))
        stock.deliveryEnd = stock.deliveryStart
        offer.stocks.add(stock)
        analogs.add(offer)
    }
    VendorResult(None, analogs)
}

public func mapShatemOffers(payload: JsonObject, requestedArticle: String): VendorResult {
    let requested = normalizeArticle(requestedArticle)
    let selected = (payload.get("selected_part") ?? JsonNull()) as JsonObject
    let rows = flattenShatemPrices(payload.get("original_prices"), selected, true)
    rows.add(all: flattenShatemPrices(payload.get("analogs"), selected, false))
    let analogs = ArrayList<VendorOffer>()
    for ((item, info, original) in rows) {
        let offer = VendorOffer()
        offer.source = "shatem"
        offer.article = jsonScalar(item.get("article"))
        offer.isOriginal = original || normalizeArticle(offer.article) == requested
        offer.originalId = first(item, ["guid"]) ?? first(info, ["id"]) ?? JsonNull()
        offer.brand = jsonScalar(first(item, ["brand"]) ?? first(info, ["tradeMarkName"]))
        offer.name = jsonScalar(first(item, ["name"]) ?? first(info, ["description", "descriptionFormatted"]))
        offer.guid = jsonScalar(first(item, ["guid"]) ?? first(info, ["id"]))
        offer.pictures = pictureList(item.get("pictures"))
        let stock = Stock()
        stock.partPrice = numberOrValue(item.get("price"))
        stock.place = jsonScalar(first(item, ["city", "location"]))
        stock.currency = jsonScalar(first(item, ["currency", "currencyCode"])) |> orDefault(DEFAULT_CURRENCY)
        stock.availability = item.get("availability") ?? JsonNull()
        stock.inventory = item.get("inventory") ?? JsonNull()
        stock.location = jsonScalar(item.get("location"))
        let dates = match (item.get("deliveryInfo")) {
            case Some(delivery: JsonObject) => jsonObjects(delivery.get("deliveryDateTimes"))
            case _ => ArrayList<JsonObject>()
        }
        stock.deliveryStart = jsonScalar(first(item, ["deliveryDate"]) ??
            (if (dates.isEmpty()) { None } else { dates[0].get("deliveryDate") }))
        stock.deliveryEnd = jsonScalar(first(item, ["deliveryEndDate"]) ??
            (if (dates.isEmpty()) { None } else { dates[dates.size - 1].get("deliveryDate") }))
        offer.stocks.add(stock)
        analogs.add(offer)
    }
    VendorResult(None, analogs)
}

public func mapAutotradeOffers(payload: JsonValue, requestedArticle: String): VendorResult {
    let requested = normalizeArticle(requestedArticle)
    let container = match (payload) {
        case object: JsonObject =>
            let result = object.get("result")
            let nestedItems = match (result) {
                case Some(found: JsonObject) => found.get("items")
                case _ => None<JsonValue>
            }
            first(object, ["items"]) ?? nestedItems ?? first(object, ["result", "data"]) ?? payload
        case _ => payload
    }
    let analogs = ArrayList<VendorOffer>()
    for ((itemKey, value) in keyedCollection(container)) {
        let item = (value as JsonObject) ?? continue
        let article = first(item, ["article", "Article", "number", "partNumber"]).map { found: JsonValue => jsonScalar(found) } ?? itemKey ?? ""
        let offer = VendorOffer()
        offer.source = "autotrade"
        offer.article = article
        offer.isOriginal = normalizeArticle(article) == requested
        offer.originalId = first(item, ["id", "guid"]) ?? JsonString(article)
        offer.brand = jsonScalar(first(item, ["brand", "brand_name", "Brand"]))
        offer.name = jsonScalar(first(item, ["name", "description"]))
        offer.guid = jsonScalar(first(item, ["id", "guid"]))
        offer.pictures = pictureList(first(item, ["images", "pictures"]))
        for ((stockKey, stockValue) in keyedCollection(first(item, ["stocks", "stock", "warehouses", "offers", "prices"]) ?? JsonNull())) {
            let source = (stockValue as JsonObject) ?? JsonObject()
            let stock = Stock()
            stock.partPrice = numberOrValue(first(source, ["price", "partPrice", "cost"]) ?? item.get("price"))
            stock.place = first(source, ["name", "place", "city", "warehouse"]).map { found: JsonValue => jsonScalar(found) } ?? stockKey ?? ""
            stock.currency = jsonScalar(first(source, ["currency"]) ?? item.get("currency")) |> orDefault(DEFAULT_CURRENCY)
            stock.availability = first(source, ["availability", "quantity", "count", "stock"]) ?? JsonNull()
            let delivery = (source.get("delivery") ?? JsonNull()) as JsonObject
            stock.deliveryStart = jsonScalar(delivery?.get("start") ?? first(source, ["deliveryDate", "delivery", "date"]))
            stock.deliveryEnd = jsonScalar(delivery?.get("end") ?? first(source, ["deliveryEnd", "deliveryDate", "delivery", "date"]))
            offer.stocks.add(stock)
        }
        analogs.add(offer)
    }
    VendorResult(None, analogs)
}

public func mergeOfferResults(results: Array<VendorResult>): MergedOffers {
    let merged = HashMap<String, VendorOffer>()
    let order = ArrayList<String>()
    var original: ?OriginalPart = None
    let discarded = HashMap<String, Int64>()
    for (result in results) {
        if (original.isNone()) {
            original = result.original
        }
        for (item in result.analogs) {
            if (!hasAvailableStock(item)) {
                let source = if (item.source.trimAscii() == "") { UNKNOWN_SOURCE } else { item.source.trimAscii().toLower() }
                discarded[source] = (discarded.get(source) ?? 0) + 1
                continue
            }
            let key = if (item.article != "") {
                "${item.article.trimAscii().toLower()}|${item.brand.trimAscii().toLower()}"
            } else {
                "${item.name.trimAscii().toLower()}|${item.brand.trimAscii().toLower()}"
            }
            match (merged.get(key)) {
                case None =>
                    let copy = copyOffer(item)
                    copy.sources = ArrayList<String>([item.source])
                    merged[key] = copy
                    order.add(key)
                case Some(previous) =>
                    previous.isOriginal = previous.isOriginal || item.isOriginal
                    previous.cached = previous.cached || item.cached
                    absorb(previous, item)
                    if (!previous.sources.contains(item.source)) {
                        previous.sources.add(item.source)
                    }
            }
        }
    }
    var total = 0
    for ((_, count) in discarded) {
        total += count
    }
    let offers = ArrayList<VendorOffer>()
    for (key in order) {
        offers.add(merged[key])
    }
    MergedOffers(original, sortOffersByAvailability(offers), total, discarded)
}

public const OFFER_PAGE_SIZE = 7
const RESERVED_FOR_FRESH = 3

public func mergedOfferKey(offer: VendorOffer): String {
    let article = normalizeArticle(offer.article)
    let brand = cleanText(offer.brand).toLower()
    if (article != "" && brand != "") {
        "a:${article}|${brand}"
    } else if (article != "") {
        "a:${article}"
    } else if (brand != "") {
        "bn:${brand}|${cleanText(offer.name).toLower()}"
    } else {
        "n:${cleanText(offer.name).toLower()}"
    }
}

public func unionMergedOffers(lists: Array<Iterable<VendorOffer>>): ArrayList<VendorOffer> {
    let merged = HashMap<String, VendorOffer>()
    let order = ArrayList<String>()
    for (list in lists) {
        for (offer in list) {
            let key = mergedOfferKey(offer)
            match (merged.get(key)) {
                case None =>
                    merged[key] = copyOffer(offer)
                    order.add(key)
                case Some(previous) =>
                    if (previous.article == "") { previous.article = offer.article }
                    if (previous.brand == "") { previous.brand = offer.brand }
                    if (previous.guid == "") { previous.guid = offer.guid }
                    if (previous.name == "") { previous.name = offer.name }
                    previous.isOriginal = previous.isOriginal || offer.isOriginal
                    previous.cached = previous.cached || offer.cached
                    absorb(previous, offer)
                    for (source in offer.sources where !previous.sources.contains(source)) {
                        previous.sources.add(source)
                    }
            }
        }
    }
    sortOffersByAvailability(ArrayList<VendorOffer>(order |> map { key: String => merged[key] } |> collectArray))
}

public func unionProgressiveOffers(prior: Array<VendorOffer>, fresh: Array<VendorOffer>, pageSize!: Int64 = OFFER_PAGE_SIZE):
    ArrayList<VendorOffer> {
    let page = max(1, pageSize)
    let alreadyRead = HashSet<String>(prior |> map { offer: VendorOffer => mergedOfferKey(offer) } |> collectArray)
    let unseen = ArrayList<VendorOffer>()
    let read = ArrayList<VendorOffer>()
    for (offer in unionMergedOffers([prior, fresh])) {
        offer.previouslyShown = alreadyRead.contains(mergedOfferKey(offer))
        if (offer.previouslyShown) { read.add(offer) } else { unseen.add(offer) }
    }
    if (unseen.isEmpty()) {
        return read
    }
    let lead = max(0, page - min(unseen.size, min(RESERVED_FOR_FRESH, page)))
    let ordered = ArrayList<VendorOffer>(read.toArray()[..min(lead, read.size)])
    ordered.add(all: unseen)
    ordered.add(all: read.toArray()[min(lead, read.size)..])
    ordered
}

public func sortOffersByAvailability(offers: ArrayList<VendorOffer>, now!: DateTime = DateTime.now()): ArrayList<VendorOffer> {
    let todayEnd = DateTime.of(year: now.year, month: now.month, dayOfMonth: now.dayOfMonth, timeZone: now.zone)
        .toUnixTimeStamp().toMilliseconds() + LAST_MILLISECOND_OF_DAY
    let keyed = offers.toArray() |> map { offer: VendorOffer =>
        var start = Int64.Max
        for (stock in offer.stocks) {
            start = min(start, timestamp(stock.deliveryStart))
        }
        let firstSource = if (offer.sources.isEmpty()) { offer.source } else { offer.sources[0] }
        let rank = VENDOR_PRIORITY.indexOf(firstSource) ?? 99
        (if (start <= todayEnd) { 0 } else { 1 }, rank, start, offer)
    } |> collectArray
    sort(keyed, by: { a: (Int64, Int64, Int64, VendorOffer), b: (Int64, Int64, Int64, VendorOffer) =>
        if (a[0] != b[0]) { a[0].compare(b[0]) } else if (a[1] != b[1]) { a[1].compare(b[1]) } else { a[2].compare(b[2]) }
    }, stable: true)
    ArrayList<VendorOffer>(keyed |> map { entry: (Int64, Int64, Int64, VendorOffer) => entry[3] } |> collectArray)
}

public func hasAvailableStock(offer: VendorOffer): Bool {
    for (stock in offer.stocks) {
        if (saysSomething(stock.partPrice) || saysSomething(stock.availability) || saysSomething(stock.inventory) ||
            stock.place != "" || stock.deliveryStart != "") {
            return true
        }
    }
    false
}

public func rankSessionAnalogOffers(offers: Iterable<VendorOffer>, limit!: Int64 = MAX_MATCHES): ArrayList<RankedOffer> {
    let unique = HashMap<String, RankedOffer>()
    let order = ArrayList<String>()
    for (raw in offers) {
        let identity = offerIdentity(raw) ?? continue
        let ranked = toRankedOffer(raw) ?? continue
        match (unique.get(identity)) {
            case None =>
                unique[identity] = ranked
                order.add(identity)
            case Some(previous) =>
                let preferred = if (compareRanked(previous, ranked) <= 0) { previous } else { ranked }
                let sources = HashSet<String>(previous.sources)
                sources.add(all: ranked.sources)
                preferred.sources = sortedStrings(sources)
                unique[identity] = preferred
        }
    }
    let ranked = order.toArray() |> map { identity: String => unique[identity] } |> collectArray
    sort(ranked, by: { a: RankedOffer, b: RankedOffer =>
        let byVerdict = verdictRank(a).compare(verdictRank(b))
        if (byVerdict != Ordering.EQ) { byVerdict } else { orderingOf(compareRanked(a, b)) }
    }, stable: true)
    ArrayList<RankedOffer>(ranked[..min(limit, ranked.size)])
}

public func cleanText(value: String): String {
    let kept = StringBuilder()
    var pendingSpace = false
    for (r in value.toRuneArray()) {
        if (r.isWhiteSpace()) {
            pendingSpace = true
        } else {
            if (pendingSpace && kept.size > 0) {
                kept.append(r' ')
            }
            pendingSpace = false
            kept.append(r)
        }
    }
    kept.toString()
}

public func numeric(value: JsonValue): Float64 {
    match (value) {
        case number: JsonInt => Float64(number.getValue())
        case number: JsonFloat => number.getValue()
        case _ => parseLooseNumber(jsonScalar(Some(value))) ?? Float64.NaN
    }
}

func parseLooseNumber(raw: String): ?Float64 {
    let compact = StringBuilder()
    for (r in raw.toRuneArray() where !r.isWhiteSpace()) {
        compact.append(r)
    }
    let text = compact.toString().replace(",", ".")
    if (text == "") {
        return 0.0
    }
    Float64.tryParse(text).flatMap { parsed: Float64 => if (parsed.isNaN() || parsed.isInf()) { None } else { parsed } }
}

func numberOrValue(value: ?JsonValue): JsonValue {
    let raw = value ?? JsonNull()
    match (raw) {
        case _: JsonInt | _: JsonFloat => raw
        case _ => match (parseLooseNumber(match (raw) { case _: JsonNull => ""; case _ => jsonScalar(Some(raw)) })) {
            case Some(parsed) => JsonFloat(parsed)
            case None => raw
        }
    }
}

func saysSomething(value: JsonValue): Bool {
    match (value) {
        case _: JsonNull => false
        case number: JsonInt => number.getValue() > 0
        case number: JsonFloat => number.getValue() > 0.0
        case _ =>
            let text = match (value) {
                case found: JsonString => found.getValue().trimAscii()
                case found: JsonBool => found.getValue().toString()
                case _ => "[object]"
            }
            text != "" && !isZeroText(text)
    }
}

func isZeroText(text: String): Bool {
    var seenDigit = false
    var seenSeparator = false
    var digitsAfterSeparator = false
    for (r in text.toRuneArray()) {
        if (r == r'0') {
            if (seenSeparator) { digitsAfterSeparator = true } else { seenDigit = true }
        } else if ((r == r'.' || r == r',') && seenDigit && !seenSeparator) {
            seenSeparator = true
        } else {
            return false
        }
    }
    seenDigit && (!seenSeparator || digitsAfterSeparator)
}

public func timestamp(value: String): Int64 {
    let text = value.trimAscii()
    if (text == "") {
        return Int64.Max
    }
    try {
        return DateTime.parse(text).toUnixTimeStamp().toMilliseconds()
    } catch (_: Exception) {}
    try {
        return DateTime.parse(text, "yyyy-MM-dd'T'HH:mm:ss").toUnixTimeStamp().toMilliseconds()
    } catch (_: Exception) {}
    try {
        let date = DateTime.parse(text, "yyyy-MM-dd")
        return DateTime.of(year: date.year, month: date.month, dayOfMonth: date.dayOfMonth, timeZone: TimeZone.UTC)
            .toUnixTimeStamp().toMilliseconds()
    } catch (_: Exception) {}
    Int64.Max
}

func first(object: ?JsonObject, keys: Array<String>): ?JsonValue {
    let source = object ?? return None
    for (key in keys) {
        match (source.get(key)) {
            case Some(_: JsonNull) | None => ()
            case Some(found) => return found
        }
    }
    None
}

func orDefault(fallback: String): (String) -> String {
    { value: String => if (value == "") { fallback } else { value } }
}

func collectionValues(value: ?JsonValue): ArrayList<JsonObject> {
    let found = ArrayList<JsonObject>()
    for ((_, item) in keyedCollection(value ?? JsonNull())) {
        if (let Some(entry) <- (item as JsonObject)) {
            found.add(entry)
        }
    }
    found
}

func keyedCollection(value: JsonValue): ArrayList<(?String, JsonValue)> {
    let entries = ArrayList<(?String, JsonValue)>()
    match (value) {
        case list: JsonArray =>
            for (item in list.getItems()) {
                entries.add((None, item))
            }
        case object: JsonObject =>
            for ((key, item) in object.getFields()) {
                entries.add((key, item))
            }
        case _ => ()
    }
    entries
}

func pictureList(value: ?JsonValue): ArrayList<String> {
    let pictures = ArrayList<String>()
    for ((_, item) in keyedCollection(value ?? JsonNull())) {
        let text = jsonScalar(Some(item))
        if (text != "") {
            pictures.add(text)
        }
    }
    pictures
}

func rosskoOffer(item: JsonObject, original: Bool): VendorOffer {
    let offer = VendorOffer()
    offer.source = "rossko"
    offer.isOriginal = original
    offer.originalId = first(item, ["original_id", "id"]) ?? JsonNull()
    offer.article = jsonScalar(item.get("article"))
    offer.brand = jsonScalar(item.get("brand"))
    offer.name = jsonScalar(item.get("name"))
    offer.guid = jsonScalar(first(item, ["guid", "id"]))
    offer.pictures = pictureList(item.get("pictures"))
    for (raw in collectionValues(item.get("stocks"))) {
        let stock = Stock()
        stock.partPrice = numberOrValue(first(raw, ["basePrice", "price"]))
        stock.place = jsonScalar(first(raw, ["name", "place", "description"]))
        stock.currency = jsonScalar(first(raw, ["currency", "currencyCode"])) |> orDefault(DEFAULT_CURRENCY)
        stock.availability = first(raw, ["availability", "quantity", "count"]) ?? JsonNull()
        let timing = (raw.get("tariffDeliveryTimingWithTimezone") ?? JsonNull()) as JsonObject
        let delivery = (raw.get("delivery") ?? JsonNull()) as JsonObject
        stock.deliveryStart = jsonScalar(first(timing, ["start"]) ?? first(delivery, ["start"]) ?? first(raw, ["deliveryStart", "delivery"]))
        stock.deliveryEnd = jsonScalar(first(timing, ["end"]) ?? first(delivery, ["end"]) ?? first(raw, ["deliveryEnd", "delivery"]))
        offer.stocks.add(stock)
    }
    offer
}

func flattenShatemPrices(rows: ?JsonValue, selected: ?JsonObject, original: Bool): ArrayList<(JsonObject, ?JsonObject, Bool)> {
    let flat = ArrayList<(JsonObject, ?JsonObject, Bool)>()
    for (row in collectionValues(rows)) {
        let info = match (row.get("partInfo")) {
            case Some(found: JsonObject) => Some(found)
            case _ => selected
        }
        var prices = collectionValues(row.get("prices"))
        if (prices.isEmpty() && (first(row, ["price"]).isSome() || jsonTruthy(row.get("deliveryDate")))) {
            prices = ArrayList<JsonObject>([row])
        }
        for (price in prices) {
            let item = jsonCopy(price)
            item.put("article", first(row, ["article"]) ?? first(info, ["article", "itemNumber"]) ?? first(selected, ["article"]) ?? JsonNull())
            item.put("brand", first(row, ["brand"]) ?? first(info, ["tradeMarkName", "tradeMark"]) ?? first(selected, ["tradeMark"]) ?? JsonNull())
            item.put("name", first(row, ["name"]) ?? first(info, ["description", "descriptionFormatted"]) ?? JsonString(""))
            item.put("guid", first(row, ["guid"]) ?? first(info, ["id"]) ?? first(selected, ["partId"]) ?? JsonNull())
            flat.add((item, info, original))
        }
    }
    flat
}

public func copyOffer(source: VendorOffer): VendorOffer {
    let copy = VendorOffer()
    copy.source = source.source
    copy.sources = ArrayList<String>(source.sources)
    copy.isOriginal = source.isOriginal
    copy.originalId = source.originalId
    copy.article = source.article
    copy.brand = source.brand
    copy.name = source.name
    copy.guid = source.guid
    copy.pictures = ArrayList<String>(source.pictures)
    copy.stocks = ArrayList<Stock>(source.stocks)
    copy.compatibility = source.compatibility
    copy.evidence = source.evidence
    copy.cached = source.cached
    copy.previouslyShown = source.previouslyShown
    copy.storedCompatibility = source.storedCompatibility
    copy
}

public func absorb(target: VendorOffer, other: VendorOffer): Unit {
    for (picture in other.pictures where !target.pictures.contains(picture)) {
        target.pictures.add(picture)
    }
    let seen = HashSet<String>(target.stocks |> map { stock: Stock => stock.key() } |> collectArray)
    for (stock in other.stocks where !seen.contains(stock.key())) {
        seen.add(stock.key())
        target.stocks.add(stock)
    }
}

func stockAvailability(stock: Stock): Float64 {
    let inventoryQuantity = match (stock.inventory) {
        case inventory: JsonObject => first(inventory, ["quantity"])
        case _ => None<JsonValue>
    }
    let raw = if (present(stock.availability).isSome()) {
        present(stock.availability)
    } else if (inventoryQuantity.isSome()) {
        inventoryQuantity
    } else {
        present(stock.inventory)
    }
    match (raw) {
        case None => 1.0
        case Some(found: JsonString) where found.getValue() == "" => 1.0
        case Some(found: JsonBool) => if (found.getValue()) { 1.0 } else { 0.0 }
        case Some(found) =>
            let value = numeric(found)
            if (value.isNaN()) { 0.0 } else { max(0.0, value) }
    }
}

func present(value: JsonValue): ?JsonValue {
    match (value) {
        case _: JsonNull => None
        case _ => value
    }
}

func toRankedOffer(offer: VendorOffer): ?RankedOffer {
    let stocks = offer.stocks.toArray() |> filter { stock: Stock =>
        let price = numeric(stock.partPrice)
        !price.isNaN() && price > 0.0 && stockAvailability(stock) > 0.0
    } |> collectArray
    if (stocks.isEmpty()) {
        return None
    }
    sort(stocks, by: { a: Stock, b: Stock =>
        let byAvailability = stockAvailability(b).compare(stockAvailability(a))
        if (byAvailability != Ordering.EQ) { return byAvailability }
        let byPrice = numeric(a.partPrice).compare(numeric(b.partPrice))
        if (byPrice != Ordering.EQ) { return byPrice }
        let byDelivery = timestamp(cleanText(a.deliveryStart)).compare(timestamp(cleanText(b.deliveryStart)))
        if (byDelivery != Ordering.EQ) { return byDelivery }
        cleanText(a.place).compare(cleanText(b.place))
    }, stable: true)
    let best = stocks[0]
    let brand = cleanText(offer.brand)
    let article = cleanText(offer.article)
    if (brand == "" || article == "") {
        return None
    }
    let ranked = RankedOffer()
    ranked.source = cleanText(offer.source) |> orDefault(UNKNOWN_SOURCE)
    let sources = HashSet<String>()
    for (source in offer.sources.toArray().concat([offer.source]) where cleanText(source) != "") {
        sources.add(cleanText(source))
    }
    ranked.sources = sortedStrings(sources)
    ranked.brand = brand
    ranked.article = article
    ranked.name = cleanText(offer.name) |> orDefault("${brand} ${article}")
    ranked.guid = cleanText(offer.guid)
    ranked.vendorPrice = numeric(best.partPrice)
    ranked.price = applyRetailMargin(ranked.vendorPrice)
    ranked.currency = cleanText(best.currency) |> orDefault(DEFAULT_CURRENCY)
    ranked.availability = stockAvailability(best)
    let start = cleanText(best.deliveryStart)
    let end = cleanText(best.deliveryEnd)
    ranked.deliveryStart = if (start == "") { None } else { start }
    ranked.deliveryEnd = if (end == "") { None } else { end }
    ranked.stock = best
    ranked.isOriginal = offer.isOriginal
    ranked.compatibility = offer.compatibility
    ranked.evidence = offer.evidence
    ranked.pictures = ArrayList<String>(offer.pictures.toArray() |> map { picture: String => cleanText(picture) } |> filter { picture: String => picture != "" } |> collectArray)
    ranked.rawOffer = offer
    ranked.cached = offer.cached
    ranked
}

func offerIdentity(offer: VendorOffer): ?String {
    let brand = cleanText(offer.brand).toLower()
    let article = normalizeArticle(offer.article)
    if (brand == "" || article == "") { None } else { "${brand}|${article}" }
}

func compareRanked(a: RankedOffer, b: RankedOffer): Int64 {
    let steps = [b.availability.compare(a.availability), a.vendorPrice.compare(b.vendorPrice),
        timestamp(a.deliveryStart ?? "").compare(timestamp(b.deliveryStart ?? "")),
        a.brand.toLower().compare(b.brand.toLower()), normalizeArticle(a.article).compare(normalizeArticle(b.article))]
    for (step in steps where step != Ordering.EQ) {
        return if (step == Ordering.LT) { -1 } else { 1 }
    }
    0
}

func orderingOf(value: Int64): Ordering {
    if (value < 0) { Ordering.LT } else if (value > 0) { Ordering.GT } else { Ordering.EQ }
}

func verdictRank(offer: RankedOffer): Int64 {
    let status = match (offer.compatibility) {
        case compatibility: JsonObject => jsonText(compatibility, "status")
        case _ => ""
    }
    match (status) {
        case "original" => 0
        case "verified" => 1
        case "rejected" => 3
        case _ => 2
    }
}

func sortedStrings(values: HashSet<String>): ArrayList<String> {
    let list = values.toArray()
    sort(list)
    ArrayList<String>(list)
}
