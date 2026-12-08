package carmax_server.services

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.parts.*
import carmax_server.util.*

let CHATTER_QUESTION = "Уточните, пожалуйста: рулевая тяга нужна левая или правая?"
let CHATTER_LEAK = "The clarifying question is already displayed above. Please select or write your answer so we can continue " +
    "with the search!"

func failing(texts: Array<String>, check: (String) -> Bool): Array<String> {
    texts |> filter { text: String => !check(text) } |> collectArray
}

func articleOffer(brand: String, article: String, price: Int64, original!: Bool = false): VendorOffer {
    let stock = Stock()
    stock.partPrice = JsonInt(price)
    stock.city = "Астана"
    stock.availability = JsonInt(3)
    let offer = VendorOffer()
    offer.brand = brand
    offer.article = article
    offer.isOriginal = original
    offer.stocks.add(stock)
    offer
}

let ARTICLE_OFFERS = [articleOffer("LYNX", "90915-YZZE1", 9000, original: true), articleOffer("LYNX", "LC-1234", 3000)]

@Test
class MaxibotParityTest {
    @TestCase
    func readsCartEditsAndLetsRealSearchesThrough(): Unit {
        @Expect(isCartEditIntent("нет мне нужен только один датчик"), true)
        @Expect(failing(["мне нужен только один", "оставьте только одну", "оставь один", "хватит одного", "достаточно одной",
            "нужен лишь один датчик", "I only need one", "just one please"], isCartEditIntent), Array<String>())
        @Expect(failing(["убери вторую позицию", "уберите один датчик", "удали 2", "удалите вторую", "исключите второй",
            "снимите одну позицию", "второй лишний", "remove the second one", "delete line 2", "drop the second"],
            isCartEditIntent), Array<String>())
        @Expect(failing(["нет, ещё нужны колодки", "мне нужен ещё воздушный фильтр", "добавьте свечи", "also need brake pads",
            "да", "нет", "всё верно", "оформляйте", "", "покажи ещё варианты", "проверить другие склады", "какие ещё есть"],
            { text: String => !isCartEditIntent(text) }), Array<String>())
    }

    @TestCase
    func readsTypedRepairDiscountAnswers(): Unit {
        @Expect(failing(["да", "Да", "ага", "конечно", "давайте", "ok", "yes", "Да, ремонт у вас"],
            { text: String => readYesNoReply(text) == Some("accepted") }), Array<String>())
        @Expect(failing(["нет", "Нет", "неа", "no", "не надо", "не нужно", "Нет, только запчасть"],
            { text: String => readYesNoReply(text) == Some("declined") }), Array<String>())
        @Expect(failing(["дайте масляный фильтр", "нету времени ждать", "нужен фильтр", "окно не закрывается",
            "масляный фильтр на камри", "", "возможно"], { text: String => readYesNoReply(text).isNone() }), Array<String>())
        @Expect(parseRepairDiscountAnswer(""), None<String>)
    }

    @TestCase
    func dropsSystemChatterAndKeepsAnswers(): Unit {
        @Expect(stripSystemChatter("${CHATTER_QUESTION}\n\n${CHATTER_LEAK}"), CHATTER_QUESTION)
        @Expect(sanitizeClientText("${CHATTER_QUESTION}\n\n${CHATTER_LEAK}"), CHATTER_QUESTION)
        @Expect(stripSystemChatter("${CHATTER_QUESTION}\n${CHATTER_LEAK}"), CHATTER_QUESTION)
        @Expect(failing(["[SYSTEM_META: country_group=\"%5B%5D\"]", "I have printed the list above your reply.",
            "The customer has already answered this question.", "Do not call any other tool this turn.",
            "Вопрос уже показан выше, ждём ответа клиента.", "Клиенту уже показан список."],
            { chatter: String => stripSystemChatter("${CHATTER_QUESTION}\n\n${chatter}") == CHATTER_QUESTION }), Array<String>())
        @Expect(failing(["🔎 Позиция 2 из 5: Тяга рулевая\n\n1) Корейские — 2 варианта\n 💰 6 000 ₸\n📍 Наличие: Астана",
            "На вашем автомобиле установлена рулевая рейка. Вам нужна рулевая тяга.",
            "Please send the 17-character VIN of your car so I can find the right part.",
            "Your order is placed. You can track it in your account.", "Выберите подходящий вариант из списка выше.",
            "⚠️ The search took too long or a service was unavailable. Please try again in a moment."],
            { answer: String => stripSystemChatter(answer) == answer }), Array<String>())
    }

    @TestCase
    func showsTheCityButNeverAWarehouseStreet(): Unit {
        let item = CartItem()
        item.partName = "Тяга рулевая"
        item.partPrice = 6700.0
        item.deliveryLabel = "Астана пр. Акжол 30"
        let summary = formatCartSummary(Cart(1, "open", [item], "", None), 0.0)
        @Expect(summary.contains("— Астана"), true)
        @Expect(summary.contains("Акжол") || summary.contains("пр."), false)
        @Expect(stripStreetAddresses("7 035 ₸ 6 700 ₸ — Астана пр. Акжол 30"), "7 035 ₸ 6 700 ₸ — Астана")
        @Expect(stripStreetAddresses("Астана, ул. Абая 12/1"), "Астана")
        @Expect(stripStreetAddresses("Алматы просп. Райымбека 221а"), "Алматы")
        @Expect(sanitizeClientText("3) Тяга рулевая\n 6 700 ₸ — Астана пр. Акжол 30").contains("Акжол"), false)
        @Expect(failing(["Привезём в пр. 2 дня", "📍 Наличие: Астана — сегодня", "Позиция 2 из 5", "Итого: 8 500 ₸"],
            { keep: String => stripStreetAddresses(keep) == keep }), Array<String>())
        let block = formatRepairArrivalAddresses()
        @Expect(stripStreetAddresses(block), block)
        @Expect(sanitizeClientText(block).contains("ул. Петрова 28"), true)
    }

    @TestCase
    func opensTheListWithTheOemNumberAndShowsArticles(): Unit {
        let text = formatCountryGroupSummary(ARTICLE_OFFERS, 0.0)
        @Expect(text.split("\n")[0], "OEM-номер: 90915-YZZE1")
        @Expect(text.contains("Артикул: 90915-YZZE1"), true)
        @Expect(text.contains("Артикул: LC-1234"), true)
        let parsed = parseOfferChoices(text).getOrThrow()
        let articles = parsed.entries |> flatMap { entry: OfferChoice => entry.articles.toArray() } |>
            map { found: (String, String) => found[0] } |> collectArray
        @Expect(articles, ["90915-YZZE1", "LC-1234"])
        @Expect(parsed.before.contains("OEM-номер: 90915-YZZE1"), true)
    }

    @TestCase
    func keepsShownNumbersAndDropsInventedOnes(): Unit {
        let list = formatCountryGroupSummary(ARTICLE_OFFERS, 0.0)
        let allow = collectShownArticles([list])
        let reply = sanitizeClientText("${list}\n\nАртикул аналога LYNX — LC-1234, а ещё подойдёт ZX-99881.", shownArticles: allow)
        @Expect(reply.contains("Артикул: LC-1234"), true)
        @Expect(reply.contains("OEM-номер: 90915-YZZE1"), true)
        @Expect(reply.contains("LC-1234, а ещё"), true)
        @Expect(reply.contains("ZX-99881"), false)
        let stripped = sanitizeClientText(list)
        @Expect(stripped.contains("Артикул") || stripped.contains("OEM-номер") || stripped.contains("LC-1234") ||
            stripped.contains("YZZE1"), false)
        @Expect(parseOfferChoices(stripped).getOrThrow().entries.size, parseOfferChoices(list).getOrThrow().entries.size)
        let typed = collectShownArticles(["Нужен фильтр 90915-YZZE1"])
        @Expect(sanitizeClientText("Ищу по номеру 90915-YZZE1.", shownArticles: typed).contains("90915-YZZE1"), true)
        @Expect(sanitizeClientText("Артикул SL-3640 сохранён в заказе.", allowArticles: true).contains("SL-3640"), true)
    }
}
