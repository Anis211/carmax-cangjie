package carmax_server.services

import std.collection.*
import std.convert.*
import std.regex.*
import std.unicode.*
import stdx.encoding.hex.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

public let CART_TOOLS = ["add_to_cart", "review_cart", "remove_from_cart", "restore_to_cart", "checkout_cart"]
public const ASK_MORE_PARTS_TOOL = "ask_more_parts"
let CONFIRMATION_TTL = Duration.minute * 30
const MAX_PICK_QUANTITY = 99
const MAX_SHORT_ANSWER = 40
const MAX_COMPANIONS_OFFERED = 5
const COMPANIONS_OFFERED_SECONDS = 7 * 24 * 60 * 60
public let MORE_PARTS_TAG = "[SYSTEM_META: more_parts_prompt]"
public let MORE_PARTS_QUESTION = "Нужно что-то ещё? Если нет — напишите «это всё», и я оформлю заказ."
public let CART_CONFIRM_QUESTION = "Подтверждаете оформление заказа?"
let SET_QUANTITY_QUESTION = "Сколько штук положить в заказ?"
let COMPANIONS_QUESTION = "Подобрать и добавить их в заказ?"
let COMPANIONS_YES_REPLY = "Да, подобрать"
let COMPANIONS_NO_REPLY = "Нет, не нужно"
let KIT_ACK_REPLY = "Понятно"
let KIT_INCLUDED_NOTE = "Всё нужное для установки уже есть в комплекте выбранной детали."
let REPAIR_SHOP_COMPANIONS_NOTE = "Их подберут и поставят в нашем сервисе при ремонте — отдельно заказывать не нужно."
let KIT_ACK_TAG = "[SYSTEM_META: part_kit_ack=\"1\"]"
let SET_QUANTITY_TAG = Regex("\\[SYSTEM_META:\\s*part_set_quantity=\"[0-9a-f]*\"\\]")
let COMPANIONS_TAG = Regex("\\[SYSTEM_META:\\s*part_companions=\"[0-9a-f]*\"\\]")
let SUBSTITUTION_TAG = Regex("\\[SYSTEM_META:\\s*part_substitution=\"[0-9a-f]*\"\\]")
const MAX_REMEMBERED_REMOVALS = 10
let OPEN_QUEUE_STATUSES = ["pending", "searched", "awaiting_detail"]
let SAFETY_AXLE_PAIR = Regex("амортиз|пружин|тормозн${LETTER}*\\s+диск|диск${LETTER}*\\s+тормоз|барабан|колодк")
let LEFT_SIDE = Regex("(?:^|\\s)(?:лев${LETTER}*|слева|left)(?:$|\\s)")
let RIGHT_SIDE = Regex("(?:^|\\s)(?:прав${LETTER}*|справа|right)(?:$|\\s)")
let BOTH_SIDES = Regex("(?:^|\\s)(?:обе|оба|обеих|обоих|обеими|обоими|весь\\s+комплект|все\\s+четыре|both|all)(?:$|\\s)")
let WHOLE_SET = Regex("(?:^|[^a-z0-9а-яё])(?:комплект${LETTER}*|все${LETTER}*|вс(?:е|ё)|весь|полн${LETTER}*|да)(?:$|[^a-zа-яё])")
let BARE_NUMBER = Regex("^\\s*\\d{1,2}\\s*(?:\\.|!)?\\s*$")
let ONE_PIECE = Regex("^(?:одн(?:у|а|и)|одна штука|одну штуку)\\s*(?:\\.|!)?$")
let UNIT_QUANTITY = Regex("\\d{1,2}\\s*(?:шт\\.?|штук(?:и|а)?|pcs?\\.?|pieces?|ед\\.?)")
let MULTIPLIER_QUANTITY = Regex("(?:^|\\s)(?:x|×|х)\\s*\\d{1,2}(?:\\s|$)")
let QUANTITY_WORDS = HashMap<String, Int64>([("один", 1), ("одну", 1), ("одна", 1), ("два", 2), ("две", 2), ("двух", 2),
    ("три", 3), ("трех", 3), ("четыре", 4), ("пять", 5), ("one", 1), ("two", 2), ("three", 3), ("four", 4), ("five", 5),
    ("pair", 2), ("пара", 2), ("пары", 2)])
let CART_EDIT = Regex("убер${LETTER}*|убрат(?:ь|и)|удал${LETTER}*|исключ${LETTER}*|сним${LETTER}*|снят(?:ь|и)|лишн${LETTER}*|" +
    "уменьш${LETTER}*|шығар${LETTER}*|алып\\s+таста${LETTER}*|(?:только|лишь|оставь(?:те)?|хватит|достаточно)\\s+(?:и\\s+)?" +
    "(?:один|одну|одно|одного|одной|1)(?:$|[^a-zа-яё0-9])|(?:^|[^a-z])(?:remove|delete|drop|take\\s+off|get\\s+rid\\s+of)(?:$|[^a-z])|" +
    "(?:^|[^a-z])(?:only|just)\\s+(?:need\\s+|want\\s+|require\\s+|take\\s+)?one(?:$|[^a-z])")
let MORE_STILL_NEEDED = Regex("ещ(?:е|ё)\\s+нуж|ещ(?:е|ё)\\s+над")
let DONE_ADDING = Regex("(?:^|\\s|,|\\.|!)(?:это\\s+вс(?:е|ё)|вс(?:е|ё)|больше\\s+ничего|ничего|не\\s+нужн${LETTER}*|не\\s+надо|хватит|" +
    "достаточно|болды|керек\\s+емес|that'?s\\s+(?:it|all)|nothing(?:\\s+else)?|no\\s+more)(?:$|\\s|,|\\.|!)")
let ENDS_LIST = Regex("(?:^|[^a-zа-яё])(?:вс(?:е|ё)|больше|ничего|оформ${LETTER}*)(?:$|[^a-zа-яё])")
let NOT_WANTED = Regex("(?:^|[^a-zа-яё])(?:не\\s+нужн${LETTER}*|не\\s+надо|не\\s+добав${LETTER}*|без\\s+них)")
let PICK_MORE = Regex("(?:^|[^a-zа-яё])(?:подбер|добав)")
let ACKNOWLEDGED = Regex("^(?:понятно|ясно|ок(?:ей)?|ok|хорошо|спасибо|принято)(?:$|[^a-zа-яё])")

public class QueueItem {
    public QueueItem(public let id: Int64, public let position: Int64, public let query: String, public let status: String) {}

    public var searchedArticle = ""
    public var detailQuestion = ""
    public var detailAsks = 0
}

public class PartQueue {
    public PartQueue(public let id: Int64, public let items: Array<QueueItem>) {}

    public var listed = true

    public func nextPending(): ?QueueItem {
        items |> filter { item: QueueItem => item.status == "pending" } |> first
    }

    public func parked(): Array<QueueItem> {
        items |> filter { item: QueueItem => item.status == "awaiting_detail" } |> collectArray
    }

    public func findOpen(query: String): ?QueueItem {
        let key = normalizeQueueQuery(query)
        if (key == "") {
            return None
        }
        items |> filter { item: QueueItem => OPEN_QUEUE_STATUSES.contains(item.status) && normalizeQueueQuery(item.query) == key } |>
            first
    }

    public prop total: Int64 {
        get() { items.size }
    }

    public func current(): ?QueueItem {
        items |> filter { item: QueueItem => OPEN_QUEUE_STATUSES.contains(item.status) } |> first
    }

    public func open(): Array<QueueItem> {
        items |> filter { item: QueueItem => OPEN_QUEUE_STATUSES.contains(item.status) } |> collectArray
    }
}

public class CartItem {
    public var id = 0
    public var queueItemId: ?Int64 = None
    public var partName = ""
    public var brand = ""
    public var article = ""
    public var oemNumber = ""
    public var orderQuantity = 1
    public var partPrice = 0.0
    public var vendorPartPrice = 0.0
    public var listPartPrice: ?Float64 = None
    public var source = ""
    public var deliveryLabel = ""

    func identity(): String {
        if (article != "") { "a:${article.toAsciiLower()}" } else { "n:${lower(brand)}|${lower(partName)}" }
    }
}

public class Cart {
    public Cart(public let id: Int64, public let status: String, public let items: Array<CartItem>, public let createdAt: String,
        public let confirmationAgeSeconds: ?Int64) {}

    public prop itemCount: Int64 {
        get() { items.size }
    }

    public prop total: Float64 {
        get() { items |> fold(0.0) { sum: Float64, item: CartItem => sum + item.partPrice * Float64(item.orderQuantity) } }
    }

    public func confirmable(): Bool {
        status == "awaiting_confirmation" && itemCount > 0 &&
            (confirmationAgeSeconds.map { age: Int64 => age <= CONFIRMATION_TTL.toSeconds() } ?? false)
    }
}

func optionalNumber(value: ?JsonValue): ?Float64 {
    let price = numeric(value ?? JsonNull())
    if (price.isNaN()) { None } else { price }
}

public func normalizeQueueQuery(query: String): String {
    String.join(String(lowerRunes(query) |> map { rune: Rune => if (rune.isLetter() || rune.isNumber()) { rune } else { r' ' } } |>
        collectArray).split(" ", removeEmpty: true), delimiter: " ")
}

public func getPartQueue(db: Db, chatRowId: Int64): ?PartQueue {
    let found = db.json("select jsonb_build_object('id', q.id, 'listed', q.listed, 'items', coalesce((select jsonb_agg(" +
        "jsonb_build_object('id', i.id, 'position', i.position, 'query', i.query, 'status', i.status, 'searchedArticle', " +
        "i.searched_article, 'detailQuestion', i.detail_question, 'detailAsks', i.detail_asks) order by i.position) " +
        "from part_search_queue_items i where i.queue_id = q.id), '[]'))::text from part_search_queues q " +
        "where q.chat_id = $1::int and q.status = 'active'", [chatRowId.toString()])
    let row = found as JsonObject ?? return None
    let queue = PartQueue(Int64.parse(jsonScalar(row.get("id"))), jsonObjects(row.get("items")) |> map { item: JsonObject =>
        let entry = QueueItem(Int64.parse(jsonScalar(item.get("id"))), Int64.parse(jsonScalar(item.get("position"))),
            jsonText(item, "query"), jsonText(item, "status"))
        entry.searchedArticle = jsonText(item, "searchedArticle")
        entry.detailQuestion = jsonText(item, "detailQuestion")
        entry.detailAsks = Int64.tryParse(jsonScalar(item.get("detailAsks"))) ?? 0
        entry
    } |> collectArray)
    queue.listed = jsonTruthy(row.get("listed"))
    queue
}

public class QueueEntry {
    public QueueEntry(public let query: String, public let question!: String = "") {}
}

public func addPartQueueItems(db: Db, chatRowId: Int64, entries: Array<QueueEntry>, listed!: Bool = true): ?PartQueue {
    let wanted = entries |> filter { entry: QueueEntry => entry.query.trimAscii() != "" } |> collectArray
    if (wanted.isEmpty()) {
        return getPartQueue(db, chatRowId)
    }
    let queue = match (getPartQueue(db, chatRowId)) {
        case Some(found) => found
        case None =>
            db.query("delete from part_search_queues where chat_id = $1::int", [chatRowId.toString()])
            let id = db.query("insert into part_search_queues (chat_id, listed) values ($1::int, $2::boolean) returning id::text",
                [chatRowId.toString(), listed.toString()])[0] ?? ""
            let fresh = PartQueue(Int64.parse(id), [])
            fresh.listed = listed
            fresh
    }
    let open = HashSet<String>(queue.open() |> map { item: QueueItem => normalizeQueueQuery(item.query) } |> collectArray)
    let accepted = ArrayList<QueueEntry>()
    for (entry in wanted where accepted.size < max(0, MAX_QUEUED_PARTS - queue.total)) {
        let key = normalizeQueueQuery(entry.query)
        if (key != "" && open.add(key)) {
            accepted.add(entry)
        }
    }
    let start = (queue.items |> fold(-1) { top: Int64, item: QueueItem => max(top, item.position) }) + 1
    for (i in 0..accepted.size) {
        let parked = accepted[i].question.trimAscii() != ""
        db.query("insert into part_search_queue_items (queue_id, position, query, status, detail_question, detail_asks) " +
            "values ($1::int, $2::int, $3, $4, $5, $6::int)", [queue.id.toString(), (start + i).toString(),
            accepted[i].query.trimAscii(), if (parked) { "awaiting_detail" } else { "pending" },
            if (parked) { Some(accepted[i].question.trimAscii()) } else { None<String> }, if (parked) { "1" } else { "0" }])
    }
    if (queue.total + accepted.size >= 2 && !queue.listed) {
        db.query("update part_search_queues set listed = true, updated_at = now() where id = $1::int", [queue.id.toString()])
    }
    getPartQueue(db, chatRowId)
}

public func parkQueueItem(db: Db, itemId: Int64, question: String): Unit {
    db.query("update part_search_queue_items set status = 'awaiting_detail', detail_question = nullif($2, ''), detail_asks = 1, " +
        "updated_at = now() where id = $1::int", [itemId.toString(), question.trimAscii()])
    ()
}

public func markQueueItemReasked(db: Db, itemId: Int64): Unit {
    db.query("update part_search_queue_items set detail_asks = 2, updated_at = now() where id = $1::int", [itemId.toString()])
    ()
}

public func cancelPartQueue(db: Db, chatRowId: Int64): Unit {
    db.query("update part_search_queues set status = 'cancelled', updated_at = now() where chat_id = $1::int and status = 'active'",
        [chatRowId.toString()])
    ()
}

public func startPartQueue(db: Db, chatRowId: Int64, queries: Array<String>): ?PartQueue {
    let cleaned = queries |> map { query: String => query.trimAscii() } |> filter { query: String => query != "" } |> collectArray
    if (cleaned.isEmpty()) {
        return None
    }
    db.transaction<Unit> {
        db.query("delete from part_search_queues where chat_id = $1::int", [chatRowId.toString()])
        let queueId = db.query("insert into part_search_queues (chat_id) values ($1::int) returning id::text",
            [chatRowId.toString()])[0] ?? ""
        db.query("insert into part_search_queue_items (queue_id, position, query) select $1::int, q.ordinality - 1, q.value " +
            "from jsonb_array_elements_text($2::jsonb) with ordinality as q", [queueId,
            JsonArray(cleaned |> map { query: String => (JsonString(query) as JsonValue).getOrThrow() } |> collectArrayList).toString()])
        ()
    }
    getPartQueue(db, chatRowId)
}

public func appendToPartQueue(db: Db, chatRowId: Int64, queries: Array<String>): ?PartQueue {
    let queue = getPartQueue(db, chatRowId) ?? return startPartQueue(db, chatRowId, queries)
    let known = HashSet<String>(queue.items |> map { item: QueueItem => normalizeQueueQuery(item.query) } |> collectArray)
    addPartQueueItems(db, chatRowId, queries |> filter { query: String => !known.contains(normalizeQueueQuery(query)) } |>
        map { query: String => QueueEntry(query) } |> collectArray)
}

public func setQueueItemStatus(db: Db, itemId: Int64, status: String, searchedArticle!: ?String = None): Unit {
    db.query("update part_search_queue_items set status = $2, searched_article = coalesce($3, searched_article), " +
        "updated_at = now() where id = $1::int", [itemId.toString(), status, searchedArticle])
    ()
}

public func renameQueueItem(db: Db, itemId: Int64, query: String): Unit {
    db.query("update part_search_queue_items set query = $2, status = 'pending', detail_question = null, detail_asks = 0, " +
        "updated_at = now() where id = $1::int",
        [itemId.toString(), query])
    ()
}

public func completeQueueIfExhausted(db: Db, chatRowId: Int64): Unit {
    if (let Some(queue) <- getPartQueue(db, chatRowId)) {
        if (queue.current().isNone()) {
            db.query("update part_search_queues set status = 'completed', updated_at = now() where id = $1::int",
                [queue.id.toString()])
        }
    }
}

public func getCart(db: Db, chatRowId: Int64): ?Cart {
    let found = db.json("select jsonb_build_object('id', c.id, 'status', c.status, 'created_at', c.created_at, " +
        "'confirmation_age', extract(epoch from now() - c.confirmation_requested_at)::bigint, 'items', " +
        "coalesce((select jsonb_agg(to_jsonb(i) order by i.id) from part_cart_items i where i.chat_id = c.chat_id), '[]'))::text " +
        "from part_carts c where c.chat_id = $1::int", [chatRowId.toString()])
    let row = found as JsonObject ?? return None
    let items = jsonObjects(row.get("items")) |> map { item: JsonObject => cartItemFromRow(item) } |> collectArray
    Some(Cart(Int64.parse(jsonScalar(row.get("id"))), jsonText(row, "status"), items, jsonScalar(row.get("created_at")),
        Int64.tryParse(jsonScalar(row.get("confirmation_age")))))
}

func cartItemFromRow(item: JsonObject): CartItem {
    let line = CartItem()
    line.id = Int64.tryParse(jsonScalar(item.get("id"))) ?? 0
    line.queueItemId = Int64.tryParse(jsonScalar(item.get("queue_item_id")))
    line.partName = jsonText(item, "part_name")
    line.brand = jsonText(item, "brand")
    line.article = jsonText(item, "article")
    line.oemNumber = jsonText(item, "oem_number")
    line.orderQuantity = Int64.tryParse(jsonScalar(item.get("order_quantity"))) ?? 1
    line.partPrice = optionalNumber(item.get("part_price")) ?? 0.0
    line.vendorPartPrice = optionalNumber(item.get("vendor_price")) ?? line.partPrice
    line.listPartPrice = optionalNumber(item.get("list_price"))
    line.source = jsonText(item, "source")
    line.deliveryLabel = jsonText(item, "delivery_label")
    line
}

func setCartStatus(db: Db, chatRowId: Int64, status: String): Unit {
    db.query("insert into part_carts (chat_id, status, confirmation_requested_at) values ($1::int, $2, " +
        "case when $2 = 'awaiting_confirmation' then now() end) on conflict (chat_id) do update set status = $2, " +
        "confirmation_requested_at = case when $2 = 'awaiting_confirmation' then now() end, " +
        "confirmed_at = case when $2 = 'confirmed' then now() end, updated_at = now()", [chatRowId.toString(), status])
    ()
}

public func addCartItems(db: Db, chatRowId: Int64, items: Array<CartItem>): ?Cart {
    if (items.isEmpty()) {
        return getCart(db, chatRowId)
    }
    db.transaction<Unit> {
        setCartStatus(db, chatRowId, "open")
        let wanted = HashSet<String>(items |> map { item: CartItem => item.identity() } |> collectArray)
        for (existing in (getCart(db, chatRowId)?.items ?? []) where wanted.contains(existing.identity())) {
            db.query("delete from part_cart_items where id = $1::int", [existing.id.toString()])
        }
        for (item in items) {
            db.query("insert into part_cart_items (chat_id, queue_item_id, part_name, brand, article, oem_number, order_quantity, " +
                "part_price, vendor_price, list_price, source, delivery_label) values ($1::int, $2::int, nullif($3, ''), " +
                "nullif($4, ''), nullif($5, ''), nullif($6, ''), $7::int, round($8::numeric, 2), round($9::numeric, 2), " +
                "round($10::numeric, 2), nullif($11, ''), nullif($12, ''))", [chatRowId.toString(),
                item.queueItemId.map { id: Int64 => id.toString() }, item.partName, item.brand, item.article, item.oemNumber,
                max(1, item.orderQuantity).toString(), item.partPrice.toString(), item.vendorPartPrice.toString(),
                item.listPartPrice.map { p: Float64 => p.toString() }, item.source, item.deliveryLabel])
        }
        ()
    }
    getCart(db, chatRowId)
}

public func removeCartItem(db: Db, chatRowId: Int64, itemId: Int64): ?Cart {
    try {
        db.query("insert into part_cart_removals (cart_id, part_name, brand, article, snapshot) select c.id, i.part_name, " +
            "i.brand, i.article, to_jsonb(i) - 'id' from part_cart_items i join part_carts c on c.chat_id = i.chat_id " +
            "where i.chat_id = $1::int and i.id = $2::int", [chatRowId.toString(), itemId.toString()])
        db.query("delete from part_cart_removals where id in (select r.id from part_cart_removals r join part_carts c " +
            "on c.id = r.cart_id where c.chat_id = $1::int order by r.removed_at desc, r.id desc offset $2::int)",
            [chatRowId.toString(), MAX_REMEMBERED_REMOVALS.toString()])
    } catch (e: Exception) {
        println("[PartCart] removal snapshot failed (${e.message})")
    }
    db.query("delete from part_cart_items where chat_id = $1::int and id = $2::int", [chatRowId.toString(), itemId.toString()])
    setCartStatus(db, chatRowId, "open")
    getCart(db, chatRowId)
}


public class CartRemoval {
    public CartRemoval(public let id: Int64, public let partName: String, public let brand: String, public let article: String,
        public let item: CartItem) {}

    public func label(): String {
        "${brand} ${partName}".trimAscii()
    }
}

public func getCartRemovals(db: Db, chatRowId: Int64): Array<CartRemoval> {
    let rows = db.json("select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'part_name', r.part_name, 'brand', r.brand, " +
        "'article', r.article, 'snapshot', r.snapshot) order by r.removed_at desc, r.id desc), '[]')::text from " +
        "(select r.* from part_cart_removals r join part_carts c on c.id = r.cart_id where c.chat_id = $1::int " +
        "order by r.removed_at desc, r.id desc limit $2::int) r", [chatRowId.toString(), MAX_REMEMBERED_REMOVALS.toString()])
    jsonObjects(rows) |> map { row: JsonObject =>
        CartRemoval(Int64.parse(jsonScalar(row.get("id"))), jsonText(row, "part_name"), jsonText(row, "brand"),
            jsonText(row, "article"), cartItemFromRow((row.get("snapshot") ?? JsonObject()) as JsonObject ?? JsonObject()))
    } |> collectArray
}

let RESTORE_REQUEST_WORDS = HashSet<String>(["обратно", "назад", "верни", "верните", "вернуть", "восстанови", "восстановите",
    "добавь", "добавьте", "добавить", "положи", "положите", "корзину", "корзина", "корзине", "корзины", "заказ", "список",
    "пожалуйста", "back", "restore", "add", "put", "the", "cart", "please"])
let MIN_RESTORE_WORD = 3
let RESTORE_STEM = 4

public func matchCartRemoval(removals: Array<CartRemoval>, query: String): ?CartRemoval {
    let text = normalizeQueueQuery(query)
    if (text == "" || removals.isEmpty()) {
        return None
    }
    let exact = removals |> filter { row: CartRemoval => row.article != "" && normalizeQueueQuery(row.article) == text } |>
        collectArray
    if (exact.size == 1) {
        return exact[0]
    }
    let words = text.split(" ") |> filter { word: String => word.toRuneArray().size >= MIN_RESTORE_WORD &&
        !RESTORE_REQUEST_WORDS.contains(word) } |> collectArray
    if (words.isEmpty()) {
        return None
    }
    let hits = removals |> filter { row: CartRemoval =>
        let stems = normalizeQueueQuery("${row.partName} ${row.brand} ${row.article}").split(" ", removeEmpty: true)
        words |> any { word: String => stems |> any { stem: String =>
            let a = word.toRuneArray()
            let b = stem.toRuneArray()
            let n = min(RESTORE_STEM, min(a.size, b.size))
            n >= MIN_RESTORE_WORD && a[..n] == b[..n]
        } }
    } |> collectArray
    if (hits.size == 1) { hits[0] } else { None }
}

public func restoreCartItem(db: Db, chatRowId: Int64, removal: CartRemoval): ?Cart {
    let cart = addCartItems(db, chatRowId, [removal.item])
    db.query("delete from part_cart_removals where id = $1::int", [removal.id.toString()])
    cart
}

public func requestCartConfirmation(db: Db, chatRowId: Int64): ?Cart {
    setCartStatus(db, chatRowId, "awaiting_confirmation")
    getCart(db, chatRowId)
}

public func reopenCart(db: Db, chatRowId: Int64): ?Cart {
    setCartStatus(db, chatRowId, "open")
    getCart(db, chatRowId)
}

public func formatCartSummary(cart: Cart, discountPercent: Float64): String {
    if (cart.items.isEmpty()) {
        return ""
    }
    let summary = summarizeRepairDiscount(cart.items |> map { item: CartItem => PriceLine(item.partPrice, item.orderQuantity) } |>
        collectArray, percent: discountPercent)
    let rate = if (summary.applied) { summary.percent } else { 0.0 }
    let lines = (0..cart.items.size) |> map { i: Int64 =>
        let item = cart.items[i]
        if (item.source == "special_order") {
            return "${i + 1}) ${item.partName}".trimAscii() + "\n   ${SPECIAL_ORDER_PRICE_NOTE}"
        }
        let quantity = max(1, item.orderQuantity)
        let lineTotal = item.partPrice * Float64(quantity)
        let struck = match (referencePriceFor(item.partPrice, percent: rate)) {
            case Some(reference) => "${strikeThrough("${formatDiscountMoney(reference * Float64(quantity))} ₸")} "
            case None => ""
        }
        let city = cityFromPlace(item.deliveryLabel)
        "${i + 1}) ${item.partName}".trimAscii() + (if (quantity > 1) { " × ${quantity}" } else { "" }) +
            "\n   ${struck}${formatDiscountMoney(lineTotal)} ₸" + (if (city == "") { "" } else { " — ${city}" })
    } |> collectArray
    let totals = if (summary.applied) {
        formatRepairDiscountBlock(summary).replace("Ваша цена:", "Итого:")
    } else {
        "Итого: ${formatDiscountMoney(cart.total)} ₸"
    }
    let specialOrders = cart.items |> filter { item: CartItem => item.source == "special_order" } |> count
    let specialNote = if (specialOrders > 0) { "\n+ под заказ: ${specialOrders} поз. — ${SPECIAL_ORDER_PRICE_NOTE}" } else { "" }
    "${String.join(lines, delimiter: "\n\n")}\n\n${totals}${specialNote}"
}

public func describeCartItem(item: CartItem): String {
    item.partName.trimAscii() + (if (item.orderQuantity > 1) { " × ${item.orderQuantity}" } else { "" })
}

public func extractQuantity(text: String): ?Int64 {
    let raw = lower(text)
    if (let Some(found) <- UNIT_QUANTITY.find(raw)) {
        return leadingDigits(raw[found.matchPosition().start..found.matchPosition().end])
    }
    if (let Some(found) <- MULTIPLIER_QUANTITY.find(raw)) {
        return leadingDigits(raw[found.matchPosition().start..found.matchPosition().end])
    }
    let words = letterRuns(raw.replace("ё", "е"), digits: true)
    for (i in 0..words.size) {
        if (let Some(value) <- QUANTITY_WORDS.get(words[i])) {
            let follower = if (i + 1 < words.size) { words[i + 1] } else { "" }
            if (follower.startsWith("шт") || follower.startsWith("pcs") || follower.startsWith("pieces") ||
                follower.startsWith("комплект")) {
                return value
            }
        }
    }
    None
}

func clampQuantity(value: Int64): Int64 {
    min(MAX_PICK_QUANTITY, max(1, value))
}

func leadingDigits(text: String): ?Int64 {
    let digits = text.toRuneArray() |> filter { r: Rune => r.isAsciiNumber() } |> collectArray
    if (digits.isEmpty()) { None } else { clampQuantity(Int64.parse(String(digits))) }
}

public func isCartEditIntent(text: String): Bool {
    CART_EDIT.find(lower(text)).isSome()
}

let RESTORE_VERBS = phrases(["обратно", "верни", "верните", "вернуть", "вернись", "вернесь", "назад", "восстанови", "восстановите",
    "восстановить", "put back", "put it back", "put them back", "add back", "add it back", "add them back", "restore"])
let KEEP_VERBS = phrases(["оставь", "оставьте", "оставим", "оставить", "не убирай", "не убирайте", "не удаляй", "не удаляйте",
    "не трогай", "не трогайте", "keep", "leave it", "leave them"])
let ONLY_ONE = Regex("(?:только|лишь|оставь(?:те)?|хватит|достаточно)\\s+(?:и\\s+)?(?:один|одну|одно|одного|одной|1)(?:$|[^a-zа-яё0-9])")
let MIN_KEPT_WORD = 4

public func isCartRestoreIntent(text: String): Bool {
    findPhrase(lowerRunes(text), RESTORE_VERBS).isSome()
}

public func namesKeptPart(text: String, partName: String): Bool {
    let words = lower(partName).split(" ") |> map { word: String => normalizeQueueQuery(word) } |>
        filter { word: String => word.toRuneArray().size >= MIN_KEPT_WORD } |> collectArray
    if (words.isEmpty()) {
        return false
    }
    for (clause in keepClauses(text)) {
        if (findPhrase(lowerRunes(clause), KEEP_VERBS).isNone() || ONLY_ONE.find(lower(clause)).isSome()) {
            continue
        }
        let haystack = lower(clause)
        if (words |> any { word: String => haystack.contains(String(word.toRuneArray()[..MIN_KEPT_WORD])) }) {
            return true
        }
    }
    false
}

func keepClauses(text: String): Array<String> {
    let clauses = ArrayList<String>()
    for (piece in text.split(",") |> flatMap { part: String => part.split(";") }) {
        let current = ArrayList<String>()
        for (word in piece.split(" ")) {
            if (["а", "но", "but"].contains(lower(word).trimAscii())) {
                clauses.add(String.join(current.toArray(), delimiter: " "))
                current.clear()
            } else {
                current.add(word)
            }
        }
        clauses.add(String.join(current.toArray(), delimiter: " "))
    }
    clauses.toArray()
}

public func isDoneAddingParts(text: String): Bool {
    let value = lower(text.trimAscii())
    if (value == "" || value.toRuneArray().size > MAX_SHORT_ANSWER || MORE_STILL_NEEDED.find(value).isSome()) {
        return false
    }
    DONE_ADDING.find(value).isSome()
}

public func namesOneSide(text: String): Bool {
    let value = lower(text)
    if (BOTH_SIDES.find(value).isSome()) {
        return false
    }
    LEFT_SIDE.find(value).isSome() != RIGHT_SIDE.find(value).isSome()
}

public func setSizeForRequest(set: ?PartSet, request: String, partName: String): ?PartSet {
    let found = set ?? return None
    if (found.count != 2 || !namesOneSide(request)) {
        return found
    }
    if (SAFETY_AXLE_PAIR.find(lower("${request} ${partName}")).isSome()) { found } else { None }
}

public func buildSetQuantityQuestion(partName: String, count: Int64, note: String): String {
    let head = if (note != "") { note } else { "«${partName}» обычно меняют комплектом — ${count} шт." }
    "${head}\n\n${SET_QUANTITY_QUESTION} Обычно берут ${count} шт."
}

public func parseSetQuantityAnswer(text: String, recommended: Int64): ?Int64 {
    let raw = lower(text.trimAscii())
    if (raw == "") {
        return None
    }
    if (let Some(quantity) <- extractQuantity(raw)) {
        return quantity
    }
    if (BARE_NUMBER.find(raw).isSome()) {
        let value = leadingDigits(raw) ?? return None
        return if (value >= 1 && value <= MAX_PICK_QUANTITY) { value } else { None }
    }
    if (ONE_PIECE.find(raw).isSome()) {
        return 1
    }
    if (WHOLE_SET.find(raw).isSome() && raw.toRuneArray().size <= MAX_SHORT_ANSWER) { recommended } else { None }
}

func metaTag(name: String, payload: JsonValue): String {
    let encoded = toHexString(payload.toString().toArray())
    "[SYSTEM_META: ${name}=\"${encoded}\"]"
}

func stringArray(values: Array<String>): JsonArray {
    JsonArray(values |> map { value: String => (JsonString(value) as JsonValue).getOrThrow() } |> collectArrayList)
}

func tagJson(message: String, pattern: Regex): ?JsonValue {
    let found = pattern.find(message) ?? return None
    let whole = message[found.matchPosition().start..found.matchPosition().end]
    let open = (whole.indexOf("\"") ?? return None) + 1
    let close = whole.lastIndexOf("\"") ?? return None
    try {
        JsonValue.fromStr(String.fromUtf8(fromHexString(whole[open..close]).getOrThrow()))
    } catch (_: Exception) {
        None
    }
}

public class SetQuantityPending {
    public SetQuantityPending(public let article: String, public let count: Int64, public let queueItemId: ?Int64,
        public let nav: String) {}

    public func tag(): String {
        metaTag("part_set_quantity", jsonObjectOf([("a", JsonString(normalizeArticle(article))), ("c", JsonInt(count)),
            ("q", queueItemId.map { id: Int64 => (JsonInt(id) as JsonValue).getOrThrow() } ?? JsonNull()), ("n", JsonString(nav))]))
    }
}

public func readSetQuantityTag(message: String): ?SetQuantityPending {
    let payload = tagJson(message, SET_QUANTITY_TAG).flatMap { value: JsonValue => value as JsonObject } ?? return None
    let count = Int64.tryParse(jsonScalar(payload.get("c"))) ?? return None
    if (jsonText(payload, "a") == "" || count < 2) {
        return None
    }
    Some(SetQuantityPending(jsonText(payload, "a"), count, Int64.tryParse(jsonScalar(payload.get("q"))), jsonText(payload, "n")))
}

public func companionsTag(names: Array<String>): String {
    metaTag("part_companions", stringArray(names))
}

public func readCompanionsTag(message: String): ?Array<String> {
    let list = tagJson(message, COMPANIONS_TAG).flatMap { value: JsonValue => value as JsonArray } ?? return None
    let names = list.getItems() |> map { item: JsonValue => jsonScalar(item).trimAscii() } |> filter { n: String => n != "" } |>
        collectArray
    if (names.isEmpty()) { None } else { names }
}

public func kitAckTag(): String {
    KIT_ACK_TAG
}

public func readKitAckTag(message: String): Bool {
    message.contains(KIT_ACK_TAG)
}

public func shopPartsTag(partName: String, items: Array<String>, vin: String): String {
    metaTag("shop_parts", jsonObjectOf([("p", JsonString(partName)), ("i", stringArray(items)), ("v", JsonString(vin))]))
}

public func substitutionTag(substitute: PartSubstitute): String {
    metaTag("part_substitution", jsonObjectOf([("from", JsonString(substitute.from)), ("to", JsonString(substitute.to)),
        ("note", JsonString(substitute.note))]))
}

public func readSubstitutionTag(message: String): ?PartSubstitute {
    let payload = tagJson(message, SUBSTITUTION_TAG).flatMap { value: JsonValue => value as JsonObject } ?? return None
    let (from, to, note) = (jsonText(payload, "from"), jsonText(payload, "to"), jsonText(payload, "note"))
    if (from == "" || to == "" || note == "") { None } else { PartSubstitute(from, to, note) }
}

public func sameSubstituteName(a: String, b: String): Bool {
    lower(collapseSpaces(a.trimAscii())) == lower(collapseSpaces(b.trimAscii()))
}

public func readCompanionsAnswer(text: String): ?String {
    let raw = text.trimAscii()
    if (raw == "") {
        return None
    }
    if (raw == COMPANIONS_YES_REPLY) {
        return "yes"
    }
    if (raw == COMPANIONS_NO_REPLY) {
        return "no"
    }
    let value = lower(raw)
    if (ENDS_LIST.find(value).isSome() && isDoneAddingParts(raw)) {
        return "done"
    }
    if (NOT_WANTED.find(value).isSome()) {
        return "no"
    }
    if (isDoneAddingParts(raw)) {
        return "done"
    }
    if (PICK_MORE.find(value).isSome()) {
        return "yes"
    }
    if (isNegative(raw)) {
        return "no"
    }
    if (isAffirmative(raw)) { "yes" } else { None }
}

public func readKitAckAnswer(text: String): ?String {
    let raw = text.trimAscii()
    if (raw == "") {
        return None
    }
    if (raw == KIT_ACK_REPLY) {
        return "ok"
    }
    if (readCompanionsAnswer(raw) == Some("done")) {
        return "done"
    }
    if (ACKNOWLEDGED.find(lower(raw)).isSome() || isAffirmative(raw)) { "ok" } else { None }
}

public class CartCompanion {
    public var inKit: ?Bool = None

    public CartCompanion(public let name: String, public let reason: String, public let forPart: String,
        public let forArticle!: String = "", public let forBrand!: String = "") {}
}

let KIT_HEDGE = "если нет в комплекте"
let KIT_MISSING_NOTE = "в комплекте выбранной детали её нет"

func withoutKitHedge(reason: String): String {
    let at = lower(reason).indexOf(KIT_HEDGE) ?? return reason.trimAscii()
    var start = at
    while (start > 0 && reason[start - 1] == b' ') {
        start--
    }
    if (start > 0 && (reason[start - 1] == b',' || reason[start - 1] == b'(')) {
        start--
    }
    var end = at + KIT_HEDGE.size
    if (end < reason.size && reason[end] == b')') {
        end++
    }
    "${reason[..start]}${reason[end..]}".trimAscii()
}

public class CompanionsMessage {
    public CompanionsMessage(public let text: String, public let pending: ?Array<String>, public let ack: Bool,
        public let shopParts: ?(String, Array<String>)) {}
}

func companionsList(companions: Array<CartCompanion>, verb: String): String {
    let lines = (0..companions.size) |> map { i: Int64 => "${i + 1}) ${companions[i].name}" +
        (if (companions[i].reason == "") { "" } else { " — ${companions[i].reason}" }) } |> collectArray
    let parts = ArrayList<String>()
    for (item in companions where item.forPart != "" && !parts.contains(item.forPart)) {
        parts.add(item.forPart)
    }
    let head = if (parts.isEmpty()) { "🔧 Для установки ${verb}:" } else {
        "🔧 Для установки (${String.join(parts.toArray(), delimiter: ", ")}) ${verb}:"
    }
    "${head}\n\n${String.join(lines, delimiter: "\n")}"
}

public func buildCompanionsMessage(companions: Array<CartCompanion>, repairAtShop: Bool): CompanionsMessage {
    let included = companions |> filter { item: CartCompanion => item.inKit == Some(true) } |> collectArray
    let needed = companions |> filter { item: CartCompanion => item.inKit != Some(true) } |> map { item: CartCompanion =>
        if (item.inKit == Some(false)) {
            CartCompanion(item.name, String.join([withoutKitHedge(item.reason), KIT_MISSING_NOTE] |>
                filter { piece: String => piece != "" } |> collectArray, delimiter: "; "), item.forPart,
                forArticle: item.forArticle, forBrand: item.forBrand)
        } else {
            item
        }
    } |> collectArray
    let blocks = ArrayList<String>()
    if (!included.isEmpty()) {
        blocks.add("✅ Уже есть в комплекте (видно на фото товара):\n" + String.join(included |> enumerate |>
            map { entry: (Int64, CartCompanion) => "${entry[0] + 1}) ${entry[1].name}" } |> collectArray, delimiter: "\n"))
    }
    let text = { last: String =>
        blocks.add(last)
        String.join(blocks.toArray(), delimiter: "\n\n")
    }
    if (needed.isEmpty()) {
        return CompanionsMessage(text(KIT_INCLUDED_NOTE), None, true, None)
    }
    if (repairAtShop) {
        let parts = ArrayList<String>()
        for (item in needed where item.forPart != "" && !parts.contains(item.forPart)) {
            parts.add(item.forPart)
        }
        return CompanionsMessage(text("${companionsList(needed, "нужны ещё")}\n\n${REPAIR_SHOP_COMPANIONS_NOTE}"), None, true,
            (if (parts.isEmpty()) { "деталь" } else { String.join(parts.toArray(), delimiter: ", ") },
                needed |> map { item: CartCompanion => item.name } |> collectArray))
    }
    CompanionsMessage(text("${companionsList(needed, "обычно нужны ещё")}\n\n${COMPANIONS_QUESTION}"),
        needed |> map { item: CartCompanion => item.name } |> collectArray, false, None)
}

func companionKey(name: String): String {
    lower(collapseSpaces(name.trimAscii())).replace("ё", "е")
}

public func companionsForCart(db: Db, vin: String, chatRowId: Int64, cart: Cart, queue: ?PartQueue): Array<CartCompanion> {
    if (!partCompanionsEnabled() || vin == "" || cart.items.isEmpty()) {
        return []
    }
    let offeredKey = "part-companions-offered:${chatRowId}:cart:${cart.id}:${cart.createdAt}"
    let offered = HashSet<String>(readAiCache(db, offeredKey).map { hit: JsonObject =>
        jsonObjects(hit.get("names")).toArray() |> map { o: JsonObject => jsonText(o, "n") } |> collectArray
    } ?? [])
    let queries = HashMap<Int64, String>((queue?.items ?? []) |> map { item: QueueItem => (item.id, item.query) } |> collectArray)
    let inCart = cart.items |> map { item: CartItem => companionKey(item.partName) } |> collectArray
    let found = ArrayList<CartCompanion>()
    for (item in cart.items) {
        let query = item.queueItemId.flatMap { id: Int64 => queries.get(id) } ?? ""
        if (query != "" && offered.contains(companionKey(query))) {
            continue
        }
        let oem = if (item.oemNumber != "") { item.oemNumber } else { item.article }
        for (companion in readPartCompanions(db, vin, oem)) {
            let key = companionKey(companion.name)
            if (offered.contains(key) || (found |> any { f: CartCompanion => companionKey(f.name) == key }) ||
                (inCart |> any { name: String => name.contains(key) || key.contains(name) })) {
                continue
            }
            found.add(CartCompanion(companion.name, companion.reason, if (query != "") { query } else { item.partName },
                forArticle: item.article, forBrand: item.brand))
        }
    }
    let chosen = found.toArray()[..min(found.size, MAX_COMPANIONS_OFFERED)]
    if (!chosen.isEmpty()) {
        let all = offered.toArray().concat(chosen |> map { c: CartCompanion => companionKey(c.name) } |> collectArray)
        writeAiCache(db, offeredKey, jsonObjectOf([("names", JsonArray(all |> map { n: String =>
            (jsonObjectOf([("n", JsonString(n))]) as JsonValue).getOrThrow() } |> collectArrayList))]),
            ttlVariable: "PART_COMPANIONS_OFFERED_TTL_SECONDS", defaultSeconds: COMPANIONS_OFFERED_SECONDS)
    }
    chosen
}

public func offerToCartItem(offer: VendorOffer, quantity: Int64, queueItemId: ?Int64, oemNumber: String): CartItem {
    let item = CartItem()
    let stock = offer.stocks.toArray() |> first
    item.queueItemId = queueItemId
    item.partName = offer.name
    item.brand = offer.brand
    item.article = offer.article
    item.oemNumber = if (offer.isOriginal && offer.article != "") { offer.article } else { oemNumber }
    item.orderQuantity = clampQuantity(quantity)
    item.partPrice = stock.map { s: Stock => numeric(s.partPrice) }.flatMap { p: Float64 => if (p.isNaN()) { None } else { p } } ?? 0.0
    item.listPartPrice = stock.flatMap { s: Stock => s.listPartPrice }
    item.vendorPartPrice = stock.flatMap { s: Stock => s.vendorPartPrice } ?? item.partPrice
    item.source = offer.source
    item.deliveryLabel = stock.map { s: Stock => s.place } ?? ""
    item
}

public func resolveQuotedPrice(searches: Array<SavedSearch>, article: String, brand: String, partName: String, quoted: Float64,
    loyaltyPercent: Float64): (Float64, ?Float64, Float64) {
    let offers = ArrayList<VendorOffer>()
    for (search in searches) {
        offers.add(all: buildClientOfferView(search.analogs, 0.0).offers)
    }
    let wantedArticle = normalizeArticle(article)
    let wantedBrand = selectionText(brand)
    let wantedName = selectionText(partName)
    var picked: ?VendorOffer = None
    if (wantedArticle != "") {
        picked = offers |> filter { o: VendorOffer => normalizeArticle(o.article) == wantedArticle } |> first
    }
    if (picked.isNone() && wantedBrand != "") {
        picked = offers |> filter { o: VendorOffer => selectionText(o.brand) == wantedBrand &&
            (wantedName == "" || selectionText(o.name) == wantedName) } |> first
    }
    if (let Some(offer) <- picked) {
        let stocks = offer.stocks.toArray()
        let byQuote = stocks |> filter { s: Stock => numeric(s.partPrice) == quoted || s.vendorPartPrice == Some(quoted) } |> first
        let chosen = if (byQuote.isSome()) { byQuote } else { stocks |> first }
        if (let Some(stock) <- chosen) {
            let listed = numeric(stock.partPrice)
            if (!listed.isNaN()) {
                let charged = discountedPrice(listed, loyaltyPercent)
                let before: ?Float64 = if (charged == listed) { None } else { listed }
                return (charged, before, stock.vendorPartPrice ?? listed)
            }
        }
    }
    (quoted, None, reverseRetailMargin(quoted) ?? quoted)
}

public func cartTools(): Array<JsonObject> {
    JsonValue.fromStr("""
[{"type": "function", "function": {"name": "add_to_cart",
  "description": "Save a part the customer picked from the analogs list WITHOUT ordering it yet. Use this whenever the customer is working through a list of several parts and chooses one — the order is placed later, once for everything. Do NOT use order_parts while a multi-part list is in progress.",
  "parameters": {"type": "object", "properties": {"items": {"type": "array", "items": {"type": "object", "properties": {
    "partName": {"type": "string", "description": "Exact part name from the analogs list shown to the customer."},
    "brand": {"type": "string", "description": "OPTIONAL. Only when the customer named a maker themselves. That list is brand-free, so you normally have none — omit it rather than reading one out of the part name (the trailing R in 'Стойка амортизационная передняя R' is the side)."},
    "article": {"type": "string", "description": "Article/part number of the chosen offer if it was shown. Strongly preferred — it is what pins the exact offer."},
    "orderQuantity": {"type": "number", "minimum": 1, "description": "Quantity (default 1)."},
    "partPrice": {"type": "number", "description": "Price shown for that offer."}},
    "required": ["partName", "orderQuantity", "partPrice"]}}}, "required": ["items"]}}},
 {"type": "function", "function": {"name": "review_cart",
  "description": "Show the customer everything they have picked so far, with the running total. Use when they ask what is in their order/cart/list.",
  "parameters": {"type": "object", "properties": {}}}},
 {"type": "function", "function": {"name": "remove_from_cart",
  "description": "Remove one line from the saved list before checkout, by its position in the last list shown to the customer (1-based).",
  "parameters": {"type": "object", "properties": {"position": {"type": "number", "minimum": 1, "description": "1-based position of the line to remove."}}, "required": ["position"]}}},
 {"type": "function", "function": {"name": "restore_to_cart",
  "description": "Put a line BACK that was removed earlier, at the price it was already quoted at. Use when the customer asks to return a part to the list — «верни радиатор», «радиатор обратно в корзину добавь», «put it back». Never search again for a part that was removed: this is how it comes back.",
  "parameters": {"type": "object", "properties": {"partName": {"type": "string", "description": "The part the customer named, in their own words. The backend matches it against the lines it removed from this cart."}}, "required": ["partName"]}}},
 {"type": "function", "function": {"name": "checkout_cart",
  "description": "Finish a multi-part order. Call with confirmed=false to read the full list and total back to the customer for approval. Call with confirmed=true ONLY after they have explicitly approved that exact list. This is what turns the saved list into a real order.",
  "parameters": {"type": "object", "properties": {"confirmed": {"type": "boolean", "description": "true only when the customer has just approved the list you read back to them."}}, "required": ["confirmed"]}}}]
""").asArray().getItems() |> map { tool: JsonValue => tool.asObject() } |> collectArray
}
