package carmax_server.services

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.util.*

@Test
class OfferChoicesTest {
    @TestCase
    func readsCountryGroupsOutOfTheReply(): Unit {
        let text = "Нашёл варианты для Toyota Camry.\n\n1) Японские — 2 варианта (есть оригинал)\n💰 12 000 – 18 000 ₸\n" +
            "📍 Наличие: Астана — сегодня\n\n2) Корейские — 1 вариант\n💰 9 500 ₸\n📍 Наличие: Алматы\n\n" +
            "Подскажите, какой вариант подходит, и я оформлю заказ."
        let choices = parseOfferChoices(text).getOrThrow()
        @Expect(choices.before, "Нашёл варианты для Toyota Camry.")
        @Expect(choices.after, "Подскажите, какой вариант подходит, и я оформлю заказ.")
        @Expect(choices.entries.size, 2)
        let first = choices.entries[0]
        @Expect("${first.kind}|${first.title}|${first.variantCount}|${first.hasOriginal}", "country|Японские|2|true")
        @Expect("${first.price}|${first.city}|${first.timing}", "12 000 – 18 000 ₸|Астана|сегодня")
        @Expect(first.reply, "Японские")
        @Expect("${choices.entries[1].city}|${choices.entries[1].timing}", "Алматы|")
    }

    @TestCase
    func readsOffersSectionsAndArticles(): Unit {
        let text = "Тормозные колодки — 3 варианта\n1) Колодки TRW — оригинал\nАртикул: GDB3425 (оригинал)\n💰 12 000 ₸\n" +
            "📍 Наличие: завтра\n\nНовые варианты с других складов\n\n2) Колодки CTR\n💰 9 000 ₸\n3) Колодки DENSO\n💰 8 000 ₸\n" +
            "Есть ещё 2. Напишите «покажи ещё», чтобы увидеть остальные."
        let choices = parseOfferChoices(text).getOrThrow()
        @Expect(choices.header, "")
        @Expect(choices.before, "Тормозные колодки — 3 варианта")
        let expanded = parseOfferChoices("Готово.\n\nНемецкие — 1 вариант\n1) Колодки ATE\n💰 15 000 ₸").getOrThrow()
        @Expect("${expanded.header}|${expanded.before}", "Немецкие — 1 вариант|Готово.")
        let first = choices.entries[0]
        @Expect("${first.kind}|${first.title}|${first.hasOriginal}|${first.timing}|${first.section}", "offer|Колодки TRW|true|завтра|")
        @Expect(first.articles.toArray().map { found: (String, String) => "${found[0]}|${found[1]}" }, ["GDB3425|оригинал"])
        @Expect(first.reply, "Вариант 1")
        @Expect(choices.entries[1].section, "Новые варианты с других складов")
        @Expect(choices.entries[2].section, "Новые варианты с других складов")
        @Expect(choices.after, "Есть ещё 2. Напишите «покажи ещё», чтобы увидеть остальные.")
        @Expect(parseOfferChoices("1) просто список\n2) без цен").isNone(), true)
    }

    @TestCase
    func offersTheRepliesThePlannerUnderstands(): Unit {
        @Expect(fixedReplyChoices("Итого 12 000 ₸.\n${CART_CONFIRM_QUESTION}").map { c: (String, String) => c[1] },
            ["Да, подтверждаю заказ", "Нет, хочу изменить заказ"])
        @Expect(fixedReplyChoices("🔧 Для установки (колодки) обычно нужны ещё:\n\n1) Смазка\n\n${COMPANIONS_QUESTION}").map {
            c: (String, String) => c[1] }, [COMPANIONS_YES_REPLY, COMPANIONS_NO_REPLY])
        @Expect(fixedReplyChoices("✅ Уже есть в комплекте\n\n${KIT_INCLUDED_NOTE}").map { c: (String, String) => c[1] },
            [KIT_ACK_REPLY])
        @Expect(fixedReplyChoices("Колодки продаются комплектом.\n\n${SET_QUANTITY_QUESTION} Обычно берут 4 шт.").map {
            c: (String, String) => c[0] }, ["4 шт — комплект", "1 шт"])
        @Expect(fixedReplyChoices("Чем ещё помочь?").isEmpty(), true)
        let reply = JsonObject()
        putChoices(reply, "Итого.\n${CART_CONFIRM_QUESTION}")
        @Expect(jsonObjects(reply.get("replyChoices")).size, 2)
        @Expect(reply.get("offerChoices").isNone(), true)
    }
}
