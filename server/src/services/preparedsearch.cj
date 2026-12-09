package carmax_server.services

import std.collection.*
import std.convert.*
import std.env.*
import std.sync.*
import std.time.*
import stdx.encoding.json.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

const PREPARED_CHAT_PREFIX = "9"
const PREPARED_CHAT_DIGITS = 18
const DEFAULT_PREPARE_CONCURRENCY = 3
const MAX_PREPARE_CONCURRENCY = 4
let RELEASE_CLAIM_TTL = Duration.minute * 4
let PREPARED_WAIT_MARGIN = Duration.second * 5
let PREPARE_POLL = Duration.millisecond * 100
let PREPARED_LOCK = Mutex()
let PREPARED_INFLIGHT = HashMap<Int64, Future<Bool>>()
let RELEASE_CLAIMS = HashMap<String, MonoTime>()

public class PreparedSearch {
    public var itemId: Int64 = 0
    public var vin = ""
    public var vinKind = "customer"
    public var car: ?CarContext = None
    public var repairDiscountPercent = 0.0
    public var userId: ?Int64 = None

    public func copyFor(itemId: Int64): PreparedSearch {
        let other = PreparedSearch()
        other.itemId = itemId
        other.vin = vin
        other.vinKind = vinKind
        other.car = car
        other.repairDiscountPercent = repairDiscountPercent
        other.userId = userId
        other
    }
}

public class ListStatus {
    public var total = 0
    public var position = 0
    public var query = ""
    public var awaitingPick = false
    public var headReady = false
    public var headShownElsewhere = false
    public var readyCount = 0
    public var searching = false
    public var canHop = false
}

public func describeListWhileAnswering(status: ListStatus): (String, Bool) {
    if (status.query == "") {
        return ("", false)
    }
    let place = if (status.total >= 2) { "позиция ${status.position} из ${status.total} — «${status.query}»" } else {
        "«${status.query}»"
    }
    if (status.awaitingPick) {
        ("📋 Список: ${place} ждёт вашего выбора — ответьте номером варианта.", false)
    } else if (status.headShownElsewhere) {
        ("🔎 Продолжаю подбор по списку — покажу варианты, как только они будут готовы.", false)
    } else if (status.headReady && status.canHop) {
        ("✅ Варианты готовы: ${place}. Показываю.", true)
    } else if (status.headReady) {
        ("✅ Варианты готовы: ${place}. Напишите «дальше», чтобы посмотреть.", false)
    } else if (status.searching) {
        ("🔎 Продолжаю подбор по списку: готово ${status.readyCount} из ${status.total}. Напишите «дальше», чтобы посмотреть " +
            "найденное.", false)
    } else {
        ("📋 Список ждёт: ${place}. Напишите «дальше», чтобы продолжить подбор.", false)
    }
}

public class PreparedAnswer {
    PreparedAnswer(public let chatRowId: Int64, public let text: String) {}
}

public func preparedChatIdFor(itemId: Int64): ?String {
    if (itemId <= 0) {
        return None
    }
    "${PREPARED_CHAT_PREFIX}${itemId.toString().padStart(PREPARED_CHAT_DIGITS, padding: "0")}"
}

public func isPreparedChatId(chatId: String): Bool {
    chatId.size == PREPARED_CHAT_DIGITS + 1 && chatId.startsWith(PREPARED_CHAT_PREFIX)
}

func prepareConcurrency(): Int64 {
    match (Int64.tryParse(getVariable("MAXI_PREPARE_CONCURRENCY") ?? "")) {
        case Some(value) => min(max(value, 1), MAX_PREPARE_CONCURRENCY)
        case None => DEFAULT_PREPARE_CONCURRENCY
    }
}

public func preparedSearchInFlight(itemId: Int64): ?Future<Bool> {
    synchronized(PREPARED_LOCK) {
        PREPARED_INFLIGHT.get(itemId)
    }
}

public func claimPreparedRelease(key: String): Bool {
    synchronized(PREPARED_LOCK) {
        if (let Some(since) <- RELEASE_CLAIMS.get(key)) {
            if (MonoTime.now() - since < RELEASE_CLAIM_TTL) {
                return false
            }
        }
        RELEASE_CLAIMS[key] = MonoTime.now()
        true
    }
}

public func releasePreparedClaim(key: String): Unit {
    synchronized(PREPARED_LOCK) {
        RELEASE_CLAIMS.remove(key)
    }
    ()
}

public func preparedReleaseClaimed(key: String): Bool {
    synchronized(PREPARED_LOCK) {
        RELEASE_CLAIMS.get(key).map { since: MonoTime => MonoTime.now() - since < RELEASE_CLAIM_TTL } ?? false
    }
}

public func startPreparedSearch(item: QueueItem, envelope: PreparedSearch, run: (MaxibotTurn) -> MaxibotReply): ?Future<Bool> {
    let chatId = preparedChatIdFor(item.id) ?? return None
    let query = item.query.trimAscii()
    if (query == "") {
        return None
    }
    let hidden = { text: String =>
        let turn = MaxibotTurn(chatId, [text], [], userId: envelope.userId,
            args: jsonObjectOf([("partName1", JsonString(text)), ("rawSearchQuery", JsonString(text))]))
        turn.prepared = envelope.copyFor(item.id)
        turn
    }
    synchronized(PREPARED_LOCK) {
        if (let Some(running) <- PREPARED_INFLIGHT.get(item.id)) {
            return running
        }
        let started = MonoTime.now()
        let future = spawn {
            let ready = try {
                let first = run(hidden(query))
                let substitute = first.autoContinue.flatMap { next: JsonObject =>
                    if (jsonText(next, "reason") == "part_substitution") { jsonText(next, "query").trimAscii() } else { None<String> }
                } ?? ""
                if (substitute != "") {
                    run(hidden(substitute))
                }
                println("[PreparedSearch] ready itemId=${item.id} ms=${(MonoTime.now() - started).toMilliseconds()}")
                true
            } catch (e: Exception) {
                println("[PreparedSearch] failed itemId=${item.id} (${e.message})")
                false
            }
            synchronized(PREPARED_LOCK) {
                PREPARED_INFLIGHT.remove(item.id)
            }
            ready
        }
        PREPARED_INFLIGHT[item.id] = future
        future
    }
}

public func prepareQueueSearches(items: Array<QueueItem>, envelope: PreparedSearch, run: (MaxibotTurn) -> MaxibotReply,
    waitUntil!: ?MonoTime = None): Int64 {
    let pending = items |> filter { item: QueueItem => preparedChatIdFor(item.id).isSome() } |> collectArray
    if (pending.isEmpty()) {
        return 0
    }
    let cursor = AtomicInt64(0)
    let done = AtomicInt64(0)
    for (_ in 0..min(prepareConcurrency(), pending.size)) {
        let first = startPreparedSearch(pending[cursor.fetchAdd(1)], envelope, run)
        spawn {
            first.map { running: Future<Bool> => running.get() }
            done.fetchAdd(1)
            while (true) {
                let index = cursor.fetchAdd(1)
                if (index >= pending.size) {
                    break
                }
                startPreparedSearch(pending[index], envelope, run).map { running: Future<Bool> => running.get() }
                done.fetchAdd(1)
            }
        }
    }
    if (let Some(until) <- waitUntil) {
        while (done.load() < pending.size && MonoTime.now() < until) {
            sleep(PREPARE_POLL)
        }
    }
    done.load()
}

public func waitForPrepared(itemId: Int64, until: MonoTime): Unit {
    while (preparedSearchInFlight(itemId).isSome() && MonoTime.now() < until) {
        sleep(PREPARE_POLL)
    }
}

public func readPreparedSearch(db: Db, itemId: Int64): ?PreparedAnswer {
    let chatId = preparedChatIdFor(itemId) ?? return None
    let found = db.json("select jsonb_build_object('id', c.id, 'text', (select m.text from chat_messages m where m.chat_id = c.id " +
        "and m.role = 'assistant' and btrim(m.text) <> '' order by m.id desc limit 1))::text from chats c where c.source = 'website' " +
        "and c.external_id = $1", [chatId]) as JsonObject ?? return None
    let text = jsonText(found, "text")
    if (text.trimAscii() == "") { None } else { PreparedAnswer(Int64.parse(jsonScalar(found.get("id"))), text) }
}

public func preparedReady(db: Db, item: QueueItem): Bool {
    preparedSearchInFlight(item.id).isNone() && readPreparedSearch(db, item.id).isSome()
}

public func adoptPreparedSearch(db: Db, answer: PreparedAnswer, chatRowId: Int64): ?String {
    let copied = db.json("insert into chat_search_results (chat_id, original_article, original_brand, original_name, original_guid, " +
        "analogs, pagination_total, pagination_batch_size, pagination_current_index, pagination_has_more) select $2::int, " +
        "original_article, original_brand, original_name, original_guid, analogs, pagination_total, pagination_batch_size, " +
        "pagination_current_index, pagination_has_more from chat_search_results where chat_id = $1::int order by id desc limit 1 " +
        "returning to_jsonb(original_article)::text", [answer.chatRowId.toString(), chatRowId.toString()])
    match (copied) {
        case article: JsonString => article.getValue()
        case _ => None
    }
}

public func deletePreparedChats(db: Db, itemIds: Array<Int64>): Unit {
    let ids = itemIds |> filterMap { id: Int64 => preparedChatIdFor(id) } |> collectArray
    if (ids.isEmpty()) {
        return
    }
    try {
        db.query("delete from chats where source = 'website' and external_id = any($1::text[])", [textArrayLiteral(ids)])
        ()
    } catch (e: PgError) {
        println("[PreparedSearch] cleanup failed (${e.message})")
    }
}
