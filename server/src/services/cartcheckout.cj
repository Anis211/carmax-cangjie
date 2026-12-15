package carmax_server.services

import std.collection.*
import std.convert.*
import std.math.*
import std.time.*
import stdx.crypto.crypto.*
import stdx.encoding.hex.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.models.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*
import carmax_server.vendors.*

public const CART_PATH = "/api/account/cart"
public const CHECKOUT_PROMPT_KIND = "cart_checkout"
public const CHECKOUT_ACCEPT = "accept_changes"
public const CHECKOUT_CONFIRM = "confirm_order"
public const CHECKOUT_EDIT = "edit_cart"
public const CHECKOUT_PROFILE = "open_profile"
const CHECKOUT_ATTEMPTS = 3
const CHECKOUT_NONCE_BYTES: Int32 = 12
const REVALIDATE_AFTER_SECONDS = 10 * 60
const MAX_FAILURE_CODE = 60
const MIN_PHONE_DIGITS = 10
let ACTIVE_CHECKOUT = ["review", "awaiting_confirmation"]
let NO_VEHICLE = "Без привязки к автомобилю"

public class CheckoutDeps {
    public CheckoutDeps(public let offersFor: (String) -> ProductOffers, public let loyaltyPercent: Float64) {}
}

func checkoutNonce(): String {
    toHexString(SecureRandom().nextBytes(CHECKOUT_NONCE_BYTES))
}

func maskContactPhone(phone: String): String {
    let digits = String(phone.toRuneArray() |> filter { r: Rune => r.isAsciiNumber() } |> collectArray)
    if (digits.size < MIN_PHONE_DIGITS) {
        return ""
    }
    let n = digits.size
    "+${digits[..n - 10]} ${digits[n - 10..n - 7]} *** ${digits[n - 4..n - 2]} ${digits[n - 2..]}"
}

func contactOf(user: User): String {
    if (user.isVerified) { user.phone ?? "" } else { "" }
}

func lineNumber(line: JsonObject, key: String): Float64 {
    cartNumber(line.get(key))
}

func lineCount(line: JsonObject, key: String): Int64 {
    Int64.tryParse(jsonScalar(line.get(key))) ?? 0
}

func changeOf(line: JsonObject): ?JsonObject {
    line.get("change").flatMap { value: JsonValue => value as JsonObject }
}

func orderableLines(lines: Array<JsonObject>): Array<JsonObject> {
    lines |> filter { line: JsonObject => jsonTruthy(line.get("orderable")) } |> collectArray
}

func linesTotal(lines: Array<JsonObject>): Float64 {
    orderableLines(lines) |> fold(0.0) { sum: Float64, line: JsonObject => sum + lineNumber(line, "unitPrice") * Float64(lineCount(line,
        "quantity")) }
}

func withChange(line: JsonObject, change: ?JsonObject, orderable!: Bool = true): JsonObject {
    let next = JsonObject()
    for ((key, value) in line.getFields()) {
        next.put(key, value)
    }
    next.put("change", change ?? JsonNull())
    next.put("orderable", JsonBool(orderable))
    next
}

public func revalidateRow(row: JsonObject, deps: CheckoutDeps): JsonObject {
    let quantity = max(1, optionalCount(row.get("order_quantity")) ?? 1)
    let unitPrice = cartNumber(row.get("part_price"))
    let listPrice = numeric(row.get("list_price") ?? JsonNull())
    let base = jsonObjectOf([("itemId", row.get("id") ?? JsonNull()), ("name", JsonString(if (jsonText(row, "part_name") == "") {
        "Запчасть" } else { jsonText(row, "part_name") })), ("brand", JsonString(jsonText(row, "brand"))),
        ("article", JsonString(jsonText(row, "article"))), ("oemNumber", JsonString(jsonText(row, "oem_number"))),
        ("source", JsonString(if (jsonText(row, "source") == "") { "rossko" } else { jsonText(row, "source") })),
        ("deliveryLabel", JsonString(jsonText(row, "delivery_label"))), ("deliveryAt", JsonString(jsonText(row, "delivery_at"))),
        ("stockPlace", JsonString(jsonText(row, "stock_place"))), ("vehicle", row.get("vehicle") ?? JsonNull()),
        ("quantity", JsonInt(quantity)), ("unitPrice", JsonFloat(unitPrice)),
        ("vendorPrice", JsonFloat(orNumber(numeric(row.get("vendor_price") ?? JsonNull()), unitPrice))),
        ("listPrice", if (listPrice.isNaN()) { JsonNull() } else { JsonFloat(listPrice) }), ("checked", JsonBool(false)),
        ("orderable", JsonBool(true)), ("change", JsonNull())])
    let guid = jsonText(row, "product_guid")
    if (jsonText(row, "line_key") == "" || guid == "") {
        return base
    }
    let offers = try { deps.offersFor(guid).offers } catch (_: Exception) {
        return withChange(base, jsonObjectOf([("kind", JsonString("unverifiable"))]), orderable: false)
    }
    let (rows, _) = customerOffers(offers, deps.loyaltyPercent)
    let unavailable = withChange(base, jsonObjectOf([("kind", JsonString("unavailable"))]), orderable: false)
    let offer = (rows |> filter { r: OfferRow => offerKeyOf(r.offer) == jsonText(row, "offer_key") } |> first)?.offer ?? return unavailable
    let place = jsonText(row, "stock_place")
    let wanted = Int64.tryParse(jsonText(row, "stock_key")) ?? -1
    let index = if (wanted >= 0 && wanted < offer.stocks.size && offer.stocks[wanted].place == place) { wanted } else {
        (0..offer.stocks.size |> filter { i: Int64 => offer.stocks[i].place == place } |> first) ?? return unavailable
    }
    let stock = offer.stocks[index]
    let price = numeric(stock.partPrice)
    let next = withChange(base, None)
    next.put("checked", JsonBool(true))
    next.put("unitPrice", JsonFloat(price))
    next.put("vendorPrice", JsonFloat(stock.vendorPartPrice ?? price))
    next.put("listPrice", match (stock.listPartPrice) {
        case Some(list) where list > price => JsonFloat(list)
        case _ => JsonNull()
    })
    if (stock.deliveryStart != "") {
        next.put("deliveryAt", JsonString(stock.deliveryStart))
    }
    next.put("stockKey", JsonString(index.toString()))
    if (let Some(inventory) <- optionalCount(Some(stock.inventory))) {
        if (inventory > 0 && quantity > inventory) {
            let step = max(1, stock.multiplicity)
            let fits = inventory / step * step
            if (fits < 1) {
                return unavailable
            }
            next.put("quantity", JsonInt(fits))
            next.put("change", jsonObjectOf([("kind", JsonString("stock")), ("from", JsonInt(quantity)), ("to", JsonInt(fits))]))
            return next
        }
    }
    if (price != unitPrice) {
        next.put("change", jsonObjectOf([("kind", JsonString("price")), ("from", JsonFloat(unitPrice)), ("to", JsonFloat(price))]))
    }
    next
}

func orNumber(value: Float64, fallback: Float64): Float64 {
    if (value.isNaN()) { fallback } else { value }
}

func blocking(lines: Array<JsonObject>): Bool {
    lines |> any { line: JsonObject => changeOf(line).isSome() }
}

func vehicleTitle(line: JsonObject): String {
    let vehicle = line.get("vehicle").flatMap { value: JsonValue => value as JsonObject } ?? return NO_VEHICLE
    if (jsonText(vehicle, "kind") == "none" || jsonText(vehicle, "label") == "") { NO_VEHICLE } else { jsonText(vehicle, "label") }
}

func changeText(line: JsonObject): String {
    let change = changeOf(line) ?? return ""
    let name = jsonText(line, "name")
    match (jsonText(change, "kind")) {
        case "price" => "• ${name}: цена ${wholeTenge(lineNumber(change, "from"))} → ${wholeTenge(lineNumber(change, "to"))}"
        case "stock" => "• ${name}: на складе ${lineCount(change, "to")} шт (в корзине было ${lineCount(change, "from")})"
        case "unverifiable" => "• ${name}: не удалось проверить у поставщика — в заказ не войдёт"
        case _ => "• ${name}: предложение с этого склада больше недоступно — в заказ не войдёт"
    }
}

public func formatCheckoutReview(lines: Array<JsonObject>, user: User, status: String): String {
    let groups = ArrayList<(String, ArrayList<JsonObject>)>()
    for (line in orderableLines(lines)) {
        let title = vehicleTitle(line)
        match (groups |> filter { g: (String, ArrayList<JsonObject>) => g[0] == title } |> first) {
            case Some(group) => group[1].add(line)
            case None => groups.add((title, ArrayList<JsonObject>([line])))
        }
    }
    var n = 0
    let blocks = ArrayList<String>()
    for ((title, group) in groups) {
        let rows = ArrayList<String>()
        for (line in group) {
            n++
            let city = cityFromPlace(if (jsonText(line, "stockPlace") != "") { jsonText(line, "stockPlace") } else {
                jsonText(line, "deliveryLabel") })
            let when = if (jsonText(line, "deliveryAt") == "") { "" } else { describeAvailability(jsonText(line, "deliveryAt")) ?? "" }
            let delivery = String.join([when, city] |> filter { part: String => part != "" } |> collectArray, delimiter: ", ")
            let unit = lineNumber(line, "unitPrice")
            let quantity = lineCount(line, "quantity")
            rows.add("${n}) ${jsonText(line, "name")}${if (jsonText(line, "brand") == "") { "" } else { " — ${jsonText(line, "brand")}" }}\n" +
                "   ${quantity} × ${wholeTenge(unit)} = ${wholeTenge(unit * Float64(quantity))}" +
                (if (delivery == "") { "" } else { "\n   ${delivery}" }))
        }
        let body = String.join(rows.toArray(), delimiter: "\n")
        blocks.add(if (groups.size > 1 || title != NO_VEHICLE) { "🚗 ${title}\n${body}" } else { body })
    }
    let units = orderableLines(lines) |> fold(0) { sum: Int64, line: JsonObject => sum + lineCount(line, "quantity") }
    let changes = lines |> map { line: JsonObject => changeText(line) } |> filter { text: String => text != "" } |> collectArray
    let phone = maskContactPhone(contactOf(user))
    let parts = ArrayList<String>(["🧾 Оформление заказа из корзины"])
    if (!changes.isEmpty()) {
        parts.add("⚠️ С момента добавления в корзину изменилось:\n${String.join(changes, delimiter: "\n")}")
    }
    if (!blocks.isEmpty()) {
        parts.add(String.join(blocks.toArray(), delimiter: "\n\n"))
    }
    parts.add("Итого: ${n} поз., ${units} шт — ${wholeTenge(linesTotal(lines))}\n${CART_DELIVERY_NOTICE}")
    if (phone != "") {
        parts.add("Контакт для связи: ${phone} (из профиля)")
    }
    if (phone == "") {
        parts.add("Чтобы оформить заказ, подтвердите номер телефона в профиле — по нему менеджер свяжется с вами.")
    } else if (status == "review" && n > 0) {
        parts.add("Примите изменения, чтобы продолжить, или измените корзину.")
    } else if (status == "awaiting_confirmation") {
        parts.add("Это ещё не заказ. Проверьте список и нажмите «Подтвердить заказ».")
    } else if (n == 0) {
        parts.add("Оформлять нечего: ни одна позиция сейчас недоступна. Измените корзину.")
    }
    String.join(parts.toArray(), delimiter: "\n\n")
}

func checkoutLines(row: JsonObject): Array<JsonObject> {
    jsonObjects(row.get("lines")).toArray()
}

func promptFor(row: JsonObject, user: User): JsonObject {
    let lines = checkoutLines(row)
    let status = jsonText(row, "status")
    let options = JsonArray()
    let option = { id: String, label: String => options.add(jsonOf([("id", JsonString(id)), ("label", JsonString(label))])) }
    if (contactOf(user) == "") {
        option(CHECKOUT_PROFILE, "Открыть профиль")
    } else if (status == "review" && !orderableLines(lines).isEmpty()) {
        option(CHECKOUT_ACCEPT, "Принять изменения")
    } else if (status == "awaiting_confirmation" && !orderableLines(lines).isEmpty()) {
        option(CHECKOUT_CONFIRM, "Подтвердить заказ")
    }
    option(CHECKOUT_EDIT, "Изменить корзину")
    let text = formatCheckoutReview(lines, user, status)
    jsonOf([("checkoutId", row.get("id") ?? JsonNull()), ("status", JsonString(status)), ("message", JsonString(text)),
        ("prompt", jsonOf([("kind", JsonString(CHECKOUT_PROMPT_KIND)), ("nonce", JsonString(jsonText(row, "nonce"))),
            ("checkoutId", row.get("id") ?? JsonNull()), ("text", JsonString(text)), ("options", options)]))])
}

func linesKey(lines: Array<JsonObject>): String {
    String.join(lines |> map { line: JsonObject =>
        let kind = changeOf(line).map { c: JsonObject => jsonText(c, "kind") } ?? ""
        "${jsonScalar(line.get("itemId"))}|${lineCount(line, "quantity")}|${lineNumber(line, "unitPrice")}|" +
            "${jsonTruthy(line.get("orderable"))}|${kind}"
    } |> collectArray, delimiter: ";")
}

func sayInChat(db: Db, chatRow: Int64, text: String): Unit {
    db.query("insert into chat_messages (chat_id, text, role) values ($1::int, $2, 'assistant')", [chatRow.toString(),
        clipRunes(text, MAX_STORED_TEXT)])
    ()
}

func checkoutRow(db: Db, sql: String, params: Array<?String>): ?JsonObject {
    db.json(sql, params) as JsonObject
}

public func startCheckout(db: Db, user: User, deps: CheckoutDeps): JsonObject {
    for (_ in 0..CHECKOUT_ATTEMPTS) {
        let loaded = loadCartRows(db, user.id)
        let cart = loaded.cart ?? throw CartError("cart_empty")
        if (loaded.rows.isEmpty()) {
            throw CartError("cart_empty")
        }
        let lines = loaded.rows.toArray() |> map { row: JsonObject => revalidateRow(row, deps) } |> collectArray
        let cartId = jsonScalar(cart.get("id"))
        let shown = db.transaction<?JsonObject> {
            let version = jsonScalar(db.json("select to_jsonb(version)::text from part_carts where id = $1::int for update", [cartId]))
            if (version != jsonScalar(cart.get("version"))) {
                return None
            }
            let existing = checkoutRow(db, "select to_jsonb(k)::text from cart_checkouts k where k.cart_id = $1::int and k.status in " +
                "('review', 'awaiting_confirmation', 'placing') limit 1", [cartId])
            if (let Some(found) <- existing) {
                if (jsonText(found, "status") == "placing") {
                    let reply = promptFor(found, user)
                    reply.put("reused", JsonBool(true))
                    reply.put("placing", JsonBool(true))
                    return reply
                }
                if (jsonScalar(found.get("cart_version")) == version && linesKey(checkoutLines(found)) == linesKey(lines)) {
                    db.query("update cart_checkouts set validated_at = now(), updated_at = now() where id = $1::int",
                        [jsonScalar(found.get("id"))])
                    let reply = promptFor(found, user)
                    reply.put("reused", JsonBool(true))
                    return reply
                }
                db.query("update cart_checkouts set status = 'superseded', updated_at = now() where id = $1::int",
                    [jsonScalar(found.get("id"))])
            }
            let changes = JsonArray(lines |> filter { line: JsonObject => changeOf(line).isSome() } |> map { line: JsonObject =>
                let change = changeOf(line).getOrThrow()
                let entry = jsonOf([("itemId", line.get("itemId") ?? JsonNull())])
                for ((key, value) in change.getFields()) {
                    entry.put(key, value)
                }
                (entry as JsonValue).getOrThrow()
            } |> collectArrayList)
            let created = checkoutRow(db, "insert into cart_checkouts (cart_id, account_id, chat_id, cart_version, status, nonce, lines, " +
                "changes, total) values ($1::int, $2::int, $3::int, $4::int, $5, $6, $7::jsonb, $8::jsonb, round($9::numeric, 2)) " +
                "returning to_jsonb(cart_checkouts)::text", [cartId, user.id.toString(), loaded.chatRowId.toString(), version,
                if (blocking(lines)) { "review" } else { "awaiting_confirmation" }, checkoutNonce(),
                JsonArray(lines |> map { l: JsonObject => (l as JsonValue).getOrThrow() } |> collectArrayList).toString(),
                changes.toString(), linesTotal(lines).toString()]).getOrThrow()
            let reply = promptFor(created, user)
            sayInChat(db, loaded.chatRowId, jsonText(reply, "message"))
            reply.put("reused", JsonBool(false))
            reply
        }
        if (let Some(reply) <- shown) {
            return reply
        }
    }
    throw CartError("cart_busy")
}

func placedMessage(row: JsonObject): String {
    let lines = checkoutLines(row)
    let left = lines |> filter { line: JsonObject => !jsonTruthy(line.get("orderable")) } |> map { line: JsonObject =>
        jsonText(line, "name") } |> collectArray
    "✅ Заказ №${jsonScalar(row.get("order_id"))} оформлен: ${orderableLines(lines).size} поз. на " +
        "${wholeTenge(cartNumber(row.get("total")))}.\n\nЭто запрос на закупку: менеджер закажет детали у поставщика и свяжется с вами " +
        "по сроку и оплате. Статус заказа виден в разделе «Заказы»." +
        (if (left.isEmpty()) { "" } else { "\n\nНе вошли в заказ и остались в корзине: ${String.join(left, delimiter: ", ")}." })
}

func placedReply(row: JsonObject): JsonObject {
    jsonOf([("status", JsonString("placed")), ("orderId", row.get("order_id") ?? JsonNull()),
        ("message", JsonString(placedMessage(row)))])
}

func statusReply(status: String): JsonObject {
    jsonOf([("status", JsonString(status))])
}

func ownCheckout(db: Db, user: User, checkoutId: Int64): ?JsonObject {
    checkoutRow(db, "select to_jsonb(k)::text from cart_checkouts k where k.id = $1::int and k.account_id = $2::int",
        [checkoutId.toString(), user.id.toString()])
}

func acceptChanges(db: Db, user: User, row: JsonObject): JsonObject {
    db.transaction<JsonObject> {
        let cartId = jsonScalar(row.get("cart_id"))
        let version = jsonScalar(db.json("select to_jsonb(version)::text from part_carts where id = $1::int for update", [cartId]))
        let claimed = checkoutRow(db, "select to_jsonb(k)::text from cart_checkouts k where k.id = $1::int and k.nonce = $2 and " +
            "k.status = 'review'", [jsonScalar(row.get("id")), jsonText(row, "nonce")])
        if (claimed.isNone() || version != jsonScalar(row.get("cart_version"))) {
            return statusReply("stale")
        }
        for (line in checkoutLines(row) where changeOf(line).isSome() && jsonTruthy(line.get("orderable"))) {
            db.query("update part_cart_items set order_quantity = $2::int, part_price = round($3::numeric, 2), vendor_price = " +
                "round($4::numeric, 2), list_price = round($5::numeric, 2), stock_key = coalesce($6, stock_key), updated_at = now() " +
                "where id = $1::int", [jsonScalar(line.get("itemId")), lineCount(line, "quantity").toString(),
                lineNumber(line, "unitPrice").toString(), lineNumber(line, "vendorPrice").toString(),
                if (line.get("listPrice").map { v: JsonValue => v is JsonNull } ?? true) { None } else {
                    Some(lineNumber(line, "listPrice").toString()) },
                if (jsonText(line, "stockKey") == "") { None } else { Some(jsonText(line, "stockKey")) }])
        }
        let after = jsonScalar(db.json("select to_jsonb(version)::text from part_carts where id = $1::int", [cartId]))
        let accepted = checkoutLines(row) |> map { line: JsonObject =>
            if (jsonTruthy(line.get("orderable"))) { withChange(line, None) } else { line } } |> collectArray
        let updated = checkoutRow(db, "update cart_checkouts set status = 'awaiting_confirmation', cart_version = $2::int, nonce = $3, " +
            "lines = $4::jsonb, total = round($5::numeric, 2), updated_at = now() where id = $1::int returning to_jsonb(cart_checkouts)::text",
            [jsonScalar(row.get("id")), after, checkoutNonce(), JsonArray(accepted |> map { l: JsonObject => (l as JsonValue).getOrThrow() } |>
            collectArrayList).toString(), linesTotal(accepted).toString()]).getOrThrow()
        let reply = promptFor(updated, user)
        sayInChat(db, Int64.parse(jsonScalar(row.get("chat_id"))), jsonText(reply, "message"))
        reply.put("reviewStatus", JsonString(jsonText(reply, "status")))
        reply.put("status", JsonString("applied"))
        reply
    }
}

func orderLineFrom(line: JsonObject): OrderLine {
    let order = OrderLine()
    order.partName = jsonText(line, "name")
    order.brand = jsonText(line, "brand")
    order.article = jsonText(line, "article")
    order.oemNumber = jsonText(line, "oemNumber")
    order.orderQuantity = lineCount(line, "quantity")
    order.partPrice = lineNumber(line, "unitPrice")
    order.listPartPrice = if (line.get("listPrice").map { v: JsonValue => v is JsonNull } ?? true) { None } else {
        lineNumber(line, "listPrice") }
    order.vendorPartPrice = lineNumber(line, "vendorPrice")
    order.source = jsonText(line, "source")
    order.deliveryLabel = if (jsonText(line, "stockPlace") != "") { jsonText(line, "stockPlace") } else { jsonText(line, "deliveryLabel") }
    order.arrivalDate = jsonText(line, "deliveryAt")
    let vehicle = line.get("vehicle").flatMap { value: JsonValue => value as JsonObject }
    order.vin = vehicle.map { v: JsonObject => if (["garage", "vin"].contains(jsonText(v, "kind"))) { jsonText(v, "vin") } else { "" } } ?? ""
    order
}

func placeCheckoutOrder(db: Db, user: User, row: JsonObject): ?JsonObject {
    db.transaction<?JsonObject> {
        let cartId = jsonScalar(row.get("cart_id"))
        let version = jsonScalar(db.json("select to_jsonb(version)::text from part_carts where id = $1::int for update", [cartId]))
        let orderable = orderableLines(checkoutLines(row))
        let chatRow = jsonScalar(row.get("chat_id"))
        let present = jsonObjects(db.json("select coalesce(jsonb_agg(jsonb_build_object('id', id, 'quantity', order_quantity)), '[]')" +
            "::text from part_cart_items where chat_id = $1::int", [chatRow]))
        let intact = version == jsonScalar(row.get("cart_version")) && (orderable |> all { line: JsonObject =>
            present |> any { item: JsonObject => jsonScalar(item.get("id")) == jsonScalar(line.get("itemId")) &&
                lineCount(item, "quantity") == lineCount(line, "quantity") } })
        if (!intact) {
            return None
        }
        let percent = readChatRepairDiscount(db, Int64.parse(chatRow))
        let (orderId, created) = insertPartOrder(db, user.id, orderable |> map { line: JsonObject => orderLineFrom(line) } |>
            collectArray, "", percent, "checkout:${jsonScalar(row.get("id"))}", "cart")
        if (created) {
            announceOrderToOwner(db, orderId)
        }
        let ids = JsonArray(orderable |> map { line: JsonObject => line.get("itemId") ?? JsonNull() } |> collectArrayList)
        db.query("delete from part_cart_items where chat_id = $1::int and id in (select (x)::int from jsonb_array_elements_text($2::jsonb) x)",
            [chatRow, ids.toString()])
        let placed = checkoutRow(db, "update cart_checkouts set status = 'placed', order_id = $2::int, updated_at = now() where id = $1::int " +
            "returning to_jsonb(cart_checkouts)::text", [jsonScalar(row.get("id")), orderId.toString()]).getOrThrow()
        sayInChat(db, Int64.parse(chatRow), placedMessage(placed))
        placed
    }
}

public func answerCheckout(db: Db, user: User, checkoutId: Int64, nonce: String, optionId: String, deps: CheckoutDeps,
    publish!: (Int64) -> Unit = { _: Int64 => }): JsonObject {
    let row = ownCheckout(db, user, checkoutId) ?? return statusReply("stale")
    let status = jsonText(row, "status")
    if (status == "placed") {
        return placedReply(row)
    }
    if (jsonText(row, "nonce") != nonce || !ACTIVE_CHECKOUT.contains(status)) {
        return statusReply(if (status == "placing") { "placing" } else { "stale" })
    }
    if (optionId == CHECKOUT_EDIT) {
        let cancelled = db.json("update cart_checkouts set status = 'cancelled', updated_at = now() where id = $1::int and nonce = $2 and " +
            "status in ('review', 'awaiting_confirmation') returning to_jsonb(id)::text", [checkoutId.toString(), nonce])
        if (!(cancelled is JsonInt)) {
            return statusReply("stale")
        }
        return jsonOf([("status", JsonString("cancelled")), ("openCart", JsonBool(true)), ("message", JsonString("Оформление " +
            "остановлено, корзина не изменилась. Поправьте её и нажмите «Оформить с Maxibot» ещё раз."))])
    }
    if (optionId == CHECKOUT_ACCEPT && status == "review") {
        return acceptChanges(db, user, row)
    }
    if (optionId != CHECKOUT_CONFIRM || status != "awaiting_confirmation" || contactOf(user) == "") {
        return statusReply("stale")
    }
    let claimed = checkoutRow(db, "update cart_checkouts set status = 'placing', updated_at = now() where id = $1::int and nonce = $2 and " +
        "status = 'awaiting_confirmation' returning jsonb_set(to_jsonb(cart_checkouts), '{age}', to_jsonb(extract(epoch from now() - " +
        "validated_at)::bigint))::text", [checkoutId.toString(), nonce])
    let placing = match (claimed) {
        case Some(found) => found
        case None =>
            let again = ownCheckout(db, user, checkoutId)
            return match (again) {
                case Some(found) where jsonText(found, "status") == "placed" => placedReply(found)
                case Some(found) where jsonText(found, "status") == "placing" => statusReply("placing")
                case _ => statusReply("stale")
            }
    }
    let refresh = { note: String =>
        db.query("update cart_checkouts set status = 'superseded', updated_at = now() where id = $1::int", [checkoutId.toString()])
        let review = try { Some(startCheckout(db, user, deps)) } catch (e: CartError) {
            if (e.code == "cart_empty") { None<JsonObject> } else { throw e }
        }
        match (review) {
            case None => jsonOf([("status", JsonString("changed")), ("message", JsonString("${note} Корзина пуста."))])
            case Some(found) =>
                found.put("reviewStatus", JsonString(jsonText(found, "status")))
                found.put("status", JsonString("changed"))
                found.put("message", JsonString("${note}\n\n${jsonText(found, "message")}"))
                if (let Some(prompt) <- (found.get("prompt").flatMap { p: JsonValue => p as JsonObject })) {
                    prompt.put("text", JsonString("${note}\n\n${jsonText(prompt, "text")}"))
                }
                found
        }
    }
    if ((Int64.tryParse(jsonScalar(placing.get("age"))) ?? 0) > REVALIDATE_AFTER_SECONDS) {
        let current = loadCartRows(db, user.id).rows.toArray() |> map { r: JsonObject => revalidateRow(r, deps) } |> collectArray
        if (blocking(current) || linesKey(checkoutLines(placing)) != linesKey(current)) {
            return refresh("Цены или наличие обновились с момента проверки — посмотрите ещё раз.")
        }
    }
    try {
        match (placeCheckoutOrder(db, user, placing)) {
            case Some(placed) =>
                publish(Int64.parse(jsonScalar(placed.get("order_id"))))
                placedReply(placed)
            case None => refresh("Корзина изменилась после проверки — вот актуальный список.")
        }
    } catch (e: Exception) {
        db.query("update cart_checkouts set status = 'failed', failure_code = $2, updated_at = now() where id = $1::int",
            [checkoutId.toString(), clipRunes(e.message, MAX_FAILURE_CODE)])
        println("[CartCheckout] order failed (${e.message})")
        jsonOf([("status", JsonString("failed")), ("message", JsonString("Не удалось оформить заказ — ничего не заказано, корзина " +
            "сохранена. Попробуйте ещё раз через «Оформить с Maxibot»."))])
    }
}

public class CartService {
    let addLimiter = FixedWindowLimiter(30, Duration.minute)
    let checkoutLimiter = FixedWindowLimiter(20, Duration.minute)

    public CartService(let db: Db, let auth: Auth, let account: Account) {}

    public func register(router: Router): Unit {
        router.get(CART_PATH, read)
        router.post(CART_PATH, change)
        router.post("${ACCOUNT_CATALOG_PATH}/cart", add)
        router.post("${CART_PATH}/checkout", checkout)
    }

    func deps(user: User): CheckoutDeps {
        CheckoutDeps({ guid: String => loadProductOffers(db, guid) }, Float64(account.loyaltyOf(user)[1].tier.percent))
    }

    func refused(user: User, error: CartError, message: String): Response {
        fail(error.status, message, data: jsonOf([("code", JsonString(error.code)), ("cart", readCustomerCart(db, user.id))]))
    }

    func read(request: Request): Response {
        let user = auth.requireUser(request)
        ok(jsonOf([("ok", JsonBool(true)), ("cart", readCustomerCart(db, user.id))]))
    }

    func change(request: Request): Response {
        let user = auth.requireUser(request)
        let body = request.json()
        let itemId = Int64.tryParse(jsonScalar(body.get("itemId"))) ?? 0
        let mutationId = match (body.get("mutationId")) {
            case Some(id: JsonString) => Some(id.getValue())
            case None => None<String>
            case _ => return fail(400, "Invalid request", data: jsonOf([("code", JsonString("invalid_request"))]))
        }
        if (itemId <= 0) {
            return fail(400, "Invalid request", data: jsonOf([("code", JsonString("invalid_request"))]))
        }
        try {
            let result = match (jsonText(body, "action")) {
                case "set_quantity" =>
                    let quantity = match (body.get("quantity")) {
                        case Some(n: JsonInt) => n.getValue()
                        case _ => return fail(400, "Invalid request", data: jsonOf([("code", JsonString("invalid_quantity"))]))
                    }
                    setCartItemQuantity(db, user.id, itemId, quantity, mutationId)
                case "remove" => removeCartItemForAccount(db, user.id, itemId, mutationId)
                case _ => return fail(400, "Invalid request", data: jsonOf([("code", JsonString("invalid_request"))]))
            }
            ok(jsonOf([("ok", JsonBool(true)), ("applied", JsonBool(result.applied)), ("cart", result.cart)]))
        } catch (e: CartError) {
            refused(user, e, "Cart not changed")
        }
    }

    func add(request: Request): Response {
        let user = auth.requireUser(request)
        throttle(addLimiter, "account:${user.id}")
        let body = request.json()
        let cartRequest = CatalogCartRequest()
        cartRequest.guid = jsonText(body, "guid").trimAscii()
        cartRequest.offerKey = clipRunes(jsonText(body, "offerKey"), MAX_STOCK_PLACE)
        cartRequest.stockKey = jsonScalar(body.get("stockKey"))
        cartRequest.quantity = match (body.get("quantity")) {
            case Some(n: JsonInt) => n.getValue()
            case _ => 0
        }
        let price = numeric(body.get("price") ?? JsonNull())
        cartRequest.price = price
        cartRequest.mutationId = match (body.get("mutationId")) {
            case Some(id: JsonString) => Some(id.getValue())
            case _ => None<String>
        }
        let vehicle = match (body.get("vehicle")) {
            case Some(found: JsonObject) => Some(found)
            case Some(_: JsonNull) | None => None<JsonObject>
            case _ => return fail(400, "Invalid request", data: jsonOf([("code", JsonString("invalid_request"))]))
        }
        cartRequest.vin = vehicle.map { v: JsonObject => clipRunes(jsonText(v, "vin"), 32) } ?? ""
        cartRequest.vehicleLabel = vehicle.map { v: JsonObject => clipRunes(jsonText(v, "label"), 120) } ?? ""
        let stockKeyValid = cartRequest.stockKey.size >= 1 && cartRequest.stockKey.size <= 3 &&
            (cartRequest.stockKey.toRuneArray() |> all { r: Rune => r.isAsciiNumber() })
        if (!validCatalogGuid(cartRequest.guid) || cartRequest.offerKey == "" || !stockKeyValid || price.isNaN() ||
            cartRequest.quantity < 1 || cartRequest.quantity > MAX_LINE_QUANTITY) {
            return fail(400, "Invalid request", data: jsonOf([("code", JsonString("invalid_request"))]))
        }
        try {
            let garage = if (cartRequest.vin == "") { Array<JsonObject>() } else { loadClientCars(db, user.id) }
            let result = addCatalogOfferToCart(db, user.id, cartRequest, deps(user).loyaltyPercent, garage)
            let added = jsonObjects(result.cart.get("items")) |> filter { item: JsonObject =>
                Some(Int64.tryParse(jsonScalar(item.get("id"))) ?? 0) == result.itemId } |> first
            ok(jsonOf([("ok", JsonBool(true)), ("applied", JsonBool(result.applied)), ("added", match (added) {
                case Some(item) => jsonOf([("id", item.get("id") ?? JsonNull()), ("name", item.get("name") ?? JsonNull()),
                    ("brand", item.get("brand") ?? JsonNull()), ("quantity", JsonInt(cartRequest.quantity))])
                case None => JsonNull()
            }), ("cart", result.cart)]))
        } catch (e: CartError) {
            fail(e.status, "Not added", data: jsonOf([("code", JsonString(e.code))]))
        } catch (e: VendorError) {
            fail(CATALOG_ERROR_STATUS.get(e.code) ?? 502, "Catalog request failed", data: jsonOf([("code", JsonString(e.code))]))
        }
    }

    func checkout(request: Request): Response {
        let user = auth.requireUser(request)
        throttle(checkoutLimiter, "account:${user.id}")
        let body = request.json()
        let action = jsonText(body, "action")
        let checkoutId = Int64.tryParse(jsonScalar(body.get("checkoutId"))) ?? 0
        let nonce = jsonText(body, "nonce")
        let optionId = jsonText(body, "optionId")
        let validAnswer = action == "answer" && checkoutId > 0 && isValidClientTurnId(nonce) && optionId.size >= 2 &&
            optionId.size <= 24 && (optionId.toRuneArray() |> all { r: Rune => (r >= r'a' && r <= r'z') || r == r'_' })
        if (action != "start" && !validAnswer) {
            return fail(400, "Invalid request", data: jsonOf([("code", JsonString("invalid_request"))]))
        }
        try {
            let result = if (action == "start") {
                startCheckout(db, user, deps(user))
            } else {
                answerCheckout(db, user, checkoutId, nonce, optionId, deps(user), publish: { orderId: Int64 =>
                    account.bus.publish("order.created", orderId, version: DateTime.now().toUnixTimeStamp().toMilliseconds()) })
            }
            result.put("ok", JsonBool(true))
            ok(result)
        } catch (e: CartError) {
            fail(e.status, "Checkout unavailable", data: jsonOf([("code", JsonString(e.code))]))
        }
    }
}
