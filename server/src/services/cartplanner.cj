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
    public var partClarify: ?(Array<ExtractedPart>, Int64) = None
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

    public prop answered: Bool {
        get() {
            navView.isSome() || setQuantity.isSome() || companionsPending.isSome() || kitAckPending || sideClarify.isSome() ||
                partClarify.isSome() || countryExpanded || brandRevealPending || ambiguous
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
        public let navRequest: ?JsonObject, public let vin: String) {}
}

func pendingQuestionText(message: String): String {
    let runes = collapseSpaces(stripSystemMetaTags(message).replace("\n", " ")).toRuneArray()
    String(runes[max(0, runes.size - PENDING_QUESTION_CHARS)..])
}

func numbered(names: Array<String>): String {
    String.join((0..names.size) |> map { i: Int64 => "${i + 1}) ${names[i]}" } |> collectArray, delimiter: "\n")
}

func describeProposedList(names: Array<String>): String {
    "Понял, ищу ${names.size} ${if (names.size == 1) { "позицию" } else { "позиции" }} по списку:\n${numbered(names)}" +
        "\n\nИщу по очереди. Если список неверный — скажите."
}

class NavPick {
    NavPick(let offer: VendorOffer, let oemNumber: String, let reference: String) {}
}

public class CartPlanner {
    public CartPlanner(let db: Db, let task: ?TaskModel, let chatRowFor: (String) -> Int64,
        let readReply!: (String, String, Array<(String, String)>) -> ?String = { question: String, reply: String,
            options: Array<(String, String)> => jevReadReply(question, reply, options) },
        let kitCheck!: (Int64, Array<CartCompanion>) -> Array<CartCompanion> = { _: Int64, found: Array<CartCompanion> => found }) {}

    public func plan(turn: CartTurn): CartPlan {
        let plan = CartPlan()
        plan.chatRowId = turn.chatRowId
        let text = turn.text.trimAscii()
        var queue = turn.chatRowId.flatMap { row: Int64 => getPartQueue(db, row) }
        var cart = turn.chatRowId.flatMap { row: Int64 => getCart(db, row) }
        var consumed = false
        var justPicked = false
        var navPick: ?NavPick = None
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
                    navPick = NavPick(snapshot.offers[index], snapshot.oemNumber, "${snapshot.id}:${index}")
                }
            }
        }
        let row = turn.chatRowId
        if (navPick.isNone() && !turn.hasImages) {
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
                        queue = getPartQueue(db, chatRow)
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
                        queue = startPartQueue(db, chatRow, names)
                        plan.notices.add("Подбираю по очереди:\n" + String.join((0..names.size) |> map { i: Int64 =>
                            "${i + 1}) ${names[i]}" } |> collectArray, delimiter: "\n"))
                        consumed = true
                    } else if (answer == Some("no") || answer == Some("done")) {
                        plan.queue = queue
                        plan.cart = cart
                        return finishList(plan, cart, answer == Some("done"))
                    }
                }
            }
            if (row.isSome()) {
                if (readKitAckTag(turn.lastAssistant) && !consumed && (cart.map { c: Cart => c.itemCount } ?? 0) > 0) {
                    if (let Some(answer) <- readKitAckAnswer(text)) {
                        plan.queue = queue
                        plan.cart = cart
                        return finishList(plan, cart, answer == "done")
                    }
                }
            }
        }
        if (!consumed) {
            if (let Some((query, axis)) <- readSideClarifyState(turn.lastAssistant)) {
                if (let Some(queries) <- resolveSideAnswer(query, axis, text)) {
                    let chatRow = row ?? chatRowFor(turn.chatId)
                    plan.chatRowId = chatRow
                    if (queries.size == 1) {
                        plan.forcedTool = SCRAPE_TOOL
                        plan.forcedArgs = jsonOf([("partName1", JsonString(queries[0])), ("rawSearchQuery", JsonString(queries[0]))])
                        plan.queue = queue
                        plan.cart = cart
                        return plan
                    }
                    queue = startPartQueue(db, chatRow, queries)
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
                    if (commitProposedList(plan, turn, items, task.isSome())) {
                        plan.queue = queue
                        plan.cart = cart
                        return plan
                    }
                    queue = plan.queue
                    cart = plan.cart
                    consumed = true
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
                    if (let Some(resolved) <- resolveCountryGroupOffers(group, offers)) {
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
        let awaitingItem = queue.flatMap { q: PartQueue => q.current() }
        let awaitingSelection = awaitingItem.map { item: QueueItem => item.status == "searched" } ?? false
        let renderedChoice = readBrandChoiceState(turn.lastAssistant)
        let shownGroupOffers = countryExpandedOffers
        let answeringRendered = awaitingItem.isNone() &&
            (renderedChoice.isSome() || (shownGroupOffers.map { o: Array<VendorOffer> => o.size } ?? 0) > 0)
        if (let Some(chatRow) <- row) {
            if ((navPick.isSome() || awaitingSelection || answeringRendered) && !turn.hasImages && !consumed &&
                (navPick.isSome() || !isVendorExpansionIntent(text))) {
                if (navPick.isNone() && awaitingItem.isSome() && isSkipIntent(text)) {
                    let skipped = awaitingItem.getOrThrow()
                    setQueueItemStatus(db, skipped.id, "skipped")
                    plan.notices.add("Пропускаю: ${skipped.query}.")
                    queue = getPartQueue(db, chatRow)
                    consumed = true
                } else {
                    let latestOem = latestArticle(chatRow)
                    let pickOem = navPick.map { p: NavPick => p.oemNumber } ?? latestOem
                    let pickItem = if (navPick.map { p: NavPick => p.oemNumber != "" && p.oemNumber != latestOem } ?? false) {
                        None<QueueItem>
                    } else {
                        awaitingItem
                    }
                    let selection = match (navPick) {
                        case Some(pick) => OfferSelection(pick.offer, "offer_nav", false)
                        case None =>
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
                            queue = getPartQueue(db, chatRow)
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
        if (!plan.ambiguous && !consumed && !isAwaitingReservationSlot(turn.lastAssistant)) {
            let listText = stripVinTokens(text)
            let (parts, _) = parsePartList(listText)
            if (parts.size >= 2) {
                var items = parts |> map { part: String => ExtractedPart(part, part, "high", "", []) } |> collectArray
                var professional = false
                if (let Some(model) <- task) {
                    let extracted = extractPartList(listText, model)
                    if (extracted.source == "llm" && !extracted.items.isEmpty()) {
                        items = extracted.items
                        professional = true
                    }
                }
                if (commitProposedList(plan, turn, items, professional)) {
                    plan.queue = queue
                    plan.cart = cart
                    return plan
                }
                queue = plan.queue
                cart = plan.cart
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
        let pending = queue.flatMap { q: PartQueue => q.current() }
        if (let Some(item) <- pending) {
            if (item.status == "pending") {
                plan.activeQueueItem = item
                plan.forcedTool = SCRAPE_TOOL
                plan.forcedArgs = jsonOf([("partName1", JsonString(item.query)), ("rawSearchQuery", JsonString(item.query))])
                plan.notices.add("🔎 Позиция ${item.position + 1} из ${queue.getOrThrow().total}: ${item.query}")
                return plan
            }
        }
        let chatRow = plan.chatRowId ?? return plan
        let itemCount = cart.map { c: Cart => c.itemCount } ?? 0
        if (queue.isSome() && pending.isNone()) {
            completeQueueIfExhausted(db, chatRow)
            if (itemCount > 0 && !justPicked) {
                return checkout(plan, false)
            }
        }
        if (justPicked && itemCount > 0) {
            let companions = kitCheck(chatRow, companionsForCart(db, turn.vin, chatRow, cart.getOrThrow(), queue))
            if (!companions.isEmpty()) {
                let message = buildCompanionsMessage(companions, readRepairDiscountPrompt(db, chatRow).status == "accepted")
                plan.companionsPending = message.pending
                plan.kitAckPending = message.ack
                plan.shopParts = message.shopParts
                plan.notices.add(message.text)
                return plan
            }
            return askForMoreParts(plan, itemCount)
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

    func commitProposedList(plan: CartPlan, turn: CartTurn, items: Array<ExtractedPart>, professional: Bool): Bool {
        let chatRow = plan.chatRowId ?? chatRowFor(turn.chatId)
        plan.chatRowId = chatRow
        let uncertain = firstUncertainIndex(items)
        if (uncertain >= 0) {
            plan.forcedTool = ASK_PART_CLARIFY_TOOL
            plan.partClarify = (items, uncertain)
            plan.notices.add(items[uncertain].question)
            return true
        }
        let names = items |> map { item: ExtractedPart =>
            match (task) {
                case Some(model) where professional => professionalizePartName(item.partName, model)[0]
                case _ => item.partName
            }
        } |> collectArray
        plan.queue = startPartQueue(db, chatRow, names)
        plan.cart = getCart(db, chatRow)
        if (names.size >= 2) {
            plan.notices.add(describeProposedList(names))
        }
        false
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

func checkout(plan: CartPlan, confirmed: Bool): CartPlan {
    plan.forcedTool = "checkout_cart"
    plan.forcedArgs = jsonOf([("confirmed", JsonBool(confirmed))])
    plan
}

func askForMoreParts(plan: CartPlan, itemCount: Int64): CartPlan {
    plan.notices.add("🛒 В заказе: ${itemCount} поз.\n\n${MORE_PARTS_QUESTION}")
    plan.forcedTool = ASK_MORE_PARTS_TOOL
    plan.morePartsPending = true
    plan
}

func finishList(plan: CartPlan, cart: ?Cart, done: Bool): CartPlan {
    let itemCount = cart.map { c: Cart => c.itemCount } ?? 0
    if (done && itemCount > 0) {
        return checkout(plan, false)
    }
    askForMoreParts(plan, itemCount)
}
