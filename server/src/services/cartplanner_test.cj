package carmax_server.services

import std.collection.*
import std.convert.*
import std.env.*
import std.fs.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.storage.*
import carmax_server.util.*

func plannerDb(): Db {
    let db = Db(getVariable("TEST_DATABASE_URL") ?? MAXIBOT_TEST_DATABASE)
    db.exec("set client_min_messages = warning; drop schema public cascade; create schema public; " +
        String.fromUtf8(File.readFrom("db/schema.sql")))
    db
}

func plannerRow(db: Db, chatId: String): Int64 {
    Int64.parse(jsonScalar(db.json("insert into chats (source, external_id) values ('website', $1) " +
        "on conflict (source, external_id) do update set updated_at = now() returning id::text", [chatId])))
}

func plannerTurn(row: ?Int64, text: String, lastAssistant: String, fresh!: Bool = false, tapped!: ?String = None): CartTurn {
    CartTurn(row, "chat-1", text, false, lastAssistant, 0.0, "", None, "", freshPartRequest: fresh, tappedReadBack: tapped)
}

func readBack(names: Array<String>): String {
    "${buildListProposalMessage(proposalNames(names))}\n${buildListProposalTag(proposalNames(names))}"
}

@Test
class CartPlannerTest {
    @TestCase
    func readsAListBackBeforeSearchingIt(): Unit {
        let db = plannerDb()
        let planner = CartPlanner(db, None, { id: String => plannerRow(db, id) })
        let plan = planner.plan(plannerTurn(None, "колодки\nмасляный фильтр", ""))
        @Expect(plan.answered, true)
        @Expect(plan.forcedTool.isNone(), true)
        @Expect(plan.notices[0].startsWith("Правильно понял, нужны детали:\n1) колодки\n2) масляный фильтр"), true)
        let row = plan.chatRowId.getOrThrow()
        @Expect(getPartQueue(db, row).isNone(), true)
        let asked = readBack(["колодки", "масляный фильтр"])
        let fix = planner.plan(plannerTurn(row, LIST_FIX_REPLY, asked))
        @Expect("${fix.notices[0]}|${fix.answered}|${fix.listProposal.isSome()}", "${LIST_FIX_PROMPT}|true|true")
        let side = planner.plan(plannerTurn(row, "а доставка есть?", asked))
        @Expect("${side.sideTurn}|${side.listProposalKeptOpen}|${side.answered}", "true|true|false")
        let stale = planner.plan(plannerTurn(row, LIST_CONFIRM_REPLY, asked, tapped: buildListProposalMessage(proposalNames(["колодки"]))))
        @Expect(stale.notices[0], LIST_CHANGED_NOTE)
        @Expect(getPartQueue(db, row).isNone(), true)
        let confirmed = planner.plan(plannerTurn(row, "да", asked, tapped: asked))
        @Expect(confirmed.prepareQueue, true)
        @Expect(confirmed.forcedTool, Some(SCRAPE_TOOL))
        @Expect(confirmed.notices[0], "🔎 Позиция 1 из 2: колодки")
        @Expect(getPartQueue(db, row).getOrThrow().total, 2)
        let again = planner.plan(plannerTurn(row, "да", asked))
        @Expect(getPartQueue(db, row).getOrThrow().total, 2)
        @Expect(again.listProposal.isNone(), true)
        let cancelled = planner.plan(plannerTurn(row, "Привет", readBack(["свеча"])))
        @Expect(cancelled.sideTurn, true)
        db.close()
    }

    @TestCase
    func readsOnePartBackWhenAModelReadIt(): Unit {
        let db = plannerDb()
        let reader = { text: String =>
            let item = ExtractedPart("ШРУС наружный", text, "high", "", [])
            item.colloquial = true
            Some(PartExtraction([item], [], "gemini_search", "ok"))
        }
        let planner = CartPlanner(db, None, { id: String => plannerRow(db, id) }, extractParts: reader)
        let plan = planner.plan(plannerTurn(None, "граната", "", fresh: true))
        @Expect(plan.notices[0].startsWith("Правильно понял, нужна деталь:\n1) ШРУС наружный (вы написали: «граната»)"), true)
        let article = planner.plan(plannerTurn(None, "04465-33450", "", fresh: true))
        @Expect(article.answered, false)
        let regex = CartPlanner(db, None, { id: String => plannerRow(db, id) }, extractParts: { text: String =>
            Some(PartExtraction([ExtractedPart(text, text, "high", "", [])], [], "regex", "no_llm")) })
        @Expect(regex.plan(plannerTurn(None, "колодки", "", fresh: true)).answered, false)
        db.close()
    }

    @TestCase
    func resumesTheSearchTheCarQuestionWasAskedFor(): Unit {
        let db = plannerDb()
        let planner = CartPlanner(db, None, { id: String => plannerRow(db, id) })
        let asked = "${buildCarDetailsQuestion("car", partName: "сальник")}\n${buildCarQuestionTag("сальник коленвала")}"
        let single = planner.plan(plannerTurn(None, "Lexus GS300 2012, 3.0", asked))
        @Expect(single.forcedTool, Some(SCRAPE_TOOL))
        @Expect(jsonText(single.forcedArgs, "partName1"), "сальник коленвала")
        let row = single.chatRowId.getOrThrow()
        startPartQueue(db, row, ["сальник коленвала", "колодки"])
        let listed = planner.plan(plannerTurn(row, "Lexus GS300 2012\n3.0", asked))
        @Expect(listed.listProposal.isNone(), true)
        @Expect(listed.activeQueueItem.map { item: QueueItem => item.query }, Some("сальник коленвала"))
        db.close()
    }

    @TestCase
    func decidesAboutAPartWeCouldNotOffer(): Unit {
        let db = plannerDb()
        let row = plannerRow(db, "chat-1")
        let queue = startPartQueue(db, row, ["опора пружины", "колодки"]).getOrThrow()
        setQueueItemStatus(db, queue.items[0].id, "searched")
        let planner = CartPlanner(db, None, { id: String => plannerRow(db, id) })
        let asked = "Нет в наличии.\n\n${PART_UNAVAILABLE_QUESTION}\n" +
            buildPartUnavailableTag(UnavailablePart("Опора пружины", "48157-30060", queue.items[0].id))
        let question = planner.plan(plannerTurn(row, "сколько ждать оригинал?", asked))
        @Expect("${question.sideTurn}|${question.partUnavailableOpen.isSome()}", "true|true")
        let ordered = planner.plan(plannerTurn(row, PART_ORIGINAL_REPLY, asked))
        @Expect(ordered.notices[0].startsWith("✅ Записал под заказ: «Опора пружины», оригинал"), true)
        @Expect(ordered.forcedTool, Some(SCRAPE_TOOL))
        @Expect(ordered.activeQueueItem.map { item: QueueItem => item.query }, Some("колодки"))
        @Expect(getCart(db, row).getOrThrow().items[0].source, "special_order")
        db.close()
    }

    @TestCase
    func answersAQuestionWithoutSearchingTheList(): Unit {
        let db = plannerDb()
        let row = plannerRow(db, "chat-1")
        startPartQueue(db, row, ["колодки", "фильтр"])
        let planner = CartPlanner(db, None, { id: String => plannerRow(db, id) })
        let side = planner.plan(plannerTurn(row, "а доставка есть?", "Готово"))
        @Expect("${side.sideTurn}|${side.forcedTool.isNone()}", "true|true")
        @Expect(side.queue.map { queue: PartQueue => queue.total }, Some(2))
        let status = ListStatus()
        status.total = 2
        status.position = 1
        status.query = "колодки"
        @Expect(describeListWhileAnswering(status)[0],
            "📋 Список ждёт: позиция 1 из 2 — «колодки». Напишите «дальше», чтобы продолжить подбор.")
        status.headReady = true
        status.canHop = true
        let (hopLine, hops) = describeListWhileAnswering(status)
        @Expect("${hopLine}|${hops}", "✅ Варианты готовы: позиция 1 из 2 — «колодки». Показываю.|true")
        status.canHop = false
        status.headShownElsewhere = true
        @Expect(describeListWhileAnswering(status)[0].startsWith("🔎 Продолжаю подбор по списку — покажу"), true)
        status.headShownElsewhere = false
        status.headReady = false
        status.searching = true
        status.readyCount = 1
        @Expect(describeListWhileAnswering(status)[0].contains("готово 1 из 2"), true)
        @Expect(preparedChatIdFor(42), Some("9000000000000000042"))
        @Expect(preparedChatIdFor(0).isNone(), true)
        @Expect(claimPreparedRelease("test:1"), true)
        @Expect(claimPreparedRelease("test:1"), false)
        releasePreparedClaim("test:1")
        @Expect(preparedReleaseClaimed("test:1"), false)
        let nudge = planner.plan(plannerTurn(row, "дальше", "Готово"))
        @Expect(nudge.forcedTool, Some(SCRAPE_TOOL))
        let tags = ArrayList<String>(["[SYSTEM_META: search_vin=\"X\"]"])
        carryPendingTags(tags, "Текст\n[SYSTEM_META: offer_nav=\"ab\"]\n[SYSTEM_META: search_vin=\"Y\"]")
        @Expect(tags.toArray(), ["[SYSTEM_META: search_vin=\"X\"]", "[SYSTEM_META: offer_nav=\"ab\"]"])
        db.close()
    }
}
