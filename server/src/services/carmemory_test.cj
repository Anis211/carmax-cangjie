package carmax_server.services

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.parts.*
import carmax_server.util.*

let ENGINE_QUESTION = "Подскажите, пожалуйста, объём двигателя вашего Lexus GS300 2012 — например 1.4 или 1.6."

func carText(car: ?RememberedCar): String {
    match (car) {
        case Some(found) => "${found.make}|${found.model}|${found.year}|${found.engine}|${found.engineUnknown}"
        case None => "none"
    }
}

func said(role: String, text: String): JsonObject {
    jsonObjectOf([("role", JsonString(role)), ("text", JsonString(text))])
}

func lexus(engine!: String = ""): RememberedCar {
    RememberedCar("Lexus", "GS300", 2012, engine)
}

func cartLine(name: String, oem: String): CartItem {
    let item = CartItem()
    item.partName = name
    item.oemNumber = oem
    item
}

@Test
class CarMemoryTest {
    @TestCase
    func readsOneMessage(): Unit {
        @Expect(carText(readCarFacts("найди оем запчасти на lexus gs300 2012 сальник коленвала задний, проставка пружины передняя, " +
            "опора шаровая, граната внутреня")), "Lexus|gs300|Some(2012)||false")
        @Expect(carText(readCarFacts("2.5", lastAssistant: ENGINE_QUESTION)), "||None|2.5|false")
        @Expect(carText(readCarFacts("2,5 литра", lastAssistant: ENGINE_QUESTION)), "||None|2.5|false")
        @Expect(carText(readCarFacts("не знаю", lastAssistant: ENGINE_QUESTION)), "||None||true")
        @Expect(carText(readCarFacts("2.5")), "none")
        @Expect(carText(readCarFacts("Lexus GS300 2012, 3.0", lastAssistant: buildCarDetailsQuestion("car"))),
            "Lexus|GS300|Some(2012)|3.0|false")
        @Expect(carText(readCarFacts("JTHBE96S520012345")), "none")
    }

    @TestCase
    func remembersAcrossTurns(): Unit {
        var car = mergeCar(None, RememberedCar("Lexus", "gs300", 2012, ""))
        car = mergeCar(car, RememberedCar("", "", None, "2.5"))
        @Expect(carText(car), "Lexus|gs300|Some(2012)|2.5|false")
        car = mergeCar(car, RememberedCar("Lexus", "GS300", 2012, "3.0"))
        @Expect(car.getOrThrow().engine, "3.0")
        @Expect(carText(mergeCar(lexus(engine: "3.0"), RememberedCar("Toyota", "Camry", None, ""))), "Toyota|Camry|None||false")
        @Expect(carText(mergeCar(lexus(), RememberedCar("Toyota", "", None, ""))), "Lexus|GS300|Some(2012)||false")
        @Expect(carText(mergeCar(RememberedCar("Lexus", "gs300", 2012, ""), RememberedCar("Lexus", "GS 300", None, "3.0"))),
            "Lexus|GS 300|Some(2012)|3.0|false")
        @Expect(carDetailsGap(lexus(engine: "2.5")), "")
        @Expect(lexus(engine: "2.5").descriptor, "Lexus GS300 2012 2.5")
    }

    @TestCase
    func searchesWithWhatTheCustomerSaid(): Unit {
        let consulted = ArrayList<Bool>()
        let complete = describedCarFor(lexus(engine: "2.5"), { =>
            consulted.add(true)
            None<CarContext>
        })
        @Expect(consulted.isEmpty(), true)
        @Expect(carText(complete), "Lexus|GS300|Some(2012)|2.5|false")
        let filled = describedCarFor(RememberedCar("Lexus", "GS300", None, "2.5"), { =>
            CarContext("model", "Lexus", "GS 300", 2012, "3.5", [])
        })
        @Expect(carText(filled), "Lexus|GS300|Some(2012)|2.5|false")
        @Expect(carText(describedCarFor(None, { => CarContext("model", "Kia", "Rio", 2019, "", []) })), "Kia|Rio|Some(2019)||false")
        @Expect(describedCarFor(lexus(), { => CarContext("model", "Lexus", "GS300", 2012, "3.0", []) }).getOrThrow().engine, "")
        @Expect(describedCarFor(None, { => CarContext("model", "Lexus", "GS300", 2012, "3.0", []) }).getOrThrow().engine, "")
    }

    @TestCase
    func replaysTheTranscriptFromHistory(): Unit {
        let history = ArrayList<JsonObject>([
            said("user", "найди оем запчасти на lexus gs300 2012 сальник коленвала задний, проставка пружины передняя, опора шаровая " +
                "передняя правая, граната внутреняя правая"),
            said("assistant", "Правильно понял, нужны детали: …"),
            said("user", "Да, всё верно"),
            said("assistant", "Прежде чем искать «сальник коленвала задний» — ремонт будете делать у нас в сервисе? …"),
            said("user", "la"),
            said("assistant", "…"),
            said("user", "да"),
            said("assistant", "Проверяем наличие на складах…"),
            said("user", "чо там по запчастям моим"),
            said("assistant", "Подскажите, пожалуйста, объём двигателя вашего Lexus gs300 2012 — например 1.4 или 1.6. Он нужен, " +
                "чтобы деталь точно подошла.")])
        let car = carFromConversation(history, "2.5")
        @Expect(carText(car), "Lexus|gs300|Some(2012)|2.5|false")
        @Expect(carDetailsGap(car), "")
        let before = carFromConversation(ArrayList<JsonObject>(history.toArray()[..9]), "")
        @Expect(carDetailsGap(before), "engine")
    }

    @TestCase
    func asksOnlyWhatIsMissing(): Unit {
        @Expect(carDetailsGap(None), "car")
        @Expect(carDetailsGap(RememberedCar("Lexus", "GS300", None, "")), "year")
        @Expect(carDetailsGap(lexus()), "engine")
        @Expect(carDetailsGap(lexus(engine: "3.0")), "")
        @Expect(describedCarComplete(lexus()), false)
        @Expect(describedCarComplete(lexus(), engineAsked: true), true)
        @Expect(carDetailsGap(lexus(), engineAsked: true), "")
        let engine = buildCarDetailsQuestion("engine", car: lexus())
        @Expect(engine.contains("Какой объём двигателя у вашего Lexus GS300 2012?"), true)
        @Expect(engine.contains("«не знаю»"), true)
        @Expect(askedAboutEngine(engine), true)
        for (gap in ["car", "year"]) {
            let text = buildCarDetailsQuestion(gap, car: RememberedCar("Lexus", "GS300", None, ""), partName: "сальник")
            @Expect(text.contains("по VIN подбор точнее"), true)
            @Expect(text.contains("«сальник»"), true)
        }
        @Expect(buildCarDetailsQuestion("car").contains("марку, модель, год выпуска и объём двигателя"), true)
        @Expect(buildCarDetailsQuestion("car").contains("Lexus"), false)
        @Expect(readCarQuestionTag("Вопрос\n${buildCarQuestionTag("сальник коленчатого вала задний")}"),
            Some("сальник коленчатого вала задний"))
        @Expect(readCarQuestionTag("Вопрос").isNone(), true)
        let stored = RememberedCar.fromJson(jsonObjectOf([("make", JsonString(" Lexus ")), ("model", JsonString("GS300")),
            ("year", JsonString("2012"))]))
        @Expect(carText(stored), "Lexus|GS300|Some(2012)||false")
        @Expect(RememberedCar.fromJson(jsonObjectOf([("make", JsonString("Lexus"))])).isNone(), true)
    }

    @TestCase
    func warnsAboutWebFoundNumbersAtTheReadBack(): Unit {
        let cart = Cart(1, "open", [cartLine("Колодки тормозные передние", "0446533450"), cartLine("Фильтр масляный", "90915-YZZE1")],
            "", None)
        let cautioned = HashSet<String>([normalizeArticle("04465-33450")])
        let items = cautionedCartItems(cart, cautioned)
        @Expect(items |> map { item: CartItem => item.partName } |> collectArray, ["Колодки тормозные передние"])
        @Expect(cautionedCartItems(cart, HashSet<String>()).isEmpty(), true)
        @Expect(buildCompatibilityNotice([]), "")
        let text = buildCompatibilityNotice(items, policy: "")
        @Expect(text.contains("«Колодки тормозные передние»"), true)
        @Expect(text.contains("может подойти не на 100%"), true)
        @Expect(text.contains("\n\n"), false)
        @Expect(buildCompatibilityNotice(items, policy: "Возврат в течение 14 дней при сохранении упаковки.")
            .endsWith("\n\nВозврат в течение 14 дней при сохранении упаковки."), true)
        let offer = VendorOffer()
        offer.compatibilityCaution = true
        @Expect(vendorOfferFromJson(vendorOfferJson(offer)).compatibilityCaution, true)
        @Expect(vendorOfferJson(VendorOffer()).get("compatibilityCaution").isNone(), true)
    }
}
