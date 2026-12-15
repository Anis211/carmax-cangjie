package carmax_server.services

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

let CV_QUESTION = "Уточните, пожалуйста: нужен наружный или внутренний ШРУС?"

func backlogPlanner(db: Db): CartPlanner {
    CartPlanner(db, None, { id: String => plannerRow(db, id) })
}

func queueRows(db: Db, row: Int64): Array<String> {
    (getPartQueue(db, row).map { q: PartQueue => q.items } ?? []) |> map { item: QueueItem => "${item.query}|${item.status}" } |>
        collectArray
}

func showSearch(db: Db, row: Int64, article: String, offers: Array<VendorOffer>): Unit {
    saveSearchResult(db, row, OriginalPart("Деталь", "TOYOTA", "", article), offers, offers.size, offers.size)
}

class CvThenMount {
    CvThenMount(let row: Int64, let cv: QueueItem, let mount: QueueItem, let second: CartPlan) {}
}

func cvJointThenMount(db: Db, planner: CartPlanner): CvThenMount {
    let first = planner.plan(plannerTurn(None, "левая граната", ""))
    let row = first.chatRowId.getOrThrow()
    let cv = first.trackedQueueItem.getOrThrow()
    parkQueueItem(db, cv.id, CV_QUESTION)
    let asked = "Чтобы подобрать деталь точно, нужно уточнение: ${CV_QUESTION}\n${partDetailTag(cv.id)}"
    let second = planner.plan(plannerTurn(row, "потом подушка которая снизу спереди стоит", asked))
    let mount = second.trackedQueueItem.getOrThrow()
    setQueueItemStatus(db, mount.id, "searched", searchedArticle: "OEM-MOUNT")
    showSearch(db, row, "OEM-MOUNT", [pricedOffer("Опора двигателя", "PATRON", "PSE31278", 20600),
        pricedOffer("Опора двигателя", "Hyundai", "21950F2000", 41000)])
    CvThenMount(row, cv, mount, second)
}

@Test
class BacklogFlowTest {
    @TestCase
    func recordsALonePartWithoutChangingTheTurn(): Unit {
        let db = plannerDb()
        let result = backlogPlanner(db).plan(plannerTurn(None, "левая граната", ""))
        @Expect(result.queue.isNone(), true)
        @Expect(result.forcedTool.isNone(), true)
        @Expect(result.activeQueueItem.isNone(), true)
        @Expect(result.notices.size, 0)
        @Expect(result.answered, false)
        let tracked = result.trackedQueueItem.getOrThrow()
        @Expect("${tracked.query}|${tracked.status}", "ШРУС левый|pending")
        let backlog = getPartQueue(db, result.chatRowId.getOrThrow())
        @Expect(backlog.getOrThrow().listed, false)
        @Expect(formatOpenItemsLine(backlog), "")
        db.close()
    }

    @TestCase
    func parksAQuestionedPartAndSearchesTheNextOne(): Unit {
        let db = plannerDb()
        let planner = backlogPlanner(db)
        let flow = cvJointThenMount(db, planner)
        @Expect(flow.second.forcedTool.isNone(), true)
        @Expect(flow.second.queue.isNone(), true)
        @Expect(flow.second.notices.size, 0)
        @Expect(queueRows(db, flow.row), ["ШРУС левый|awaiting_detail", "подушка нижняя передняя|searched"])
        @Expect(getPartQueue(db, flow.row).getOrThrow().listed, true)
        @Expect(formatOpenItemsLine(getPartQueue(db, flow.row)),
            "Жду вашего выбора: подушка нижняя передняя.\nЖду уточнения: ШРУС левый.")
        let picked = planner.plan(plannerTurn(flow.row, "PATRON", ""))
        @Expect(picked.cart.getOrThrow().items.size, 1)
        @Expect(picked.notices[0].contains("✅ Добавлено в заказ"), true)
        @Expect(picked.notices[1], "По «ШРУС левый»: ${CV_QUESTION}")
        @Expect(picked.notices.size, 2)
        @Expect(picked.partDetailPending, Some(flow.cv.id))
        @Expect(picked.morePartsPending, false)
        let answered = planner.plan(plannerTurn(flow.row, "наружный", "${picked.notices[1]}\n${partDetailTag(flow.cv.id)}"))
        @Expect(answered.forcedTool, Some(SCRAPE_TOOL))
        @Expect(answered.activeQueueItem.getOrThrow().id, flow.cv.id)
        @Expect(jsonText(answered.forcedArgs, "partName1"), "ШРУС левый наружный")
        @Expect(getPartQueue(db, flow.row).getOrThrow().total, 2)
        db.close()
    }

    @TestCase
    func letsAParkedPartGoAfterOneReask(): Unit {
        let db = plannerDb()
        let planner = backlogPlanner(db)
        let flow = cvJointThenMount(db, planner)
        planner.plan(plannerTurn(flow.row, "PATRON", ""))
        let next = planner.plan(plannerTurn(flow.row, "а доставка сколько?", "По «ШРУС левый»: ${CV_QUESTION}\n${partDetailTag(flow.cv.id)}"))
        @Expect(next.notices.contains("По «ШРУС левый» уточнения не было — пропускаю."), true)
        @Expect(getPartQueue(db, flow.row).isNone(), true)
        db.close()
    }

    @TestCase
    func searchesALoneParkedAnswerTheSinglePartWay(): Unit {
        let db = plannerDb()
        let planner = backlogPlanner(db)
        let first = planner.plan(plannerTurn(None, "левая граната", ""))
        let cv = first.trackedQueueItem.getOrThrow()
        parkQueueItem(db, cv.id, CV_QUESTION)
        let answered = planner.plan(plannerTurn(first.chatRowId, "наружный", "${CV_QUESTION}\n${partDetailTag(cv.id)}"))
        @Expect(answered.forcedTool, Some(SCRAPE_TOOL))
        @Expect(jsonText(answered.forcedArgs, "partName1"), "ШРУС левый наружный")
        @Expect(answered.queue.isNone(), true)
        @Expect(answered.trackedQueueItem.getOrThrow().id, cv.id)
        db.close()
    }

    @TestCase
    func dropsResetsAndSettlesTheBacklog(): Unit {
        let db = plannerDb()
        let planner = backlogPlanner(db)
        let flow = cvJointThenMount(db, planner)
        let dropped = planner.plan(plannerTurn(flow.row, "не надо гранату", ""))
        @Expect(dropped.notices.contains("Хорошо, «ШРУС левый» убираю из списка."), true)
        @Expect(queueRows(db, flow.row), ["ШРУС левый|skipped", "подушка нижняя передняя|searched"])
        planner.plan(plannerTurn(flow.row, "отмена", ""))
        @Expect(getPartQueue(db, flow.row).isNone(), true)
        let next = planner.plan(plannerTurn(flow.row, "свечи зажигания", ""))
        @Expect(queueRows(db, flow.row), ["свечи зажигания|pending"])
        @Expect(next.trackedQueueItem.getOrThrow().query, "свечи зажигания")
        let other = plannerDb()
        let fresh = backlogPlanner(other)
        let lone = fresh.plan(plannerTurn(None, "левая граната", ""))
        fresh.plan(plannerTurn(lone.chatRowId, "нет, вместо гранаты подушку", ""))
        @Expect(queueRows(other, lone.chatRowId.getOrThrow()), ["подушку|pending"])
        other.close()
        db.close()
    }

    @TestCase
    func closesALonePartAlreadyBought(): Unit {
        let db = plannerDb()
        let planner = backlogPlanner(db)
        let first = planner.plan(plannerTurn(None, "масляный фильтр", ""))
        let row = first.chatRowId.getOrThrow()
        setQueueItemStatus(db, first.trackedQueueItem.getOrThrow().id, "searched", searchedArticle: "OEM-OIL")
        let line = CartItem()
        line.partName = "Фильтр масляный"
        line.brand = "Mann"
        line.article = "W7015"
        line.oemNumber = "OEM-OIL"
        line.partPrice = 925.0
        addCartItems(db, row, [line])
        planner.plan(plannerTurn(row, "свечи зажигания", ""))
        @Expect(queueRows(db, row), ["масляный фильтр|selected", "свечи зажигания|pending"])
        @Expect(formatOpenItemsLine(getPartQueue(db, row)), "")
        db.close()
    }

    @TestCase
    func refusesAClickOnAListThatExpired(): Unit {
        let db = plannerDb()
        let row = plannerRow(db, "chat-1")
        let click = jsonObjectOf([("id", JsonString("abcdef0123456789")), ("level", JsonString("p0")), ("n", JsonInt(2))])
        let plan = backlogPlanner(db).plan(CartTurn(row, "chat-1", "Вариант 2", false, "", 0.0, "", click, ""))
        @Expect(plan.notices.toArray(), ["Этот список вариантов устарел. Попросите показать варианты по этой позиции ещё раз."])
        @Expect(plan.answered, true)
        @Expect(getCart(db, row).isNone(), true)
        db.close()
    }

    @TestCase
    func parksASideQuestionAndSearchesTheAnswerOnTheSameRow(): Unit {
        let db = plannerDb()
        let planner = backlogPlanner(db)
        let asked = planner.plan(plannerTurn(None, "нужна фара", ""))
        @Expect(asked.forcedTool, Some(ASK_PART_SIDE_TOOL))
        let itemId = asked.sideClarifyQueueItemId.getOrThrow()
        let (query, axis) = asked.sideClarify.getOrThrow()
        let answered = planner.plan(plannerTurn(asked.chatRowId, "слева",
            "${asked.notices[0]}\n${sideClarifyTag(query, axis, queueItemId: itemId)}"))
        @Expect(answered.forcedTool, Some(SCRAPE_TOOL))
        @Expect(answered.trackedQueueItem.getOrThrow().id, itemId)
        db.close()
    }
}
