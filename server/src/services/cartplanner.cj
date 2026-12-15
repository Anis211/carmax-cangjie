package carmax_server.services

import std.collection.*
import std.convert.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

const PENDING_QUESTION_CHARS = 400

public class CartPlan {
    public var chatRowId: ?Int64 = None
    public var queue: ?PartQueue = None
    public var cart: ?Cart = None
    public let notices = ArrayList<String>()
    public var forcedTool: ?String = None
    public var forcedArgs = JsonObject()
    public var activeQueueItem: ?QueueItem = None
    public var ambiguousCandidates = Array<VendorOffer>()
    public var sideClarify: ?(String, String) = None
    public var countryGroups: ?(Array<CountryGroup>, ?String) = None
    public var offerNarrowing = Array<VendorOffer>()
    public var countryExpanded = false
    public var brandRevealPending = false
    public var navView: ?OfferNavView = None
    public var navId = ""
    public var morePartsPending = false
    public var setQuantity: ?SetQuantityPending = None
    public var companionsPending: ?Array<String> = None
    public var kitAckPending = false
    public var shopParts: ?(String, Array<String>) = None
    public var listProposal: ?Array<ProposalItem> = None
    public var listProposalKeptOpen = false
    public var answeredByPlanner = false
    public var sideTurn = false
    public var prepareQueue = false
    public var listAppended = false
    public var partUnavailableOpen: ?UnavailablePart = None
    public var trackedQueueItem: ?QueueItem = None
    public var partDetailPending: ?Int64 = None
    public var sideClarifyQueueItemId: ?Int64 = None

    public prop answered: Bool {
        get() {
            navView.isSome() || setQuantity.isSome() || companionsPending.isSome() || kitAckPending || sideClarify.isSome() ||
                answeredByPlanner || countryExpanded || brandRevealPending || ambiguous
        }
    }

    public prop ambiguous: Bool {
        get() { !ambiguousCandidates.isEmpty() }
    }

    public prop inFlight: Bool {
        get() { queue.isSome() || (cart.map { c: Cart => c.itemCount } ?? 0) > 0 }
    }
}

public class CartTurn {
    public CartTurn(public let chatRowId: ?Int64, public let chatId: String, public let text: String, public let hasImages: Bool,
        public let lastAssistant: String, public let loyaltyPercent: Float64, public let partRequest: String,
        public let navRequest: ?JsonObject, public let vin: String, public let freshPartRequest!: Bool = false,
        public let tappedReadBack!: ?String = None) {}
}

func pendingQuestionText(message: String): String {
    let runes = collapseSpaces(stripSystemMetaTags(message).replace("\n", " ")).toRuneArray()
    String(runes[max(0, runes.size - PENDING_QUESTION_CHARS)..])
}

func numbered(names: Array<String>): String {
    String.join((0..names.size) |> map { i: Int64 => "${i + 1}) ${names[i]}" } |> collectArray, delimiter: "\n")
}

func sameQuery(a: String, b: String): Bool {
    let key = { value: String => collapseSpaces(lower(value).replace("ё", "е")).trimAscii() }
    key(a) != "" && key(a) == key(b)
}

func queueHasQuery(queue: ?PartQueue, name: String): Bool {
    queue.map { q: PartQueue => q.items |> any { item: QueueItem => sameQuery(item.query, name) } } ?? false
}

func listedOnly(backlog: ?PartQueue): ?PartQueue {
    backlog.flatMap { found: PartQueue => if (found.listed) { found } else { None } }
}

func itemShowingOffers(queue: ?PartQueue, oemNumber: String): ?QueueItem {
    let searched = (queue.map { q: PartQueue => q.items } ?? []) |> filter { item: QueueItem => item.status == "searched" } |>
        collectArray
    if (searched.isEmpty()) {
        return None
    }
    if (oemNumber == "") {
        return searched[0]
    }
    firstSome(searched |> filter { item: QueueItem => item.searchedArticle == oemNumber } |> first) { =>
        searched |> filter { item: QueueItem => item.searchedArticle == "" } |> first
    }
}

func parkedItem(backlog: ?PartQueue, itemId: ?Int64): ?QueueItem {
    let id = itemId ?? return None
    backlog.flatMap { q: PartQueue => q.parked() |> filter { item: QueueItem => item.id == id } |> first }
}

func keepState(plan: CartPlan, queue: ?PartQueue, cart: ?Cart): CartPlan {
    plan.queue = queue
    plan.cart = cart
    plan
}

class NavPick {
    NavPick(let offer: VendorOffer, let oemNumber: String, let reference: String, let explicit: Bool) {}
}

public class CartPlanner {
    public CartPlanner(let db: Db, let task: ?TaskModel, let chatRowFor: (String) -> Int64,
        let extractParts!: ?(String) -> ?PartExtraction = None,
        let readReply!: (String, String, Array<(String, String)>) -> ?String = { question: String, reply: String,
            options: Array<(String, String)> => jevReadReply(question, reply, options) },
        let kitCheck!: (Int64, Array<CartCompanion>) -> Array<CartCompanion> = { _: Int64, found: Array<CartCompanion> => found }) {}

    public func plan(turn: CartTurn): CartPlan {
        let plan = CartPlan()
        plan.chatRowId = turn.chatRowId
        let text = turn.text.trimAscii()
        var backlog = turn.chatRowId.flatMap { row: Int64 => getPartQueue(db, row) }
        var queue = listedOnly(backlog)
        var cart = turn.chatRowId.flatMap { row: Int64 => getCart(db, row) }
        func reloadBacklog(): Unit {
            backlog = firstSome(plan.chatRowId) { => turn.chatRowId }.flatMap { row: Int64 => getPartQueue(db, row) }
            queue = listedOnly(backlog)
        }
        var consumed = false
        var justPicked = false
        var pickedOlderList = false
        var appendedThisTurn = false
        var resumeItem: ?QueueItem = None
        var navPick: ?NavPick = None
        var singleGroupPick: ?VendorOffer = None
        if (!turn.hasImages) {
            let tag = readOfferNavTag(turn.lastAssistant)
            let navId = turn.navRequest.map { r: JsonObject => jsonText(r, "id") } ?? tag.map { t: OfferNavTag => t.id } ?? ""
            if (let Some(snapshot) <- loadOfferNav(db, navId)) {
                let action = match ((turn.navRequest, tag)) {
                    case (Some(request), _) => navRequestAction(snapshot, request)
                    case (None, Some(found)) => typedOfferNavAction(snapshot, found, text)
                    case _ => None<NavAction>
                }
                if (let Some(level) <- action.flatMap { a: NavAction => a.open }) {
                    if (let Some(view) <- renderOfferNavLevel(snapshot, level)) {
                        plan.navView = view
                        plan.navId = snapshot.id
                        plan.notices.add(view.text)
                        plan.countryGroups = (view.groups, view.expandedKey)
                        plan.queue = queue
                        plan.cart = cart
                        return plan
                    }
                }
                if (let Some(index) <- action.flatMap { a: NavAction => a.pick }) {
                    navPick = NavPick(snapshot.offers[index], snapshot.oemNumber, "${snapshot.id}:${index}",
                        turn.navRequest.isSome())
                }
            }
            let clickedEntry = turn.navRequest.flatMap { request: JsonObject => request.get("n") }.flatMap { n: JsonValue =>
                n as JsonInt }.isSome()
            if (clickedEntry && navPick.isNone()) {
                plan.notices.add("Этот список вариантов устарел. Попросите показать варианты по этой позиции ещё раз.")
                plan.answeredByPlanner = true
                return keepState(plan, queue, cart)
            }
        }
        let row = turn.chatRowId
        let answersOurQuestion = navPick.isNone() && !turn.hasImages
        var proposed = if (answersOurQuestion) { readListProposalItems(turn.lastAssistant) } else { None<Array<ProposalItem>> }
        let queueAtStart = queue
        if (let Some(items) <- proposed && (items |> all { item: ProposalItem => queueHasQuery(queueAtStart, item.name) })) {
            proposed = None
        }
        if (let Some(items) <- proposed) {
            let names = items |> map { item: ProposalItem => item.name } |> collectArray
            let plain = classifyListReply(text)
            let tapped = if (plain == "confirm") { turn.tappedReadBack.flatMap { shown: String => readBackNames(shown) } } else {
                None<Array<String>>
            }
            if (let Some(shownNames) <- tapped && !sameReadBack(shownNames, names)) {
                plan.notices.add(LIST_CHANGED_NOTE)
                proposeList(plan, items, queue.isSome())
                return keepState(plan, queue, cart)
            }
            let decision = match (plain) {
                case "confirm" => Some(ListEdit("confirm", names))
                case "fix" => Some(ListEdit("fix", []))
                case _ => editProposedList(items, text, task)
            }
            match (decision.map { edit: ListEdit => edit.action }) {
                case Some("confirm") =>
                    commitConfirmedList(plan, turn, names)
                    reloadBacklog()
                    appendedThisTurn = true
                    cart = plan.cart
                    consumed = true
                case Some("update") where proposeList(plan, proposalNames(decision.getOrThrow().items), queue.isSome()) =>
                    return keepState(plan, queue, cart)
                case Some("fix") =>
                    plan.notices.add(LIST_FIX_PROMPT)
                    plan.listProposal = items
                    plan.answeredByPlanner = true
                    return keepState(plan, queue, cart)
                case Some("cancel") =>
                    plan.notices.add(LIST_CANCELLED_NOTE)
                    plan.answeredByPlanner = true
                    return keepState(plan, queue, cart)
                case _ =>
                    plan.listProposal = items
                    plan.listProposalKeptOpen = true
                    plan.sideTurn = true
            }
        }
        var answeredCarQuestion = false
        let carQuestionPart = if (answersOurQuestion && !consumed) { readCarQuestionTag(turn.lastAssistant) } else { None<String> }
        if (let Some(partName) <- carQuestionPart) {
            match (queue.flatMap { q: PartQueue => q.current() }) {
                case Some(head) where head.status == "pending" => answeredCarQuestion = true
                case None =>
                    plan.chatRowId = row ?? chatRowFor(turn.chatId)
                    plan.forcedTool = SCRAPE_TOOL
                    plan.forcedArgs = jsonOf([("partName1", JsonString(partName)), ("rawSearchQuery", JsonString(partName))])
                    return keepState(plan, queue, cart)
                case _ => ()
            }
        }
        let unavailable = if (answersOurQuestion && !consumed) { readPartUnavailableTag(turn.lastAssistant) } else {
            None<UnavailablePart>
        }
        if (let Some(part) <- unavailable) {
            let open = queue
            let item = firstSome(part.queueItemId.flatMap { id: Int64 => open.flatMap { q: PartQueue =>
                q.items |> filter { entry: QueueItem => entry.id == id && entry.status == "searched" } |> first } }) { =>
                open.flatMap { q: PartQueue => q.current() }.flatMap { head: QueueItem =>
                    if (head.status == "searched") { head } else { None<QueueItem> } }
            }
            match (classifyPartUnavailableReply(text)) {
                case "skip" =>
                    if (let Some(found) <- item) {
                        setQueueItemStatus(db, found.id, "skipped")
                        reloadBacklog()
                    }
                    plan.notices.add("Хорошо, «${part.name}» не берём.")
                    consumed = true
                case "original" =>
                    let chatRow = row ?? chatRowFor(turn.chatId)
                    plan.chatRowId = chatRow
                    cart = addCartItems(db, chatRow, [specialOrderCartItem(part.name, part.oem, item.map { q: QueueItem => q.id })])
                    if (let Some(found) <- item) {
                        setQueueItemStatus(db, found.id, "selected")
                        reloadBacklog()
                    }
                    plan.notices.add("✅ Записал под заказ: «${part.name}», оригинал — ${SPECIAL_ORDER_PRICE_NOTE}.")
                    consumed = true
                    justPicked = true
                case _ =>
                    plan.partUnavailableOpen = part
                    plan.sideTurn = true
                    return keepState(plan, queue, cart)
            }
        }
        if (answersOurQuestion) {
            let quantityState = readSetQuantityTag(turn.lastAssistant)
            if (let Some(state) <- quantityState && row.isSome()) {
                let chatRow = row.getOrThrow()
                let quantity = firstSome(parseSetQuantityAnswer(text, state.count)) { =>
                    match (readReply(pendingQuestionText(turn.lastAssistant), text,
                        [("whole_set", "Берёт весь комплект — ${state.count} шт."), ("one", "Берёт одну штуку")])) {
                        case Some("whole_set") => Some<Int64>(state.count)
                        case Some("one") => Some<Int64>(1)
                        case _ => None<Int64>
                    }
                }
                let (navOffer, navOem) = navSnapshotOffer(state.nav)
                let offer = firstSome(navOffer) { => offersInPlay(db, chatRow, turn.loyaltyPercent) |> filter { o: VendorOffer =>
                    normalizeArticle(o.article) == state.article } |> first }
                if (quantity.isSome() && offer.isSome()) {
                    let item = offerToCartItem(offer.getOrThrow(), quantity.getOrThrow(), state.queueItemId,
                        navOem ?? latestArticle(chatRow))
                    cart = addCartItems(db, chatRow, [item])
                    if (let Some(itemId) <- state.queueItemId) {
                        setQueueItemStatus(db, itemId, "selected")
                        reloadBacklog()
                    }
                    plan.notices.add("✅ Добавлено в заказ: ${describeCartItem(item)}")
                    consumed = true
                    justPicked = true
                }
            }
            let offeredNames = readCompanionsTag(turn.lastAssistant)
            if (let Some(names) <- offeredNames && row.isSome()) {
                let chatRow = row.getOrThrow()
                if (!consumed) {
                    let answer = firstSome(readCompanionsAnswer(text)) { => readReply(pendingQuestionText(turn.lastAssistant), text,
                        [("yes", "Подобрать предложенные детали"), ("no", "Эти детали не нужны"),
                        ("done", "Эти детали не нужны, и больше ничего не нужно — оформлять заказ")]) }
                    if (answer == Some("yes")) {
                        appendToPartQueue(db, chatRow, names)
                        reloadBacklog()
                        plan.prepareQueue = queue.isSome()
                        plan.notices.add("Подбираю комплектующие:\n${numbered(names)}")
                        consumed = true
                    } else if (answer == Some("no") || answer == Some("done")) {
                        plan.queue = queue
                        plan.cart = cart
                        return finishList(plan, cart)
                    }
                }
            }
            if (row.isSome()) {
                if (readKitAckTag(turn.lastAssistant) && !consumed && (cart.map { c: Cart => c.itemCount } ?? 0) > 0) {
                    if (readKitAckAnswer(text).isSome()) {
                        plan.queue = queue
                        plan.cart = cart
                        return finishList(plan, cart)
                    }
                }
            }
        }
        if (!consumed) {
            if (let Some((query, axis)) <- readSideClarifyState(turn.lastAssistant)) {
                if (let Some(queries) <- resolveSideAnswer(query, axis, text)) {
                    let chatRow = row ?? chatRowFor(turn.chatId)
                    plan.chatRowId = chatRow
                    let parked = parkedItem(backlog, readSideClarifyItem(turn.lastAssistant))
                    if (let Some(item) <- parked) {
                        renameQueueItem(db, item.id, queries[0])
                    }
                    if (queries.size == 1) {
                        if (parked.isSome()) {
                            reloadBacklog()
                            plan.trackedQueueItem = backlog.flatMap { q: PartQueue => q.findOpen(queries[0]) }
                        }
                        plan.forcedTool = SCRAPE_TOOL
                        plan.forcedArgs = jsonOf([("partName1", JsonString(queries[0])), ("rawSearchQuery", JsonString(queries[0]))])
                        plan.queue = queue
                        plan.cart = cart
                        return plan
                    }
                    addPartQueueItems(db, chatRow, (if (parked.isSome()) { queries[1..] } else { queries }) |>
                        map { query: String => QueueEntry(query) } |> collectArray)
                    reloadBacklog()
                    cart = getCart(db, chatRow)
                    plan.notices.add("Понял, ищу ${queries.size} позиции:\n${numbered(queries)}\n\nИщу по очереди.")
                    consumed = true
                }
            }
        }
        if (!consumed) {
            if (let Some(state) <- readPartClarifyState(turn.lastAssistant)) {
                if (let Some(resolved) <- resolveClarifyAnswer(state.items[state.index], text, state.options)) {
                    let items = (0..state.items.size) |> map { i: Int64 =>
                        ExtractedPart(if (i == state.index) { resolved } else { state.items[i] }, "", "high", "", [])
                    } |> collectArray
                    if (commitProposedList(plan, turn, items, queue.isSome())) {
                        return keepState(plan, queue, cart)
                    }
                    consumed = true
                }
            }
        }
        if (!consumed && !turn.hasImages) {
            if (let Some(item) <- parkedItem(backlog, readPartDetailTag(turn.lastAssistant))) {
                if (let Some(answer) <- readDetailAnswer(text)) {
                    let query = squeezeSpaces("${item.query} ${answer}")
                    renameQueueItem(db, item.id, query)
                    reloadBacklog()
                    consumed = true
                    let renamed = backlog.flatMap { q: PartQueue => q.items |> filter { entry: QueueItem => entry.id == item.id } |>
                        first }
                    if (queue.isNone()) {
                        plan.trackedQueueItem = renamed
                        plan.forcedTool = SCRAPE_TOOL
                        plan.forcedArgs = jsonOf([("partName1", JsonString(query)), ("rawSearchQuery", JsonString(query))])
                        return keepState(plan, None, cart)
                    }
                    resumeItem = renamed
                }
            }
        }
        var countryExpandedOffers: ?Array<VendorOffer> = None
        if (!consumed && !turn.hasImages && row.isSome()) {
            if (let Some(state) <- readCountryGroupState(turn.lastAssistant)) {
                let chatRow = row.getOrThrow()
                let offers = offersInPlay(db, chatRow, turn.loyaltyPercent)
                let expandedOffers = state.expanded.flatMap { group: TaggedCountryGroup => resolveCountryGroupOffers(group, offers) }
                countryExpandedOffers = expandedOffers
                let pendingChoice = readBrandChoiceState(turn.lastAssistant)
                let narrowed = firstSome(pendingChoice.flatMap { articles: Array<String> =>
                    matchBrandChoiceCandidates(articles, offers) }) { => expandedOffers } ?? []
                let rehydrate = { expandedKey: ?String =>
                    let groups = state.groups |> filterMap { group: TaggedCountryGroup =>
                        resolveCountryGroupOffers(group, offers).map { resolved: Array<VendorOffer> =>
                            CountryGroup(group.key, group.label, ArrayList<VendorOffer>(resolved)) }
                    } |> collectArray
                    if (groups.size >= 2) { Some((groups, expandedKey)) } else { None<(Array<CountryGroup>, ?String)> }
                }
                if (isBrandRevealIntent(text)) {
                    if (!offers.isEmpty()) {
                        plan.notices.add(formatBrandReveal(if (narrowed.isEmpty()) { offers } else { narrowed }))
                        plan.brandRevealPending = true
                        if (narrowed.size >= 2) {
                            plan.offerNarrowing = narrowed
                        }
                        plan.countryGroups = rehydrate(state.expanded.map { group: TaggedCountryGroup => group.key })
                        consumed = true
                    }
                } else if (let Some(group) <- matchCountryGroupPick(state, text, pendingChoice.isNone() && state.expanded.isNone())) {
                    if (let Some(resolved) <- resolveCountryGroupOffers(group, offers) && resolved.size == 1 &&
                        !text.contains("?")) {
                        singleGroupPick = resolved[0]
                    } else if (let Some(resolved) <- resolveCountryGroupOffers(group, offers)) {
                        plan.notices.add(formatCountryGroupExpansion(CountryGroup(group.key, group.label,
                            ArrayList<VendorOffer>(resolved)), readChatRepairDiscount(db, chatRow)))
                        if (resolved.size >= 2) {
                            plan.offerNarrowing = resolved
                        }
                        plan.countryGroups = rehydrate(group.key)
                        plan.countryExpanded = true
                        consumed = true
                    }
                }
            }
        }
        let shownOem = row.map { chatRow: Int64 => latestArticle(chatRow) } ?? ""
        let queueNow = queue
        let awaitingItem = firstSome(itemShowingOffers(queueNow, shownOem)) { =>
            queueNow.flatMap { q: PartQueue => q.nextPending() } }
        let awaitingSelection = awaitingItem.map { item: QueueItem => item.status == "searched" } ?? false
        let renderedChoice = readBrandChoiceState(turn.lastAssistant)
        let shownGroupOffers = countryExpandedOffers
        let answeringRendered = awaitingItem.isNone() &&
            (renderedChoice.isSome() || (shownGroupOffers.map { o: Array<VendorOffer> => o.size } ?? 0) > 0)
        if (let Some(chatRow) <- row) {
            let directPick = navPick.isSome() || singleGroupPick.isSome()
            if ((directPick || awaitingSelection || answeringRendered) && !turn.hasImages && !consumed &&
                (directPick || !isVendorExpansionIntent(text))) {
                if (!directPick && awaitingItem.isSome() && isSkipIntent(text)) {
                    let skipped = awaitingItem.getOrThrow()
                    setQueueItemStatus(db, skipped.id, "skipped")
                    plan.notices.add("Пропускаю: ${skipped.query}.")
                    reloadBacklog()
                    consumed = true
                } else {
                    let latestOem = latestArticle(chatRow)
                    let pickOem = navPick.map { p: NavPick => p.oemNumber } ?? latestOem
                    let olderListPick = navPick.map { p: NavPick => p.oemNumber != "" && p.oemNumber != latestOem } ?? false
                    let pickItem = if (olderListPick) {
                        queue.flatMap { q: PartQueue => q.items |> filter { item: QueueItem =>
                            item.status == "searched" && item.searchedArticle == pickOem } |> first }
                    } else {
                        awaitingItem
                    }
                    let explicitOlderPick = olderListPick && (navPick.map { p: NavPick => p.explicit } ?? false)
                    if (explicitOlderPick && pickItem.isNone()) {
                        let settled = queue.flatMap { q: PartQueue => q.items |> filter { item: QueueItem =>
                            (item.status == "selected" || item.status == "skipped") && item.searchedArticle == pickOem } |> first }
                        if (let Some(item) <- settled) {
                            plan.notices.add("По позиции «${item.query}» выбор уже сделан.")
                            plan.answeredByPlanner = true
                            return keepState(plan, queue, cart)
                        }
                    }
                    pickedOlderList = explicitOlderPick
                    let selection = match ((navPick, singleGroupPick)) {
                        case (Some(pick), _) => OfferSelection(pick.offer, "offer_nav", false)
                        case (None, Some(only)) => OfferSelection(only, "single_offer_group", false)
                        case (None, None) =>
                            let offers = offersInPlay(db, chatRow, turn.loyaltyPercent)
                            let choice = firstSome(renderedChoice.flatMap { articles: Array<String> =>
                                matchBrandChoiceCandidates(articles, offers) }) { => shownGroupOffers } ?? []
                            if (!choice.isEmpty()) {
                                matchOfferSelection(text, choice, choice.size)
                            } else if (awaitingSelection) {
                                matchOfferSelection(text, offers, offers.size)
                            } else {
                                OfferSelection(None, "", false)
                            }
                    }
                    if (let Some(offer) <- selection.offer) {
                        let typed = extractQuantity(text)
                        let set = if (typed.isNone()) {
                            setSizeForRequest(readPartSet(db, turn.vin, pickOem), pickItem.map { i: QueueItem => i.query } ??
                                turn.partRequest, offer.name)
                        } else {
                            None<PartSet>
                        }
                        if (let Some(found) <- set) {
                            if (found.count >= 2 && offer.article != "") {
                                plan.setQuantity = SetQuantityPending(offer.article, found.count,
                                    pickItem.map { i: QueueItem => i.id }, navPick.map { p: NavPick => p.reference } ?? "")
                                plan.notices.add(buildSetQuantityQuestion(if (offer.name != "") { offer.name } else {
                                    pickItem.map { i: QueueItem => i.query } ?? "" }, found.count, found.note))
                                plan.queue = queue
                                plan.cart = cart
                                return plan
                            }
                        }
                        let item = offerToCartItem(offer, typed ?? 1, pickItem.map { i: QueueItem => i.id }, pickOem)
                        cart = addCartItems(db, chatRow, [item])
                        if (let Some(picked) <- pickItem) {
                            setQueueItemStatus(db, picked.id, "selected")
                            reloadBacklog()
                        }
                        plan.notices.add("✅ Добавлено в заказ: ${describeCartItem(item)}")
                        consumed = true
                        justPicked = true
                    } else if (selection.ambiguous) {
                        plan.ambiguousCandidates = selection.candidates
                    }
                }
            }
        }
        let queueHop = queueHasQuery(queue, text)
        if (!plan.ambiguous && !consumed && !queueHop && !answeredCarQuestion) {
            let reservationReply = isAwaitingReservationSlot(turn.lastAssistant)
            var listText = applyPartSlang(prepareRequestText(stripVinTokens(text)).text)
            let signal = if (reservationReply) { None<QueueSignal> } else { readQueueSignal(listText, backlog) }
            let signalKind = signal.map { found: QueueSignal => found.kind } ?? ""
            if (let Some(dropped) <- signal.flatMap { found: QueueSignal => found.item }) {
                setQueueItemStatus(db, dropped.id, "skipped")
                plan.notices.add("Хорошо, «${dropped.query}» убираю из списка.")
                reloadBacklog()
                consumed = true
            } else if (signalKind == "reset") {
                listText = stripResetSignal(listText, backlog)
                if (let Some(chatRow) <- plan.chatRowId && backlog.isSome()) {
                    cancelPartQueue(db, chatRow)
                    reloadBacklog()
                }
            }
            if (!consumed && signalKind != "edit" && !reservationReply) {
                let readText = listText
                let (parts, _) = parsePartList(readText)
                let readByModel = { => readParts(readText).flatMap { found: PartExtraction =>
                    if (found.source != "regex" && !found.items.isEmpty()) { found.items } else { None<Array<ExtractedPart>> } } }
                let items = if (parts.size >= 2) {
                    readByModel() ?? (parts |> map { part: String => ExtractedPart(part, part, "high", "", []) } |> collectArray)
                } else if (turn.freshPartRequest && !turn.hasImages && !looksLikeArticle(text)) {
                    readByModel() ?? Array<ExtractedPart>()
                } else {
                    Array<ExtractedPart>()
                }
                if (commitProposedList(plan, turn, applyListScope(listText, items), queue.isSome())) {
                    return keepState(plan, queue, cart)
                }
                let lonePart = if (parts.size < 2 && !turn.hasImages && !isVendorExpansionIntent(text) && !isCheckoutIntent(text) &&
                    !isCartReviewIntent(text) && !isCartRestoreIntent(text) && !isAffirmative(text) && !isNegative(text)) {
                    singlePartQuery(listText)
                } else {
                    None<String>
                }
                if (let Some(query) <- lonePart) {
                    let chatRow = plan.chatRowId ?? chatRowFor(turn.chatId)
                    plan.chatRowId = chatRow
                    let routedAsList = queue.isSome()
                    if (settleSearchedItems(backlog, cart)) {
                        reloadBacklog()
                    }
                    let ambiguity = if (routedAsList) { None<(String, String)> } else { detectAmbiguousPart(text) }
                    if (let Some((ambiguousQuery, axis)) <- ambiguity) {
                        let question = buildSideClarificationQuestion(ambiguousQuery, axis)
                        addPartQueueItems(db, chatRow, [QueueEntry(ambiguousQuery, question: question)], listed: false)
                        reloadBacklog()
                        plan.sideClarifyQueueItemId = backlog.flatMap { q: PartQueue => q.findOpen(ambiguousQuery) }.map {
                            item: QueueItem => item.id }
                        plan.forcedTool = ASK_PART_SIDE_TOOL
                        plan.sideClarify = (ambiguousQuery, axis)
                        plan.notices.add(question)
                        return keepState(plan, queue, cart)
                    }
                    addPartQueueItems(db, chatRow, [QueueEntry(query)], listed: false)
                    reloadBacklog()
                    if (let Some(item) <- backlog.flatMap { q: PartQueue => q.findOpen(query) } && item.status == "pending") {
                        plan.trackedQueueItem = item
                        return keepState(plan, if (routedAsList) { queue } else { None }, cart)
                    }
                }
            }
        }
        plan.queue = queue
        plan.cart = cart
        if (plan.ambiguous) {
            return plan
        }
        if (!consumed && queue.isNone()) {
            if (let Some((query, axis)) <- detectAmbiguousPart(text)) {
                plan.forcedTool = ASK_PART_SIDE_TOOL
                plan.sideClarify = (query, axis)
                plan.notices.add(buildSideClarificationQuestion(query, axis))
                return plan
            }
        }
        let latestShown = firstSome(plan.chatRowId) { => row }.map { chatRow: Int64 => latestArticle(chatRow) } ?? ""
        let showingOffers: ?QueueItem = if (appendedThisTurn) { None<QueueItem> } else { itemShowingOffers(queue, latestShown) }
        let nextSearch: ?QueueItem = if (showingOffers.isSome()) {
            None<QueueItem>
        } else {
            let listedNow = queue
            firstSome(resumeItem) { => listedNow.flatMap { q: PartQueue => q.nextPending() } }
        }
        let movesList = consumed || justPicked || queueHop || answeredCarQuestion || plan.prepareQueue || isQueueNudge(text)
        if (nextSearch.isSome() && !movesList) {
            plan.sideTurn = true
            return plan
        }
        if (showingOffers.isSome() && !consumed && !turn.hasImages && !isQueueNudge(text)) {
            plan.sideTurn = true
        }
        if (let Some(item) <- nextSearch) {
            plan.sideTurn = false
            plan.activeQueueItem = item
            plan.forcedTool = SCRAPE_TOOL
            plan.forcedArgs = jsonOf([("partName1", JsonString(item.query)), ("rawSearchQuery", JsonString(item.query))])
            if (queue.getOrThrow().total >= 2) {
                plan.notices.add("🔎 Позиция ${item.position + 1} из ${queue.getOrThrow().total}: ${item.query}")
            }
            return plan
        }
        if (let Some(open) <- queue && showingOffers.isNone()) {
            var skippedParked = false
            for (item in open.parked()) {
                if (item.detailAsks < 2) {
                    markQueueItemReasked(db, item.id)
                    plan.notices.add(formatDetailReask(item))
                    plan.partDetailPending = item.id
                    plan.answeredByPlanner = true
                    reloadBacklog()
                    plan.queue = queue
                    return plan
                }
                setQueueItemStatus(db, item.id, "skipped")
                plan.notices.add(formatParkedSkip(item))
                skippedParked = true
            }
            if (skippedParked) {
                reloadBacklog()
                plan.queue = queue
            }
        }
        let openItem = queue.flatMap { q: PartQueue => q.current() }
        if (let Some(showing) <- showingOffers && justPicked && pickedOlderList) {
            plan.notices.add("Жду ваш выбор по позиции «${showing.query}».")
            plan.answeredByPlanner = true
            return plan
        }
        let chatRow = plan.chatRowId ?? return plan
        let itemCount = cart.map { c: Cart => c.itemCount } ?? 0
        if (queue.isSome() && openItem.isNone()) {
            completeQueueIfExhausted(db, chatRow)
        }
        if (((queue.isSome() && openItem.isNone()) || justPicked) && itemCount > 0) {
            let companions = kitCheck(chatRow, companionsForCart(db, turn.vin, chatRow, cart.getOrThrow(), queue))
            if (!companions.isEmpty()) {
                let message = buildCompanionsMessage(companions, readRepairDiscountPrompt(db, chatRow).status == "accepted")
                plan.companionsPending = message.pending
                plan.kitAckPending = message.ack
                plan.shopParts = message.shopParts
                plan.notices.add(message.text)
                return plan
            }
            return showFinalShoppingList(plan, itemCount)
        }
        if (itemCount > 0 && turn.lastAssistant.contains(MORE_PARTS_TAG)) {
            if (isCheckoutIntent(text) || isNegative(text) || isDoneAddingParts(text)) {
                return checkout(plan, false)
            }
            if (isAffirmative(text)) {
                plan.notices.add("Напишите, какая запчасть нужна — найду варианты.")
                plan.forcedTool = ASK_MORE_PARTS_TOOL
                plan.morePartsPending = true
                return plan
            }
        }
        let current = cart ?? return plan
        if (isCartRestoreIntent(text)) {
            plan.forcedTool = "restore_to_cart"
            plan.forcedArgs = jsonOf([("partName", JsonString(text))])
            return plan
        }
        if ((isAffirmative(text) || isCheckoutIntent(text)) && current.confirmable()) {
            return checkout(plan, true)
        }
        if (current.status == "awaiting_confirmation" && isCartEditIntent(text)) {
            plan.cart = reopenCart(db, chatRow)
            plan.forcedTool = "remove_from_cart"
            return plan
        }
        if (isNegative(text) && current.status == "awaiting_confirmation") {
            plan.cart = reopenCart(db, chatRow)
            return plan
        }
        if (current.itemCount > 0 && isCheckoutIntent(text)) {
            return checkout(plan, false)
        }
        if (current.itemCount > 0 && isCartReviewIntent(text)) {
            plan.forcedTool = "review_cart"
        }
        plan
    }

    func commitProposedList(plan: CartPlan, turn: CartTurn, items: Array<ExtractedPart>, adding: Bool): Bool {
        if (cleanProposalItems(proposalFromExtraction(items)).isEmpty()) {
            return false
        }
        plan.chatRowId = plan.chatRowId ?? chatRowFor(turn.chatId)
        proposeList(plan, proposalFromExtraction(items, colloquial: { item: ExtractedPart => item.colloquial }), adding)
    }

    func commitConfirmedList(plan: CartPlan, turn: CartTurn, names: Array<String>): Unit {
        let chatRow = plan.chatRowId ?? chatRowFor(turn.chatId)
        plan.chatRowId = chatRow
        let before = getPartQueue(db, chatRow)
        settleSearchedItems(before, getCart(db, chatRow))
        plan.listAppended = before.isSome()
        plan.queue = appendToPartQueue(db, chatRow, names)
        plan.cart = getCart(db, chatRow)
        plan.prepareQueue = plan.queue.isSome()
    }

    func settleSearchedItems(backlog: ?PartQueue, cart: ?Cart): Bool {
        let lines = cart.map { c: Cart => c.items } ?? []
        let articles = HashSet<String>(lines |> flatMap { line: CartItem => [line.oemNumber, line.article] } |>
            filter { value: String => value != "" } |> collectArray)
        let ids = HashSet<Int64>(lines |> filterMap { line: CartItem => line.queueItemId } |> collectArray)
        var changed = false
        for (item in (backlog.map { q: PartQueue => q.items } ?? []) where item.status == "searched") {
            if (ids.contains(item.id) || (item.searchedArticle != "" && articles.contains(item.searchedArticle))) {
                setQueueItemStatus(db, item.id, "selected")
                changed = true
            }
        }
        changed
    }

    func readParts(text: String): ?PartExtraction {
        match (extractParts) {
            case Some(read) => try { read(text) } catch (e: Exception) {
                println("[PartExtract] reader failed (${e.message})")
                None
            }
            case None => task.map { model: TaskModel => extractWithModel(text, model) }
        }
    }

    func navRequestAction(snapshot: OfferNavSnapshot, request: JsonObject): ?NavAction {
        let level = jsonText(request, "level")
        if (parseOfferNavLevel(level).isNone()) {
            return None
        }
        match (request.get("n")) {
            case Some(n: JsonInt) where n.getValue() >= 1 && n.getValue() <= MAX_NAV_ENTRY => offerNavEntry(snapshot, level, n.getValue())
            case Some(_: JsonNull) => offerNavEntry(snapshot, level, None)
            case None => offerNavEntry(snapshot, level, None)
            case _ => None
        }
    }

    func navSnapshotOffer(reference: String): (?VendorOffer, ?String) {
        let parts = reference.split(":")
        if (parts.size != 2) {
            return (None, None)
        }
        let snapshot = loadOfferNav(db, parts[0]) ?? return (None, None)
        match (Int64.tryParse(parts[1])) {
            case Some(index) where index >= 0 && index < snapshot.offers.size => (snapshot.offers[index], snapshot.oemNumber)
            case _ => (None, None)
        }
    }

    func latestArticle(chatRow: Int64): String {
        latestSearch(db, chatRow).map { search: SavedSearch => search.original.article } ?? ""
    }
}

func firstSome<T>(primary: ?T, fallback: () -> ?T): ?T {
    match (primary) {
        case Some(value) => Some(value)
        case None => fallback()
    }
}

func proposeList(plan: CartPlan, entries: Array<ProposalItem>, adding: Bool): Bool {
    let list = cleanProposalItems(entries)
    if (list.isEmpty()) {
        return false
    }
    plan.listProposal = list
    plan.listProposalKeptOpen = false
    plan.sideTurn = false
    plan.answeredByPlanner = true
    plan.notices.add(buildListProposalMessage(list, adding: adding))
    true
}

public func extractWithModel(text: String, model: TaskModel): PartExtraction {
    let extracted = extractPartList(text, model)
    if (extracted.source != "llm") {
        return extracted
    }
    let items = extracted.items |> map { item: ExtractedPart =>
        let named = ExtractedPart(professionalizePartName(item.partName, model)[0], item.raw, item.confidence, item.question,
            item.options)
        named.colloquial = item.colloquial
        named
    } |> collectArray
    PartExtraction(items, extracted.carMentions, extracted.source, extracted.reason)
}

func checkout(plan: CartPlan, confirmed: Bool): CartPlan {
    plan.forcedTool = "checkout_cart"
    plan.forcedArgs = jsonOf([("confirmed", JsonBool(confirmed))])
    plan
}

func askForMoreParts(plan: CartPlan, itemCount: Int64): CartPlan {
    plan.notices.add("В заказе ${itemCount} поз. ${MORE_PARTS_QUESTION}")
    plan.forcedTool = ASK_MORE_PARTS_TOOL
    plan.morePartsPending = true
    plan
}

func showFinalShoppingList(plan: CartPlan, itemCount: Int64): CartPlan {
    plan.notices.add("🛒 Все позиции выбраны (${itemCount} поз.) — итоговый список:")
    checkout(plan, false)
}

func finishList(plan: CartPlan, cart: ?Cart): CartPlan {
    let itemCount = cart.map { c: Cart => c.itemCount } ?? 0
    if (itemCount > 0) { showFinalShoppingList(plan, itemCount) } else { askForMoreParts(plan, itemCount) }
}
