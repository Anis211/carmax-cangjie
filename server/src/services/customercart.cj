package carmax_server.services

import std.collection.*
import std.convert.*
import std.math.*
import stdx.crypto.crypto.*
import stdx.encoding.json.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

const LINE_KEY_CHARS = 40
const MAX_VEHICLE_LABEL = 80
const MAX_STOCK_PLACE = 200
const PRICE_TOLERANCE = 0.005
let CART_DELIVERY_NOTICE = "Стоимость доставки в сумму не входит — её уточнят при оформлении."

public class CartError <: Exception {
    public CartError(public let code: String, public let status!: UInt16 = 409) {
        super(code)
    }
}

public func accountChatRow(db: Db, userId: Int64): Int64 {
    Int64.parse(jsonScalar(db.json("insert into chats (source, external_id) values ('website', $1) on conflict (source, external_id) " +
        "do update set updated_at = now() returning to_jsonb(id::text)::text", [(ACCOUNT_CHAT_ID_OFFSET + userId).toString()])))
}

public func orderableQuantity(wanted: Int64, multiplicity: Int64, inventory: ?Int64): Int64 {
    let step = max(1, multiplicity)
    let rounded = (wanted + step - 1) / step * step
    if (wanted < 1 || rounded > MAX_LINE_QUANTITY) {
        throw CartError("invalid_quantity", status: 400)
    }
    if (let Some(stock) <- inventory) {
        if (stock > 0 && rounded > stock) {
            throw CartError("not_enough_stock")
        }
    }
    rounded
}

public func availabilityOf(inventory: ?Int64): JsonObject {
    match (inventory) {
        case Some(count) where count > 0 => jsonObjectOf([("kind", JsonString("in_stock")), ("inventory", JsonInt(count))])
        case Some(_) => jsonObjectOf([("kind", JsonString("none")), ("inventory", JsonInt(0))])
        case None => jsonObjectOf([("kind", JsonString("unknown")), ("inventory", JsonNull())])
    }
}

public func vehicleKey(vehicle: ?JsonObject): String {
    match (vehicle) {
        case Some(found) where jsonText(found, "kind") == "garage" && jsonScalar(found.get("carId")) != "" =>
            "garage:${jsonScalar(found.get("carId"))}"
        case Some(found) where jsonText(found, "kind") == "vin" && jsonText(found, "vin") != "" => "vin:${jsonText(found, "vin")}"
        case _ => "none"
    }
}

public func lineKeyFor(productGuid: String, offerKey: String, stockPlace: String, stockKey: String, vehicle: ?JsonObject): String {
    let place = if (stockPlace == "") { "#${stockKey}" } else { stockPlace }
    sha256(String.join([productGuid, offerKey, place, vehicleKey(vehicle)], delimiter: "\u{1}"))[..LINE_KEY_CHARS]
}

public func resolveCartVehicle(vin: String, label: String, garage: Array<JsonObject>): JsonObject {
    let valid = normalizeVin(vin) ?? return jsonObjectOf([("kind", JsonString("none")), ("label", JsonString("Без автомобиля"))])
    if (let Some(car) <- (garage |> filter { car: JsonObject => normalizeVin(jsonText(car, "vin")) == Some(valid) } |> first)) {
        let named = String.join([jsonText(car, "make"), jsonText(car, "model"), jsonScalar(car.get("year"))] |>
            filter { part: String => part != "" } |> collectArray, delimiter: " ")
        return jsonObjectOf([("kind", JsonString("garage")), ("carId", car.get("id") ?? JsonNull()),
            ("label", JsonString(if (named == "") { "Автомобиль из гаража" } else { named })), ("vin", JsonString(valid))])
    }
    let shown = clipRunes(collapseSpaces(label).trimAscii(), MAX_VEHICLE_LABEL)
    jsonObjectOf([("kind", JsonString("vin")), ("label", JsonString(if (shown == "") { "VIN …${valid[valid.size - 6..]}" } else { shown })),
        ("vin", JsonString(valid))])
}

func cartNumber(value: ?JsonValue): Float64 {
    let parsed = numeric(value ?? JsonNull())
    if (parsed.isNaN()) { 0.0 } else { parsed }
}

func optionalCount(value: ?JsonValue): ?Int64 {
    Int64.tryParse(jsonScalar(value))
}

public func projectCartItem(row: JsonObject): JsonObject {
    let quantity = max(1, optionalCount(row.get("order_quantity")) ?? 1)
    let unitPrice = cartNumber(row.get("part_price"))
    let listPrice = numeric(row.get("list_price") ?? JsonNull())
    let vehicle = row.get("vehicle").flatMap { value: JsonValue => value as JsonObject }
    let deliveryAt = jsonText(row, "delivery_at")
    let image = jsonText(row, "image_url")
    jsonObjectOf([("id", row.get("id") ?? JsonNull()), ("name", JsonString(if (jsonText(row, "part_name") == "") { "Запчасть" } else {
        jsonText(row, "part_name") })), ("brand", JsonString(jsonText(row, "brand"))),
        ("imageUrl", if (image.startsWith("/api/images/")) { JsonString(image) } else { JsonNull() }),
        ("vehicle", jsonObjectOf([("key", JsonString(vehicleKey(vehicle))),
            ("kind", JsonString(vehicle.map { v: JsonObject => jsonText(v, "kind") } ?? "none")),
            ("label", vehicle.map { v: JsonObject => v.get("label") ?? JsonNull() } ?? JsonNull())])),
        ("city", JsonString(cityFromPlace(if (jsonText(row, "stock_place") != "") { jsonText(row, "stock_place") } else {
            jsonText(row, "delivery_label") }))), ("deliveryAt", if (deliveryAt == "") { JsonNull() } else { JsonString(deliveryAt) }),
        ("delivery", match (describeAvailability(deliveryAt)) {
            case Some(text) where deliveryAt != "" => JsonString(text)
            case _ => JsonNull()
        }), ("availability", availabilityOf(optionalCount(row.get("inventory")))),
        ("multiplicity", JsonInt(max(1, optionalCount(row.get("multiplicity")) ?? 1))), ("unitPrice", JsonFloat(unitPrice)),
        ("listPrice", if (!listPrice.isNaN() && listPrice > unitPrice) { JsonFloat(listPrice) } else { JsonNull() }),
        ("quantity", JsonInt(quantity)), ("lineTotal", JsonFloat(unitPrice * Float64(quantity))),
        ("exact", JsonBool(jsonText(row, "line_key") != ""))])
}

public func projectCart(cart: ?JsonObject, rows: ArrayList<JsonObject>): JsonObject {
    let items = rows |> map { row: JsonObject => projectCartItem(row) } |> collectArray
    let groups = ArrayList<JsonObject>()
    for (item in items) {
        let vehicle = (item.get("vehicle") ?? JsonObject()) as JsonObject ?? JsonObject()
        let key = jsonText(vehicle, "key")
        let group = match (groups |> filter { g: JsonObject => jsonText(g, "key") == key } |> first) {
            case Some(found) => found
            case None =>
                let made = jsonObjectOf([("key", JsonString(key)), ("kind", JsonString(jsonText(vehicle, "kind"))),
                    ("label", if (jsonText(vehicle, "kind") == "none") { JsonNull() } else { vehicle.get("label") ?? JsonNull() }),
                    ("items", JsonArray())])
                groups.add(made)
                made
        }
        ((group.get("items") ?? JsonArray()) as JsonArray)?.add(item)
    }
    jsonObjectOf([("id", cart.flatMap { c: JsonObject => c.get("id") } ?? JsonNull()),
        ("version", cart.flatMap { c: JsonObject => c.get("version") } ?? JsonInt(0)), ("currency", JsonString("₸")),
        ("items", JsonArray(items |> map { i: JsonObject => (i as JsonValue).getOrThrow() } |> collectArrayList)),
        ("groups", JsonArray(groups |> map { g: JsonObject => (g as JsonValue).getOrThrow() } |> collectArrayList)),
        ("itemCount", JsonInt(items |> fold(0) { sum: Int64, item: JsonObject => sum + (optionalCount(item.get("quantity")) ?? 0) })),
        ("lineCount", JsonInt(items.size)),
        ("total", JsonFloat(items |> fold(0.0) { sum: Float64, item: JsonObject => sum + cartNumber(item.get("lineTotal")) })),
        ("deliveryNotice", JsonString(CART_DELIVERY_NOTICE))])
}

public class CartRows {
    CartRows(public let chatRowId: Int64, public let cart: ?JsonObject, public let rows: ArrayList<JsonObject>) {}
}

public func loadCartRows(db: Db, userId: Int64): CartRows {
    let chatRow = accountChatRow(db, userId)
    let cart = db.json("select to_jsonb(c)::text from part_carts c where c.chat_id = $1::int", [chatRow.toString()]) as JsonObject
    CartRows(chatRow, cart, jsonObjects(db.json("select coalesce(jsonb_agg(to_jsonb(i) order by i.id), '[]')::text from part_cart_items i " +
        "where i.chat_id = $1::int", [chatRow.toString()])))
}

public func readCustomerCart(db: Db, userId: Int64): JsonObject {
    let loaded = loadCartRows(db, userId)
    projectCart(loaded.cart, loaded.rows)
}

func lockCart(db: Db, chatRow: Int64): Int64 {
    Int64.parse(jsonScalar(db.json("insert into part_carts (chat_id) values ($1::int) on conflict (chat_id) do update set " +
        "updated_at = part_carts.updated_at returning to_jsonb(id::text)::text", [chatRow.toString()])))
}

func claimMutation(db: Db, cartId: Int64, mutationId: ?String): Bool {
    let id = mutationId ?? return true
    if (!isValidClientTurnId(id)) {
        throw CartError("invalid_request", status: 400)
    }
    db.query("select id from part_carts where id = $1::int for update", [cartId.toString()])
    db.json("insert into cart_mutations (cart_id, mutation_id) values ($1::int, $2) on conflict do nothing " +
        "returning to_jsonb(mutation_id)::text", [cartId.toString(), id]) is JsonString
}

func reopenAfterMutation(db: Db, chatRow: Int64): Unit {
    db.query("update part_carts set status = 'open', confirmation_requested_at = null, confirmed_at = null where chat_id = $1::int",
        [chatRow.toString()])
    ()
}

public class CartChange {
    CartChange(public let applied: Bool, public let cart: JsonObject, public let itemId!: ?Int64 = None) {}
}

public class CatalogCartRequest {
    public var guid = ""
    public var offerKey = ""
    public var stockKey = ""
    public var quantity = 1
    public var price = 0.0
    public var vin = ""
    public var vehicleLabel = ""
    public var mutationId: ?String = None
}

public func addCatalogOfferToCart(db: Db, userId: Int64, request: CatalogCartRequest, loyaltyPercent: Float64,
    garage: Array<JsonObject>, load!: (String) -> ProductOffers = { guid: String => loadProductOffers(db, guid) }): CartChange {
    let loaded = load(request.guid)
    let (rows, _) = customerOffers(loaded.offers, loyaltyPercent)
    let offer = (rows |> filter { row: OfferRow => offerKeyOf(row.offer) == request.offerKey } |> first)?.offer ??
        throw CartError("offer_unavailable")
    let index = Int64.tryParse(request.stockKey) ?? -1
    if (index < 0 || index >= offer.stocks.size) {
        throw CartError("offer_unavailable")
    }
    let stock = offer.stocks[index]
    let price = numeric(stock.partPrice)
    if (price.isNaN() || abs(price - request.price) > PRICE_TOLERANCE) {
        throw CartError("price_changed")
    }
    let inventory = optionalCount(Some(stock.inventory))
    let vehicle = resolveCartVehicle(request.vin, request.vehicleLabel, garage)
    let stockPlace = clipRunes(stock.place, MAX_STOCK_PLACE)
    let lineKey = lineKeyFor(request.guid, request.offerKey, stockPlace, request.stockKey, vehicle)
    let oem = if (jsonTruthy(loaded.product.get("isOriginal"))) { jsonText(loaded.product, "article") } else { "" }
    let chatRow = accountChatRow(db, userId)
    db.transaction<CartChange> {
        let cartId = lockCart(db, chatRow)
        if (!claimMutation(db, cartId, request.mutationId)) {
            return CartChange(false, readCustomerCart(db, userId))
        }
        let existing = db.json("select to_jsonb(i)::text from part_cart_items i where i.chat_id = $1::int and i.line_key = $2",
            [chatRow.toString(), lineKey]) as JsonObject
        let had = existing.flatMap { row: JsonObject => optionalCount(row.get("order_quantity")) } ?? 0
        let quantity = orderableQuantity(had + request.quantity, stock.multiplicity, inventory)
        let fields: Array<?String> = [quantity.toString(), price.toString(), (stock.vendorPartPrice ?? price).toString(),
            stock.listPartPrice.map { list: Float64 => list.toString() }, inventory.map { count: Int64 => count.toString() },
            stock.multiplicity.toString(), stock.deliveryStart, stockPlace, request.stockKey]
        let itemId = match (existing) {
            case Some(row) =>
                db.query("update part_cart_items set order_quantity = $2::int, part_price = round($3::numeric, 2), vendor_price = " +
                    "round($4::numeric, 2), list_price = round($5::numeric, 2), inventory = $6::int, multiplicity = $7::int, " +
                    "delivery_at = nullif($8, ''), delivery_label = nullif($9, ''), stock_key = $10, updated_at = now() " +
                    "where id = $1::int", [Some(jsonScalar(row.get("id")))].concat(fields))
                Int64.parse(jsonScalar(row.get("id")))
            case None =>
                Int64.parse(jsonScalar(db.json("insert into part_cart_items (chat_id, part_name, brand, article, oem_number, source, " +
                    "product_guid, offer_key, stock_place, line_key, vehicle, order_quantity, part_price, vendor_price, list_price, " +
                    "inventory, multiplicity, delivery_at, delivery_label, stock_key) values ($1::int, nullif($2, ''), nullif($3, ''), " +
                    "nullif($4, ''), nullif($5, ''), 'rossko', $6, $7, $8, $9, $10::jsonb, $11::int, round($12::numeric, 2), " +
                    "round($13::numeric, 2), round($14::numeric, 2), $15::int, $16::int, nullif($17, ''), nullif($18, ''), $19) " +
                    "returning to_jsonb(id::text)::text", ([chatRow.toString(), offer.name, offer.brand, offer.article, oem,
                    request.guid, request.offerKey, stockPlace, lineKey, vehicle.toString()] |> map { v: String => Some(v) } |>
                    collectArray).concat(fields))))
        }
        reopenAfterMutation(db, chatRow)
        CartChange(true, readCustomerCart(db, userId), itemId: itemId)
    }
}

func ownedCartRow(db: Db, chatRow: Int64): ?Int64 {
    Int64.tryParse(jsonScalar(db.json("select to_jsonb(id::text)::text from part_carts where chat_id = $1::int", [chatRow.toString()])))
}

public func setCartItemQuantity(db: Db, userId: Int64, itemId: Int64, quantity: Int64, mutationId: ?String): CartChange {
    let chatRow = accountChatRow(db, userId)
    let cartId = ownedCartRow(db, chatRow) ?? throw CartError("item_not_found", status: 404)
    db.transaction<CartChange> {
        if (!claimMutation(db, cartId, mutationId)) {
            return CartChange(false, readCustomerCart(db, userId))
        }
        let row = db.json("select to_jsonb(i)::text from part_cart_items i where i.chat_id = $1::int and i.id = $2::int",
            [chatRow.toString(), itemId.toString()]) as JsonObject ?? throw CartError("item_not_found", status: 404)
        let allowed = orderableQuantity(quantity, optionalCount(row.get("multiplicity")) ?? 1, optionalCount(row.get("inventory")))
        if (Some(allowed) != optionalCount(row.get("order_quantity"))) {
            db.query("update part_cart_items set order_quantity = $2::int, updated_at = now() where id = $1::int",
                [itemId.toString(), allowed.toString()])
            reopenAfterMutation(db, chatRow)
        }
        CartChange(true, readCustomerCart(db, userId))
    }
}

public func removeCartItemForAccount(db: Db, userId: Int64, itemId: Int64, mutationId: ?String): CartChange {
    let chatRow = accountChatRow(db, userId)
    let cartId = ownedCartRow(db, chatRow) ?? return CartChange(false, projectCart(None, ArrayList<JsonObject>()))
    db.transaction<CartChange> {
        if (!claimMutation(db, cartId, mutationId)) {
            return CartChange(false, readCustomerCart(db, userId))
        }
        let removed = db.json("delete from part_cart_items where chat_id = $1::int and id = $2::int returning to_jsonb(id)::text",
            [chatRow.toString(), itemId.toString()]) is JsonInt
        if (removed) {
            reopenAfterMutation(db, chatRow)
        }
        CartChange(removed, readCustomerCart(db, userId))
    }
}
