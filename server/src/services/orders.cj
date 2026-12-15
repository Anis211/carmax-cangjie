package carmax_server.services

import std.collection.*
import std.convert.*
import std.random.*
import std.sort.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

public const ORDER_PARTS_TOOL = "order_parts"
public const SUBMIT_PHONE_TOOL = "submit_contact_phone"
public const VERIFY_CODE_TOOL = "verify_contact_code"
const STRICT_NAME_MATCH = 0.95
const FALLBACK_NAME_MATCH = 0.9
const PART_ID_FLOOR = 100_000
const MIN_CLIENT_TURN_ID = 8
const MAX_CLIENT_TURN_ID = 64
const PARTS_FINGERPRINT_CHARS = 20
const MAX_KEY_SOURCE = 12
const MAX_KEY_CHAT = 24
const PART_ID_SPAN: UInt32 = 900_000
let partIds = Random()

public class OrderLine {
    public var matched = true
    public var partName = ""
    public var brand = ""
    public var article = ""
    public var oemNumber = ""
    public var orderQuantity = 1
    public var partPrice = 0.0
    public var listPartPrice: ?Float64 = None
    public var vendorPartPrice = 0.0
    public var source = ""
    public var deliveryLabel = ""
    public var arrivalDate = ""
    public var vin = ""
}

public func orderLineOf(item: CartItem): OrderLine {
    let line = OrderLine()
    line.partName = item.partName
    line.brand = item.brand
    line.article = item.article
    line.oemNumber = item.oemNumber
    line.orderQuantity = max(1, item.orderQuantity)
    line.partPrice = item.partPrice
    if (item.source == "special_order") {
        line.source = "special_order"
        line.oemNumber = if (item.oemNumber != "") { item.oemNumber } else { item.article }
    }
    line.listPartPrice = item.listPartPrice
    line.vendorPartPrice = item.vendorPartPrice
    line.source = item.source
    line.deliveryLabel = item.deliveryLabel
    line
}

func orderText(value: String): String {
    collapseSpaces(String.join(letterRuns(lower(value), digits: true), delimiter: " "))
}

func editDistance(a: Array<Rune>, b: Array<Rune>): Int64 {
    var previous = Array<Int64>(b.size + 1, { j: Int64 => j })
    for (i in 1..=a.size) {
        let current = Array<Int64>(b.size + 1, repeat: 0)
        current[0] = i
        for (j in 1..=b.size) {
            let cost = if (a[i - 1] == b[j - 1]) { 0 } else { 1 }
            current[j] = min(min(previous[j] + 1, current[j - 1] + 1), previous[j - 1] + cost)
        }
        previous = current
    }
    previous[b.size]
}

public func nameSimilarity(a: String, b: String): Float64 {
    let left = orderText(a)
    let right = orderText(b)
    if (left == "" || right == "") {
        return 0.0
    }
    if (left == right) {
        return 1.0
    }
    let (l, r) = (left.toRuneArray(), right.toRuneArray())
    let byEdits = 1.0 - Float64(editDistance(l, r)) / Float64(max(l.size, r.size))
    let leftWords = HashSet<String>(left.split(" ", removeEmpty: true))
    let rightWords = HashSet<String>(right.split(" ", removeEmpty: true))
    let shared = leftWords.toArray() |> filter { word: String => rightWords.contains(word) } |> collectArray
    max(byEdits, 2.0 * Float64(shared.size) / Float64(leftWords.size + rightWords.size))
}

func bestAnalog(candidates: Array<(VendorOffer, OriginalPart)>, wanted: OrderLine): ?(VendorOffer, OriginalPart) {
    let article = normalizeArticle(wanted.article).toAsciiLower()
    if (article != "") {
        let exact = candidates |> filter { c: (VendorOffer, OriginalPart) => normalizeArticle(c[0].article).toAsciiLower() == article } |>
            collectArray
        if (!exact.isEmpty()) {
            return (exact |> filter { c: (VendorOffer, OriginalPart) => orderText(c[0].brand) == orderText(wanted.brand) } |>
                first) ?? exact[0]
        }
    }
    let brandIsReal = orderText(wanted.brand) != "" && (candidates |> any { c: (VendorOffer, OriginalPart) =>
        orderText(c[0].brand) == orderText(wanted.brand) })
    var best: ?(VendorOffer, OriginalPart) = None
    var bestScore = 0.0
    for (candidate in candidates) {
        if (brandIsReal && orderText(candidate[0].brand) != orderText(wanted.brand)) {
            continue
        }
        let score = nameSimilarity(candidate[0].name, wanted.partName)
        if (score > bestScore) {
            best = candidate
            bestScore = score
        }
    }
    if (bestScore >= STRICT_NAME_MATCH || bestScore >= FALLBACK_NAME_MATCH) { best } else { None }
}

public func findEnrichedParts(requested: Array<OrderLine>, searches: Array<SavedSearch>, loyaltyPercent: Float64): Array<OrderLine> {
    let candidates = ArrayList<(VendorOffer, OriginalPart)>()
    for (search in searches) {
        for (offer in search.analogs) {
            candidates.add((offer, search.original))
        }
    }
    requested |> map { wanted: OrderLine =>
        let enriched = OrderLine()
        enriched.orderQuantity = max(1, wanted.orderQuantity)
        if (wanted.source == "special_order") {
            enriched.partName = wanted.partName
            enriched.brand = wanted.brand
            enriched.article = wanted.article
            enriched.oemNumber = if (wanted.oemNumber != "") { wanted.oemNumber } else { wanted.article }
            enriched.source = "special_order"
            enriched.deliveryLabel = "под заказ"
            return enriched
        }
        let (product, original) = match (bestAnalog(candidates.toArray(), wanted)) {
            case Some(found) => found
            case None =>
                println("[Order] ordered part not found in the saved searches")
                enriched.matched = false
                enriched.partName = wanted.partName
                enriched.brand = wanted.brand
                enriched.partPrice = wanted.partPrice
                return enriched
        }
        let stocks = product.stocks.toArray()
        let quoted = stocks |> filter { s: Stock => numeric(s.partPrice) == wanted.partPrice ||
            applyRetailMargin(numeric(s.partPrice)) == wanted.partPrice } |> first
        let stock = firstSome(quoted) { => stocks |> first }
        let stockCost = stock.map { s: Stock => numeric(s.partPrice) }.flatMap { p: Float64 => if (p.isNaN()) { None } else { p } }
        let confirmedQuote = wanted.vendorPartPrice > 0.0
        let vendor: ?Float64 = if (confirmedQuote) { wanted.vendorPartPrice } else { stockCost }
        let reuseQuote = confirmedQuote || vendor.isNone()
        let listed: ?Float64 = if (reuseQuote) { wanted.listPartPrice } else { applyRetailMargin(vendor.getOrThrow()) }
        enriched.partPrice = if (reuseQuote) { wanted.partPrice } else { discountedPrice(listed.getOrThrow(), loyaltyPercent) }
        enriched.listPartPrice = listed.flatMap { value: Float64 => if (value == enriched.partPrice) { None } else { value } }
        enriched.vendorPartPrice = vendor ?? wanted.partPrice
        enriched.partName = product.name
        enriched.brand = product.brand
        enriched.article = product.article
        enriched.oemNumber = if (product.isOriginal && product.article != "") { product.article } else { original.article }
        enriched.source = if (product.source != "") { product.source } else { (product.sources.toArray() |> first) ?? "unknown" }
        enriched.deliveryLabel = stock.map { s: Stock => s.place } ?? ""
        enriched.arrivalDate = stock.map { s: Stock => s.deliveryEnd } ?? ""
        enriched
    } |> collectArray
}

public class PlacedOrder {
    public PlacedOrder(public let orderId: Int64, public let repairDiscountPercent: Float64,
        public let summary: RepairDiscountSummary, public let created!: Bool = true) {}
}

public func isValidClientTurnId(value: String): Bool {
    value.size >= MIN_CLIENT_TURN_ID && value.size <= MAX_CLIENT_TURN_ID &&
        (value.toRuneArray() |> all { rune: Rune => rune.isAsciiLetter() || rune.isAsciiNumber() || rune == r'_' || rune == r'-' })
}

public func cartSubmissionKey(cartId: Int64): String {
    "cart:${cartId}"
}

public func partsFingerprint(lines: Array<OrderLine>): String {
    let rows = lines |> map { line: OrderLine =>
        "${normalizeArticle(line.article)}|${line.brand.trimAscii().toAsciiUpper()}|${max(1, line.orderQuantity)}|${line.partPrice}"
    } |> collectArray
    sort(rows)
    sha256(String.join(rows, delimiter: "\n"))[..PARTS_FINGERPRINT_CHARS]
}

public func turnSubmissionKey(source: String, chatId: String, turnId: String, lines: Array<OrderLine>): String {
    "turn:${clipText(source, MAX_KEY_SOURCE)}:${clipText(chatId, MAX_KEY_CHAT)}:${clipText(turnId, MAX_CLIENT_TURN_ID)}:" +
        partsFingerprint(lines)
}

func clipText(value: String, limit: Int64): String {
    if (value.size > limit) { value[..limit] } else { value }
}

public func insertPartOrder(db: Db, userId: Int64, lines: Array<OrderLine>, vin: String, percent: Float64, submissionKey: ?String,
    origin: String): (Int64, Bool) {
    let clientPercent = clientDiscountFromItems(lines |> map { line: OrderLine => (line.partPrice, line.listPartPrice) } |>
        collectArray)
    let inserted = db.json("insert into part_orders (user_id, order_id, purchase_date, repair_discount_percent, " +
        "client_discount_percent, submission_key, origin) values ($1::int, 'pending-' || md5(random()::text || " +
        "clock_timestamp()::text), now(), $2::numeric, $3::numeric, $4, $5) on conflict (submission_key) do nothing " +
        "returning to_jsonb(id::text)::text", [userId.toString(), percent.toString(), clientPercent.toString(), submissionKey,
        origin])
    let id = match (inserted) {
        case value: JsonString => Int64.parse(value.getValue())
        case _ => return (Int64.parse(jsonScalar(db.json("select to_jsonb(id::text)::text from part_orders where " +
            "submission_key = $1", [submissionKey]))), false)
    }
    db.query("update part_orders set order_id = id::text where id = $1::int", [id.toString()])
    for (line in lines) {
        db.query("insert into part_order_items (part_order_id, part_id, name, brand, article, quantity, price, vendor_price, " +
            "list_price, reference_price, source, arrival_date, oem_number, delivery_label, vin) values ($1::int, $2, $3, $4, " +
            "$5, $6::int, $7::numeric, $8::numeric, $9::numeric, $10::numeric, $11, nullif($12, '')::timestamptz, " +
            "nullif($13, ''), nullif($14, ''), nullif($15, ''))", [id.toString(),
            (Int64(partIds.nextUInt32(PART_ID_SPAN)) + PART_ID_FLOOR).toString(), line.partName, line.brand, line.article,
            line.orderQuantity.toString(), line.partPrice.toString(), line.vendorPartPrice.toString(),
            line.listPartPrice.map { p: Float64 => p.toString() }, referencePriceFor(line.partPrice, percent: percent).map {
            p: Float64 => p.toString() }, if (line.source == "") { "unknown" } else { line.source },
            if (timestamp(line.arrivalDate) == Int64.Max) { "" } else { line.arrivalDate }, line.oemNumber, line.deliveryLabel,
            if (line.vin == "") { vin } else { line.vin }])
    }
    (id, true)
}

public func placePartOrder(db: Db, userId: Int64, chatRowId: Int64, lines: Array<OrderLine>, vin: String,
    submissionKey!: ?String = None, origin!: String = "maxibot"): PlacedOrder {
    let percent = readChatRepairDiscount(db, chatRowId)
    let (orderId, created) = db.transaction<(Int64, Bool)> {
        let placed = insertPartOrder(db, userId, lines, vin, percent, submissionKey, origin)
        if (placed[1]) {
            db.query("delete from pending_orders where chat_id = $1::int", [chatRowId.toString()])
            db.query("delete from part_cart_items where chat_id = $1::int", [chatRowId.toString()])
            db.query("delete from part_carts where chat_id = $1::int", [chatRowId.toString()])
            db.query("delete from part_search_queues where chat_id = $1::int", [chatRowId.toString()])
        }
        placed
    }
    if (created) {
        announceOrderToOwner(db, orderId)
    }
    PlacedOrder(orderId, percent, summarizeRepairDiscount(lines |> map { line: OrderLine => PriceLine(line.partPrice,
        line.orderQuantity) } |> collectArray, percent: percent), created: created)
}

public func savePendingOrder(db: Db, chatRowId: Int64, lines: Array<OrderLine>): Unit {
    db.transaction<Unit> {
        let pendingId = jsonScalar(db.json("insert into pending_orders (chat_id) values ($1::int) on conflict (chat_id) do update " +
            "set created_at = pending_orders.created_at returning id::text", [chatRowId.toString()]))
        db.query("delete from pending_order_items where pending_order_id = $1::int", [pendingId])
        for (line in lines) {
            db.query("insert into pending_order_items (pending_order_id, part_name, brand, article, order_quantity, part_price, " +
                "vendor_price, list_price) values ($1::int, nullif($2, ''), nullif($3, ''), nullif($4, ''), $5::int, $6::numeric, " +
                "$7::numeric, $8::numeric)", [pendingId, line.partName, line.brand, line.article, line.orderQuantity.toString(),
                line.partPrice.toString(), line.vendorPartPrice.toString(), line.listPartPrice.map { p: Float64 => p.toString() }])
        }
        ()
    }
}

public class PendingOrder {
    public PendingOrder(public let id: Int64, public let phone: String, public let lines: Array<OrderLine>) {}
}

public func readPendingOrder(db: Db, chatRowId: Int64): ?PendingOrder {
    let row = db.json("select jsonb_build_object('id', p.id, 'phone', p.pending_phone, 'items', coalesce((select " +
        "jsonb_agg(to_jsonb(i) order by i.id) from pending_order_items i where i.pending_order_id = p.id), '[]'))::text " +
        "from pending_orders p where p.chat_id = $1::int", [chatRowId.toString()]) as JsonObject ?? return None
    Some(PendingOrder(Int64.parse(jsonScalar(row.get("id"))), jsonText(row, "phone"), jsonObjects(row.get("items")) |>
        map { item: JsonObject =>
            let line = OrderLine()
            line.partName = jsonText(item, "part_name")
            line.brand = jsonText(item, "brand")
            line.article = jsonText(item, "article")
            line.orderQuantity = Int64.tryParse(jsonScalar(item.get("order_quantity"))) ?? 1
            line.partPrice = optionalNumber(item.get("part_price")) ?? 0.0
            line.vendorPartPrice = optionalNumber(item.get("vendor_price")) ?? 0.0
            line.listPartPrice = optionalNumber(item.get("list_price"))
            line
        } |> collectArray))
}

public func rememberPendingPhone(db: Db, pendingId: Int64, phone: String): Unit {
    db.query("update pending_orders set pending_phone = $2, pending_phone_requested_at = now() where id = $1::int",
        [pendingId.toString(), phone])
    ()
}

public func orderAccountFor(db: Db, phone: String, chatId: String): Int64 {
    match (db.json("select id::text from users where phone = $1", [phone])) {
        case found: JsonString => Int64.parse(found.getValue())
        case found: JsonInt => found.getValue()
        case _ => Int64.parse(jsonScalar(db.json("insert into users (phone, name, is_verified, chat_source, chat_external_id) " +
            "values ($1, 'Website customer', true, 'website', $2) on conflict (chat_source, chat_external_id) do update set " +
            "phone = excluded.phone, is_verified = true, updated_at = now() returning id::text", [phone, chatId])))
    }
}

public func orderSuccessResult(orderId: Int64, lineCount: Int64, summary: RepairDiscountSummary, afterOtp: Bool,
    visit!: ?VisitOffer = None): JsonObject {
    let head = if (afterOtp) {
        "Order ${orderId} created for ${lineCount} part(s). Confirm it to the customer with the order id. "
    } else {
        "Successfully ordered ${lineCount} part(s) and OrderId ${orderId}! "
    }
    let tail = if (visit.isSome()) {
        "The customer ALREADY has a booked visit this part can be fitted at, and the question offering it is already printed " +
            "below your reply. Do NOT ask them to book an appointment, do not name a date or a time, and do not repeat the " +
            "question. Reply with at most one short line confirming the order."
    } else if (summary.applied) {
        "The customer confirmed the repair will be done in our service, so this order was quoted with the discount. Confirm " +
            "it using the `quote` block verbatim -- never retype the numbers -- and then ask (in Russian) to book the " +
            "appointment. Booking it is the next step, not an optional extra: ask for the day and time now. Do NOT promise " +
            "them a link to their account -- it is sent automatically once the appointment is booked."
    } else {
        "After confirming this to the customer, ask (in Russian) if they want to book a repair-work appointment to install " +
            "what they just ordered -- remind them the repair service is right across the road from the parts shop, so they " +
            "can do both in one visit, and that parts bought here come with a discount when the repair is done in our own " +
            "service. Never name a percentage yourself."
    }
    let result = jsonOf([("status", JsonString("success")), ("message", JsonString(head + tail)), ("orderId", JsonInt(orderId))])
    if (summary.applied) {
        result.put("repairDiscountPercent", JsonFloat(summary.percent))
        result.put("quote", JsonString(formatRepairDiscountBlock(summary)))
    }
    if (let Some(offer) <- visit) {
        result.put("visitProposal", JsonString(offer.proposal))
        result.put("visitTag", JsonString(offer.tag))
    }
    result
}

public func orderTools(): Array<JsonObject> {
    JsonValue.fromStr("""
[{"type": "function", "function": {"name": "order_parts",
  "description": "Trigger when user wants to order, buy, purchase, take, reserve, or confirm ANY part from the analogs list. Also trigger when user mentions a brand name from the search results (e.g., 'CTR', 'the CTR one', 'Mann'). Use this for any purchase intent expression.",
  "parameters": {"type": "object", "properties": {"partNumbers": {"type": "array", "items": {"type": "object", "properties": {
    "partName": {"type": "string", "description": "Exact part name from the analogs list shown to user (from chat history)"},
    "brand": {"type": "string", "description": "OPTIONAL. Only when the customer themselves named a maker (e.g. 'тот CTR', after a brand reveal). The offer list does not print brands, so you usually have none -- omit it then. NEVER invent one from the part name: in 'Стойка амортизационная передняя R' the R is the side, not a brand."},
    "orderQuantity": {"type": "number", "minimum": 1, "description": "Quantity user wants (default 1 if not specified)"},
    "partPrice": {"type": "number", "description": "Price from the analogs list for this brand/part"}},
    "required": ["orderQuantity", "partName", "partPrice"]}, "description": "Array of parts user wants to order from the shown analogs"}},
   "required": ["partNumbers"]}}},
 {"type": "function", "function": {"name": "submit_contact_phone",
  "description": "Website checkout only. Call this once the customer gives their phone number after an order or booking reported status 'needs_phone'. Sends a 6-digit SMS code.",
  "parameters": {"type": "object", "properties": {"phone": {"type": "string", "description": "The phone number exactly as the customer gave it, including the country code if present."}}, "required": ["phone"]}}},
 {"type": "function", "function": {"name": "verify_contact_code",
  "description": "Website checkout only. Call this with the 6-digit code the customer received by SMS after submit_contact_phone. On success the saved order is created and an order id is returned.",
  "parameters": {"type": "object", "properties": {"code": {"type": "string", "description": "The 6-digit verification code the customer typed."}}, "required": ["code"]}}}]
""").asArray().getItems() |> map { tool: JsonValue => tool.asObject() } |> collectArray
}
