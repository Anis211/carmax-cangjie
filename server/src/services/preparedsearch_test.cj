package carmax_server.services

import std.collection.*
import std.sync.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.util.*

class PoolProbe {
    let lock = Mutex()
    let queries = ArrayList<String>()
    let running = AtomicInt64(0)
    let peak = AtomicInt64(0)

    func run(turn: MaxibotTurn, pause: Duration, substitute!: String = "", fail!: Bool = false): MaxibotReply {
        let now = running.fetchAdd(1) + 1
        if (now > peak.load()) {
            peak.store(now)
        }
        synchronized(lock) {
            queries.add("${turn.chatId}:${jsonText(turn.args, "partName1")}:${turn.prepared.map { p: PreparedSearch => p.itemId } ?? 0}")
        }
        sleep(pause)
        running.fetchSub(1)
        if (fail) {
            throw Exception("search failed")
        }
        let reply = MaxibotReply("готово")
        if (substitute != "" && jsonText(turn.args, "partName1") != substitute) {
            reply.autoContinue = jsonObjectOf([("reason", JsonString("part_substitution")), ("query", JsonString(substitute))])
        }
        reply
    }
}

func poolItems(first: Int64, count: Int64): Array<QueueItem> {
    (0..count) |> map { i: Int64 => QueueItem(first + i, i, "деталь ${i}", "pending") } |> collectArray
}

@Test
class PreparedSearchTest {
    @TestCase
    func searchesEveryItemWithABoundedPool(): Unit {
        let probe = PoolProbe()
        let envelope = PreparedSearch()
        envelope.vin = "WBA8E1C55JA765432"
        let done = prepareQueueSearches(poolItems(9100, 5), envelope, { turn: MaxibotTurn =>
            probe.run(turn, Duration.millisecond * 60) }, waitUntil: MonoTime.now() + Duration.second * 10)
        @Expect(done, 5)
        @Expect(probe.queries.size, 5)
        @Expect(probe.peak.load() <= 3, true)
        @Expect(probe.queries.toArray() |> all { q: String => q.startsWith("9000000000000009") }, true)
    }

    @TestCase
    func returnsAtTheDeadlineWhileTheRestKeepSearching(): Unit {
        let probe = PoolProbe()
        let done = prepareQueueSearches(poolItems(9200, 2), PreparedSearch(), { turn: MaxibotTurn =>
            probe.run(turn, Duration.millisecond * 400) }, waitUntil: MonoTime.now())
        @Expect(done, 0)
        @Expect(preparedSearchInFlight(9200).isSome() || preparedSearchInFlight(9201).isSome(), true)
        waitForPrepared(9200, MonoTime.now() + Duration.second * 5)
        waitForPrepared(9201, MonoTime.now() + Duration.second * 5)
        @Expect(probe.queries.size, 2)
    }

    @TestCase
    func searchesOneItemOnceAndFollowsASubstitute(): Unit {
        let probe = PoolProbe()
        let item = QueueItem(9300, 0, "колодки задние", "pending")
        let run = { turn: MaxibotTurn => probe.run(turn, Duration.millisecond * 150, substitute: "барабаны задние") }
        let first = startPreparedSearch(item, PreparedSearch(), run).getOrThrow()
        let second = startPreparedSearch(item, PreparedSearch(), run).getOrThrow()
        @Expect(first.get() && second.get(), true)
        @Expect(probe.queries.toArray(), ["9000000000000009300:колодки задние:9300", "9000000000000009300:барабаны задние:9300"])
        let failing = startPreparedSearch(QueueItem(9301, 0, "фильтр", "pending"), PreparedSearch(), { turn: MaxibotTurn =>
            probe.run(turn, Duration.millisecond, fail: true) }).getOrThrow()
        @Expect(failing.get(), false)
        @Expect(startPreparedSearch(QueueItem(0, 0, "фильтр", "pending"), PreparedSearch(), run).isNone(), true)
    }
}
