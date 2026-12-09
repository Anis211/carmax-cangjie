package carmax_server.services

import std.collection.*
import std.convert.*
import stdx.encoding.json.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*
import carmax_server.vendors.*

const PRODUCT_OFFERS_CACHE_SECONDS = 5 * 60

public class ProductOffers {
    public ProductOffers(public let product: JsonObject, public let offers: Array<VendorOffer>) {}
}

func rosskoStock(entry: JsonObject): Stock {
    let stock = Stock()
    stock.partPrice = entry.get("basePrice") ?? JsonNull()
    stock.place = jsonText(entry, "name").trimAscii()
    stock.inventory = match (entry.get("inventory")) {
        case Some(count: JsonInt) => count
        case Some(count: JsonFloat) => count
        case _ => JsonNull()
    }
    stock.multiplicity = match (Int64.tryParse(jsonScalar(entry.get("shipmentMultiplicity")))) {
        case Some(step) where step > 1 => step
        case _ => 1
    }
    let timing = (entry.get("tariffDeliveryTimingWithTimezone") ?? JsonObject()) as JsonObject ?? JsonObject()
    stock.deliveryStart = jsonText(timing, "start").trimAscii()
    stock.deliveryEnd = jsonText(timing, "end").trimAscii()
    stock
}

func cardOffer(entry: JsonObject, isOriginal: Bool): VendorOffer {
    let offer = VendorOffer()
    offer.source = "rossko"
    offer.sources = ArrayList<String>(["rossko"])
    offer.guid = jsonText(entry, "guid").trimAscii()
    offer.brand = jsonText(entry, "brandName").trimAscii()
    offer.article = jsonText(entry, "partNumber").trimAscii()
    offer.name = jsonText(entry, "goodsName").trimAscii()
    offer.isOriginal = isOriginal
    offer.stocks = ArrayList<Stock>(jsonObjects(entry.get("stocks")) |> map { stock: JsonObject => rosskoStock(stock) } |> collectArray)
    offer
}

func originalEntry(entry: JsonObject): Bool {
    jsonTruthy(entry.get("isOriginal")) || jsonText(entry, "crossType").trimAscii() == "Original"
}

public func offerKeyOf(offer: VendorOffer): String {
    if (offer.guid != "") { offer.guid } else { lower("${offer.brand}|${offer.article}") }
}

public func offersFromCard(bundle: JsonObject): Array<VendorOffer> {
    let card = (bundle.get("card") ?? JsonObject()) as JsonObject ?? JsonObject()
    let mainPart = (card.get("mainPart") ?? JsonObject()) as JsonObject ?? JsonObject()
    let crosses = (bundle.get("crosses") ?? JsonObject()) as JsonObject ?? JsonObject()
    let offers = ArrayList<VendorOffer>()
    let seen = HashSet<String>()
    let push = { offer: VendorOffer =>
        if (offer.article != "" && seen.add(offerKeyOf(offer))) {
            offers.add(offer)
        }
    }
    push(cardOffer(mainPart, originalEntry(mainPart)))
    for (entry in jsonObjects(crosses.get("originals"))) {
        push(cardOffer(entry, true))
    }
    for (bucket in ["allCrosses", "crosses"]) {
        for (entry in jsonObjects(crosses.get(bucket))) {
            push(cardOffer(entry, originalEntry(entry)))
        }
    }
    offers.toArray()
}

public func loadProductOffers(db: Db, guid: String, card!: (String) -> JsonObject = { id: String => rosskoProductCard(db, id) }):
    ProductOffers {
    let key = "rossko-offers:${guid}"
    if (let Some(hit) <- readAiCache(db, key)) {
        return ProductOffers((hit.get("product") ?? JsonObject()) as JsonObject ?? JsonObject(),
            jsonObjects(hit.get("offers")).toArray() |> map { item: JsonObject => vendorOfferFromJson(item) } |> collectArray)
    }
    let bundle = card(guid)
    let product = productFromCard(bundle)
    let offers = offersFromCard(bundle)
    writeAiCache(db, key, jsonObjectOf([("product", product), ("offers", JsonArray(offers |> map { offer: VendorOffer =>
        (vendorOfferJson(offer) as JsonValue).getOrThrow() } |> collectArrayList))]), defaultSeconds: PRODUCT_OFFERS_CACHE_SECONDS)
    ProductOffers(product, offers)
}

public class OfferRow {
    OfferRow(public let offer: VendorOffer, public let json: JsonObject) {}
}

public func customerOffers(offers: Array<VendorOffer>, loyaltyPercent: Float64): (Array<OfferRow>, Bool) {
    let view = buildClientOfferView(offers, loyaltyPercent)
    let rows = (0..view.offers.size) |> map { index: Int64 =>
        let offer = view.offers[index]
        let stocks = JsonArray()
        for (stockIndex in 0..offer.stocks.size) {
            let stock = offer.stocks[stockIndex]
            let price = numeric(stock.partPrice)
            if (price.isNaN() || price <= 0.0) {
                continue
            }
            let inventory = if (stock.inventory is JsonNull) { Float64.NaN } else { numeric(stock.inventory) }
            stocks.add(jsonObjectOf([("key", JsonString(stockIndex.toString())), ("city", JsonString(cityFromStock(stock))),
                ("delivery", JsonString(describeAvailability(stock.deliveryStart) ?? "")), ("deliveryAt", JsonString(stock.deliveryStart)),
                ("inventory", if (inventory.isNaN()) { JsonNull() } else { JsonInt(Int64(inventory)) }),
                ("multiplicity", JsonInt(stock.multiplicity)), ("price", JsonFloat(price)),
                ("listPrice", match (stock.listPartPrice) {
                    case Some(list) where list > price => JsonFloat(list)
                    case _ => JsonNull()
                })]))
        }
        OfferRow(offer, jsonObjectOf([("key", JsonString(offerKeyOf(offer))), ("guid", JsonString(offer.guid)),
            ("brand", JsonString(offer.brand)), ("article", JsonString(offer.article)), ("name", JsonString(offer.name)),
            ("isOriginal", JsonBool(offer.isOriginal)), ("inPreferredCity", JsonBool(index < view.preferredCount)), ("stocks", stocks)]))
    } |> collectArray
    (rows, view.locationMatched)
}
