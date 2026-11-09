package carmax_server.util

import std.unicode.*
import std.unittest.*
import std.unittest.testmacro.*

const CHATTER_QUESTION = "Уточните, пожалуйста: рулевая тяга нужна левая или правая?"
const CHATTER_LEAK = "The clarifying question is already displayed above. Please select or write your answer so we can continue with the search!"

@Test
class ClientTextTest {
    @TestCase
    func dropsSupplierNamesAndTheTierSentence(): Unit {
        let out = sanitizeClientText("Варианты передней правой стойки стабилизатора. Результаты Rossko показаны первыми. Все предложения прошли проверку совместимости.")
        @Expect(out, "Варианты передней правой стойки стабилизатора. Все предложения прошли проверку совместимости.")
        @Expect(sanitizeClientText("Могу проверить у Alatrade, Shatem и Autotrade."), "Могу проверить на других складах.")
        @Expect(sanitizeClientText("Если хотите, могу проверить также Rossko."), "Если хотите, могу проверить также другого склада.")
        for (name in ["Росско", "Шатем", "Каррета", "Exist", "автотрейд"]) {
            @Expect(stripSupplierNames("Проверил ${name} сейчас.").contains(name), false)
        }
        @Expect(stripSupplierNames("Offers from Rossko are shown first. Ок"), " Ок")
        @Expect(stripSupplierNames("Склад — это наш поставщик. Ок"), "Склад  Ок")
        @Expect(stripSupplierNames("Existing parts"), "Existing parts")
    }

    @TestCase
    func dropsArticlesAndTheirLabels(): Unit {
        @Expect(sanitizeClientText("1) 555, артикул SL-3640 — 7 300 ₸\n2) 555, артикул SL-3640-M — 8 500 ₸"), "1) 555 — 7 300 ₸\n2) 555 — 8 500 ₸")
        let prose = sanitizeClientText("Это OEM 12305-0T050, аналог Asva 0112-NZE121RH.")
        @Expect(prose.contains("12305-0T050") || prose.contains("0112-NZE121RH"), false)
        @Expect(prose.contains("Asva"), true)
        let offer = sanitizeClientText("1) CTR\n🔧 / CLT-29 Стойка стабилизатора")
        @Expect(offer.contains("CLT-29"), false)
        @Expect(offer.contains("Стойка стабилизатора"), true)
        @Expect(stripArticleNumbers("3) 555"), "3) 555")
        @Expect(sanitizeClientText("Артикул SL-3640 сохранён в заказе.", allowArticles: true).contains("SL-3640"), true)
    }

    @TestCase
    func keepsWhatACustomerNeedsToRead(): Unit {
        for (text in ["💰 7 300 ₸\n📍 В Астане — доступна сегодня, 19 августа 2026 года, с 14:40 до 16:10",
            "Записал вас на 203APF01 сегодня в 14:00.", "сальник дифференциала! 35x55x9/15.5 Toyota Avensis/Corolla",
            "✅ Добавлено в заказ: SUFIX Стойка стабилизатора | перед прав/лев |", "Итого: 12 400 ₸",
            "Наши функции работают, functions отдельно не упоминаем.", "Наличие на складах в Астане — сегодня."]) {
            @Expect(sanitizeClientText(text), text)
        }
    }

    @TestCase
    func removesToolCallsWrittenAsProse(): Unit {
        let leaked = "Похоже, сервис не принял формат времени. Повторяю запись на 19:00 сегодня.\n" +
            " to=functions.make_reservation code:\n" +
            "{\"date\":\"2026-08-19\",\"time\":\"19:00\",\"vin\":\"\",\"licensePlate\":\"203AND01\",\"repairPartsIds\":[\"26\"]}\n" +
            "Номер автомобиля получил."
        let out = sanitizeClientText(leaked)
        for (secret in ["to=functions", "make_reservation", "repairPartsIds", "licensePlate"]) {
            @Expect(out.contains(secret), false)
        }
        @Expect(out.contains("Повторяю запись на 19:00 сегодня.") && out.contains("Номер автомобиля получил."), true)
        @Expect(sanitizeClientText("<|channel|>commentary<|message|>Готово."), "commentary Готово.")
        @Expect(sanitizeClientText("Ок. functions.order_parts({\"partNumbers\":[]}) Готово."), "Ок. Готово.")
    }

    @TestCase
    func flagsLeakedIdentifiers(): Unit {
        let raw = "Результаты Rossko показаны первыми. 555, артикул SL-3640-M — 8 500 ₸"
        @Expect(hasLeakedIdentifiers(raw), true)
        @Expect(hasLeakedIdentifiers(sanitizeClientText(raw)), false)
    }

    @TestCase
    func saysWarehouseInsteadOfSupplier(): Unit {
        for ((input, expected) in [("Могу проверить наличие у поставщиков.", "Могу проверить наличие на складах."),
            ("Проверю у другого поставщика.", "Проверю на другом складе."), ("Проверю у наших поставщиков.", "Проверю на наших складах."),
            ("Поставщики уже ответили.", "Склады уже ответили."), ("Цены поставщиков выросли.", "Цены складов выросли."),
            ("Данных каталога поставщика нет.", "Данных каталога склада нет."), ("информация о поставщике", "информация о складе"),
            ("разослал поставщикам запрос", "разослал складам запрос"), ("Это наш поставщик.", "Это наш склад."),
            ("Работаем с поставщиком напрямую.", "Работаем со складом напрямую."), ("связались с поставщиками", "связались со складами"),
            ("поставщики", "склады"), ("Поставщик подтвердил.", "Склад подтвердил."), ("", "")]) {
            @Expect(supplierWordToWarehouse(input), expected)
        }
        for (generated in ["Сейчас уточню у поставщиков и вернусь.", "Наш поставщик обещает доставку завтра.",
            "Свяжусь с поставщиками по этой позиции.", "Могу проверить наличие у других поставщиков по запросу."]) {
            @Expect(sanitizeClientText(generated).toLower().contains("поставщ"), false)
        }
    }

    @TestCase
    func dropsSystemChatterButKeepsAnswers(): Unit {
        @Expect(stripSystemChatter("${CHATTER_QUESTION}\n\n${CHATTER_LEAK}"), CHATTER_QUESTION)
        @Expect(sanitizeClientText("${CHATTER_QUESTION}\n\n${CHATTER_LEAK}"), CHATTER_QUESTION)
        @Expect(stripSystemChatter("${CHATTER_QUESTION}\n${CHATTER_LEAK}"), CHATTER_QUESTION)
        for (chatter in ["[SYSTEM_META: country_group=\"%5B%5D\"]", "I have printed the list above your reply.",
            "The customer has already answered this question.", "Do not call any other tool this turn.",
            "Вопрос уже показан выше, ждём ответа клиента.", "Клиенту уже показан список."]) {
            @Expect(stripSystemChatter("${CHATTER_QUESTION}\n\n${chatter}"), CHATTER_QUESTION)
        }
        for (answer in ["🔎 Позиция 2 из 5: Тяга рулевая\n\n1) Корейские — 2 варианта\n 💰 6 000 ₸\n📍 Наличие: Астана",
            "На вашем автомобиле установлена рулевая рейка. Вам нужна рулевая тяга.",
            "Please send the 17-character VIN of your car so I can find the right part.",
            "Your order is placed. You can track it in your account.", "Выберите подходящий вариант из списка выше.",
            "⚠️ The search took too long or a service was unavailable. Please try again in a moment."]) {
            @Expect(stripSystemChatter(answer), answer)
        }
    }

    @TestCase
    func removesWarehouseStreetsButNotOurShops(): Unit {
        @Expect(stripStreetAddresses("7 035 ₸ 6 700 ₸ — Астана пр. Акжол 30"), "7 035 ₸ 6 700 ₸ — Астана")
        @Expect(stripStreetAddresses("Астана, ул. Абая 12/1"), "Астана")
        @Expect(stripStreetAddresses("Алматы просп. Райымбека 221а"), "Алматы")
        @Expect(sanitizeClientText("3) Тяга рулевая\n 6 700 ₸ — Астана пр. Акжол 30").contains("Акжол"), false)
        for (keep in ["Привезём в пр. 2 дня", "📍 Наличие: Астана — сегодня", "Позиция 2 из 5", "Итого: 8 500 ₸",
            "Магазин: Астана, ул. Петрова 28", "Сервис: ул. Петрова 23"]) {
            @Expect(stripStreetAddresses(keep), keep)
        }
        @Expect(sanitizeClientText("Магазин: Астана, ул. Петрова 28").contains("ул. Петрова 28"), true)
    }
}
