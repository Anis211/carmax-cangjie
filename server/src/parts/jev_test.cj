package carmax_server.parts

import std.collection.*
import std.env.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.integrations.*
import carmax_server.util.*

class JevFake {
    let urls = ArrayList<String>()
    let bodies = ArrayList<String>()

    JevFake(let replies: Array<(UInt16, String)>, let failure!: ?String = None) {}

    func send(): Transport {
        { url: String, body: String, _: Array<(String, String)>, _: Duration =>
            this.urls.add(url)
            this.bodies.add(body)
            if (let Some(message) <- failure) {
                throw Exception(message)
            }
            let (status, reply) = replies[min(urls.size - 1, replies.size - 1)]
            WebReply(status, reply)
        }
    }
}

let EMPTY_ANSWERS = "{\"model\": \"jev-latest\", \"answers\": {}}"
let NOUL_ANSWER = "{\"model\": \"jev-latest\", \"usage\": {\"input_tokens\": 42}, \"answers\": {\"q\": {\"type\": \"noul\", \"noul\": 0.81}}}"

func jevQuestions(): JsonObject {
    JsonValue.fromStr("{\"q\": {\"type\": \"noul\", \"instructions\": \"Is it a brake pad?\"}}").asObject()
}

func choiceAnswer(pick: String, probabilities: Array<(String, Float64)>, confidence: Float64): JsonObject {
    let map = JsonObject()
    for ((name, p) in probabilities) {
        map.put(name, JsonFloat(p))
    }
    jsonObjectOf([("type", JsonString("choice")), ("choice", JsonString(pick)), ("confidence", JsonFloat(confidence)),
        ("probabilities", map)])
}

func withJev(mode: String, body: () -> Unit): Unit {
    resetJevState()
    setVariable("JEV_MODE", mode)
    setVariable("TYPESAFE_API_KEY", "jev-key")
    try {
        body()
    } finally {
        removeVariable("JEV_MODE")
        removeVariable("TYPESAFE_API_KEY")
        removeVariable("TYPESAFE_BASE_URL")
        resetJevState()
    }
}

let GATE_ALLOWED = ["show_bookings_and_part_orders", "show_booking_detail"]
let ADMIN_READ_ONLY_GATE = JevGate(0.8, 0.7, 0.2)
let CUSTOMER_STATUS_REPLY = "{\"model\": \"jev-latest\", \"answers\": {\"customer_intent\": {\"type\": \"choice\", " +
    "\"choice\": \"check_customer_status\", \"confidence\": 0.9, " +
    "\"probabilities\": {\"check_customer_status\": 0.85, \"scrape_website\": 0.1}}}}"

@Test
class JevTest {
    @TestCase
    func theCustomerAllowlistSpendsNoMoneyAndBooksNoSlot(): Unit {
        for (name in ["order_parts", "add_to_cart", "remove_from_cart", "checkout", "book_repair", "confirm_phone"]) {
            @Expect(NARROWABLE_CUSTOMER_TOOLS.contains(name), false)
        }
    }

    @TestCase
    func gatesAChoiceOnConfidenceProbabilityAndMargin(): Unit {
        let passed = gateChoice(choiceAnswer("show_bookings_and_part_orders",
            [("show_bookings_and_part_orders", 0.9), ("show_booking_detail", 0.1)], 0.95), GATE_ALLOWED, ADMIN_READ_ONLY_GATE)
        @Expect(passed.toolName, Some("show_bookings_and_part_orders"))
        @Expect(gateChoice(choiceAnswer("refund", [("refund", 0.99)], 0.99), GATE_ALLOWED, ADMIN_READ_ONLY_GATE).reason,
            "not_allowlisted")
        @Expect(gateChoice(choiceAnswer("uncertain", [("uncertain", 0.99)], 0.99), GATE_ALLOWED, ADMIN_READ_ONLY_GATE).reason,
            "uncertain")
        let unlikely = gateChoice(choiceAnswer("show_booking_detail",
            [("show_booking_detail", 0.55), ("show_bookings_and_part_orders", 0.45)], 0.99), GATE_ALLOWED, ADMIN_READ_ONLY_GATE)
        @Expect(unlikely.reason, "low_probability")
        @Expect(unlikely.toolName, None<String>)
        let thin = gateChoice(choiceAnswer("show_booking_detail",
            [("show_booking_detail", 0.74), ("show_bookings_and_part_orders", 0.73)], 0.99), GATE_ALLOWED, ADMIN_READ_ONLY_GATE)
        @Expect(thin.reason, "low_margin")
        let noul = jsonObjectOf([("type", JsonString("noul")), ("noul", JsonFloat(0.99))])
        @Expect(gateChoice(noul, GATE_ALLOWED, ADMIN_READ_ONLY_GATE).reason, "not_a_choice")
    }

    @TestCase
    func leaksNoIdentifyingCustomerFieldIntoTheState(): Unit {
        let (state, questions) = customerDecisionQuestion("где мой заказ", false, false, false)
        let keys = state.getFields().keys() |> collectArray
        @Expect(keys.size, 5)
        for (key in ["channel", "hasActiveQueue", "hasImages", "hasSavedOffers", "text"]) {
            @Expect(keys.contains(key), true)
        }
        @Expect(questions.toString().contains("uncertain"), true)
    }

    @TestCase
    func callsNothingWhenOffOrWithoutAKey(): Unit {
        resetJevState()
        let fake = JevFake([(200, NOUL_ANSWER)])
        @Expect(askJev(JsonObject(), jevQuestions(), transport: fake.send()).reason, "disabled")
        withJev("on") {
            removeVariable("TYPESAFE_API_KEY")
            @Expect(askJev(JsonObject(), jevQuestions(), transport: fake.send()).reason, "disabled")
        }
        @Expect(fake.urls.size, 0)
    }

    @TestCase
    func readsNoulAndSendsExactlyModelStateAndQuestions(): Unit {
        withJev("on") {
            let fake = JevFake([(200, NOUL_ANSWER)])
            let result = askJev(JsonObject(), jevQuestions(), transport: fake.send())
            @Expect(result.ok, true)
            @Expect(noulValue(result.answers.get("q").flatMap { a: JsonValue => a as JsonObject }), Some(0.81))
            let sent = JsonValue.fromStr(fake.bodies[0]).asObject().getFields().keys() |> collectArray
            @Expect(sent.size, 3)
            @Expect(fake.urls[0], "https://api.typesafe.ai/v1/systemone")
            setVariable("TYPESAFE_BASE_URL", "https://proxy.internal/v1/systemone")
            askJev(JsonObject(), jevQuestions(), transport: fake.send())
            @Expect(fake.urls[1], "https://proxy.internal/v1/systemone")
        }
    }

    @TestCase
    func aRejectedKeyDisablesTheProcess(): Unit {
        withJev("on") {
            let fake = JevFake([(401, "{}")])
            @Expect(askJev(JsonObject(), jevQuestions(), transport: fake.send()).reason, "auth")
            @Expect(askJev(JsonObject(), jevQuestions(), transport: fake.send()).reason, "disabled")
            @Expect(fake.urls.size, 1)
        }
    }

    @TestCase
    func retriesOnlyATransientStatusAndOnlyOnce(): Unit {
        withJev("on") {
            let timedOut = JevFake([], failure: "read timeout")
            @Expect(askJev(JsonObject(), jevQuestions(), transport: timedOut.send()).reason, "timeout")
            @Expect(timedOut.urls.size, 1)
            let busy = JevFake([(429, "{}"), (200, EMPTY_ANSWERS)])
            @Expect(askJev(JsonObject(), jevQuestions(), transport: busy.send()).ok, true)
            @Expect(busy.urls.size, 2)
            let malformed = JevFake([(200, "{\"answers\": {\"q\": {\"type\": \"noul\", \"noul\": 7}}}")])
            @Expect(askJev(JsonObject(), jevQuestions(), transport: malformed.send()).reason, "invalid_response")
        }
    }

    @TestCase
    func repeatedFailuresOpenTheBreaker(): Unit {
        withJev("on") {
            let fake = JevFake([(500, "{}")])
            for (_ in 0..6) {
                @Expect(askJev(JsonObject(), jevQuestions(), transport: fake.send()).reason, "http")
            }
            @Expect(askJev(JsonObject(), jevQuestions(), transport: fake.send()).reason, "breaker")
            @Expect(fake.urls.size, 6)
        }
    }

    @TestCase
    func sendsALongRussianMessageButRefusesARunawayState(): Unit {
        withJev("on") {
            let fake = JevFake([(200, EMPTY_ANSWERS)])
            let long = jsonObjectOf([("text", JsonString("ш" * 2000))])
            @Expect(askJev(long, jevQuestions(), transport: fake.send()).ok, true)
            let runaway = jsonObjectOf([("text", JsonString("ш" * 20_000))])
            @Expect(askJev(runaway, jevQuestions(), transport: fake.send()).reason, "state_too_large")
            @Expect(fake.urls.size, 1)
        }
    }

    @TestCase
    func narrowsTheCustomerToolAndCachesPlainTurns(): Unit {
        withJev("on") {
            let fake = JevFake([(200, CUSTOMER_STATUS_REPLY)])
            @Expect(decideCustomerTool("где мой заказ", transport: fake.send()).toolName, Some("check_customer_status"))
            @Expect(decideCustomerTool("где мой заказ", transport: fake.send()).toolName, Some("check_customer_status"))
            @Expect(fake.urls.size, 1)
            decideCustomerTool("где мой заказ", hasImages: true, transport: fake.send())
            @Expect(fake.urls.size, 2)
            @Expect(decideCustomerTool("где мой заказ", slack: Duration.second, transport: fake.send()).reason,
                "turn_slack_low")
        }
        withJev("shadow") {
            let shadowed = decideCustomerTool("где мой заказ", transport: JevFake([(200, CUSTOMER_STATUS_REPLY)]).send())
            @Expect(shadowed.toolName, None<String>)
            @Expect(shadowed.shadowToolName, Some("check_customer_status"))
        }
    }

    @TestCase
    func scoresAnalogsFromConfidentAnswersOnly(): Unit {
        let reply = "{\"model\": \"jev-latest\", \"answers\": {\"a0\": {\"type\": \"noul\", \"noul\": 0.95}, " +
            "\"a1\": {\"type\": \"noul\", \"noul\": 0.05}, \"a2\": {\"type\": \"noul\", \"noul\": 0.6}}}"
        let car = CarContext("vin", "Kia", "Rio", 2019, "", [])
        let offers = (0..3) |> map { i: Int64 =>
            let offer = VendorOffer()
            offer.brand = "TRW"
            offer.article = "GDB${i}"
            offer.name = "Колодки"
            offer
        } |> collectArray
        withJev("on") {
            let scores = jevScoreAnalogs(car, "колодки", "58101-H5A00", offers, transport: JevFake([(200, reply)]).send())
                .getOrThrow()
            @Expect(scores.size, 2)
            @Expect(scores[0][0], 100)
            @Expect(scores[1][0], 0)
            @Expect(scores[0][1], "jev p=0.95")
            let noCar = CarContext("vin", "", "", None, "", [])
            @Expect(jevScoreAnalogs(noCar, "колодки", "x", offers, transport: JevFake([(200, reply)]).send()).isNone(), true)
        }
    }

    @TestCase
    func keepsAnIdentityPairUnlessJevIsSureItDiffers(): Unit {
        let reply = "{\"model\": \"jev-latest\", \"answers\": {\"i0\": {\"type\": \"noul\", \"noul\": 0.9}, " +
            "\"i1\": {\"type\": \"noul\", \"noul\": 0.1}, \"i2\": {\"type\": \"noul\", \"noul\": 0.55}}}"
        withJev("on") {
            let keep = jevAnalogIdentity("Амортизатор передний", ["Стойка амортизатора", "Пыльник амортизатора", "Амортизатор"],
                transport: JevFake([(200, reply)]).send())
            @Expect(keep, Some([0, 2]))
        }
    }

    @TestCase
    func screensOnlyAnObviousPartName(): Unit {
        withJev("on") {
            let sure = "{\"model\": \"jev-latest\", \"answers\": {\"is_part\": {\"type\": \"noul\", \"noul\": 0.95}}}"
            let fair = "{\"model\": \"jev-latest\", \"answers\": {\"is_part\": {\"type\": \"noul\", \"noul\": 0.85}}}"
            @Expect(jevObviousPartName("тормозные колодки задние", transport: JevFake([(200, sure)]).send()), true)
            @Expect(jevObviousPartName("красная коробка", transport: JevFake([(200, fair)]).send()), false)
        }
    }

    @TestCase
    func readsPartSetsAndCompanionsOnlyWhenSure(): Unit {
        let kind = { choice: String, confidence: Float64 =>
            "{\"model\": \"jev-latest\", \"answers\": {\"kind\": {\"type\": \"choice\", \"choice\": \"${choice}\", " +
                "\"confidence\": ${confidence}, \"probabilities\": {\"${choice}\": ${confidence}}}}}"
        }
        let needs = { p: Float64 => "{\"model\": \"jev-latest\", \"answers\": {\"needs\": {\"type\": \"noul\", \"noul\": ${p}}}}" }
        withJev("on") {
            let shadow = JevShadow("test")
            @Expect(jevPartSetCount("пружина подвески", None, shadow, transport: JevFake([(200, kind("axle_pair", 0.95))]).send()),
                Some(2))
            @Expect(jevPartSetCount("ремень ГРМ", None, shadow, transport: JevFake([(200, kind("single", 0.95))]).send()),
                Some(1))
            @Expect(jevPartSetCount("свеча", None, shadow, transport: JevFake([(200, kind("axle_pair", 0.7))]).send()), None<Int64>)
            @Expect(jevNoCompanionsNeeded("щётка стеклоочистителя", shadow, transport: JevFake([(200, needs(0.05))]).send()), true)
            @Expect(jevNoCompanionsNeeded("ступичный подшипник", shadow, transport: JevFake([(200, needs(0.2))]).send()), false)
        }
    }

    @TestCase
    func readsOnlyConfidentNouls(): Unit {
        let sure = jsonObjectOf([("type", JsonString("noul")), ("noul", JsonFloat(0.9))])
        let unsure = jsonObjectOf([("type", JsonString("noul")), ("noul", JsonFloat(0.6))])
        @Expect(confidentNoul(sure), Some(0.9))
        @Expect(confidentNoul(unsure), None<Float64>)
        @Expect(summarizeAnswers(jsonObjectOf([("a", sure), ("b", unsure)])), "yes=1,no=0,unsure=1")
    }

    @TestCase
    func ranksCatalogGroupsByWhereThePartIsListed(): Unit {
        let reply = "{\"model\": \"jev-latest\", \"answers\": {\"g0\": {\"type\": \"noul\", \"noul\": 0.75}, " +
            "\"g1\": {\"type\": \"noul\", \"noul\": 0.2}, \"g2\": {\"type\": \"noul\", \"noul\": 0.95}}}"
        withJev("on") {
            let fake = JevFake([(200, reply)])
            let groups = [(CatalogGroup("10", "Свечи", true), "Двигатель"), (CatalogGroup("11", "Бампер", true), ""),
                (CatalogGroup("12", "Свечи зажигания", true), ""), (CatalogGroup("13", "Двигатель", false), "")]
            @Expect(jevRankGroups("свечи зажигания", groups, transport: fake.send()), Some(["12", "10"]))
            @Expect(fake.bodies[0].contains("(under "), true)
            @Expect(jevRankGroups("", groups, transport: fake.send()).isNone(), true)
        }
    }

    @TestCase
    func picksUnitRowsOnlyOnAConfidentYes(): Unit {
        let reply = "{\"model\": \"jev-latest\", \"answers\": {\"r0\": {\"type\": \"noul\", \"noul\": 0.8}, " +
            "\"r1\": {\"type\": \"noul\", \"noul\": 0.97}, \"r2\": {\"type\": \"noul\", \"noul\": 0.4}}}"
        let rows = [jsonObjectOf([("partNumber", JsonString("A-1")), ("goodsName", JsonString("Колодки тормозные | зад |"))]),
            jsonObjectOf([("partNumber", JsonString("A-2")), ("goodsName", JsonString("Колодки тормозные задние"))]),
            jsonObjectOf([("partNumber", JsonString("A-3")), ("goodsName", JsonString("Пружина колодки"))]),
            jsonObjectOf([("partNumber", JsonString("")), ("goodsName", JsonString("Без номера"))])]
        withJev("on") {
            let fake = JevFake([(200, reply)])
            let picks = jevPickUnitParts(buildSearchIntent("колодки задние"), rows, transport: fake.send())
            @Expect(picks.map { found: Array<JsonObject> => found |> map { p: JsonObject => jsonText(p, "partNumber") } |> collectArray },
                Some(["A-2", "A-1"]))
            @Expect(fake.bodies[0].contains("rear axle"), true)
        }
    }
}
