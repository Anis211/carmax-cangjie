package carmax_server.services

import std.collection.*
import std.convert.*
import std.env.*
import std.fs.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.integrations.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

func requestedLine(name: String, article: String, price: Float64): OrderLine {
    let line = OrderLine()
    line.partName = name
    line.article = article
    line.partPrice = price
    line
}

func freshOrderDb(): Db {
    let db = Db(getVariable("TEST_DATABASE_URL") ?? MAXIBOT_TEST_DATABASE)
    db.exec("set client_min_messages = warning; drop schema public cascade; create schema public; " +
        String.fromUtf8(File.readFrom("db/schema.sql")))
    db.exec("begin; ${String.fromUtf8(File.readFrom("db/seed.sql"))} commit;")
    db
}

func orderCount(db: Db, userId: Int64): Int64 {
    Int64.parse(jsonScalar(db.json("select count(*)::text from part_orders where user_id = $1::int", [userId.toString()])))
}

@Test
class OrdersTest {
    @TestCase
    func matchesOrderedPartsToTheSavedOffers(): Unit {
        @Expect(nameSimilarity("Колодки тормозные передние", "колодки  тормозные передние!"), 1.0)
        @Expect(nameSimilarity("Колодки тормозные", "Фильтр масляный") < 0.5, true)
        let offers = [pricedOffer("Колодки тормозные TRW", "TRW", "GDB3425", 10000),
            pricedOffer("Колодки тормозные ATE", "ATE", "13046", 12000)]
        let saved = [SavedSearch(1, OriginalPart("Колодки", "TOYOTA", "", "0446533471"), offers, 2)]
        let byArticle = findEnrichedParts([requestedLine("что-то", "13046", 0.0)], saved, 0.0)[0]
        @Expect(byArticle.matched, true)
        @Expect(byArticle.brand, "ATE")
        @Expect(byArticle.vendorPartPrice, 12000.0)
        @Expect(byArticle.partPrice > 12000.0, true)
        @Expect(byArticle.oemNumber, "0446533471")
        let byName = findEnrichedParts([requestedLine("Колодки тормозные TRW", "", 0.0)], saved, 0.0)[0]
        @Expect(byName.article, "GDB3425")
        let quoted = requestedLine("Колодки тормозные TRW", "GDB3425", 13500.0)
        quoted.vendorPartPrice = 10000.0
        @Expect(findEnrichedParts([quoted], saved, 0.0)[0].partPrice, 13500.0)
        @Expect(findEnrichedParts([requestedLine("Свеча зажигания", "", 0.0)], saved, 0.0)[0].matched, false)
    }

    @TestCase
    func ordersTheConfirmedCartForASignedInCustomer(): Unit {
        let db = freshOrderDb()
        let transport = { _: String, body: String, _: Array<(String, String)>, _: Duration =>
            let content = if (body.contains("\"tools\"")) {
                "\"\", \"tool_calls\": [{\"id\": \"call_1\", \"type\": \"function\", \"function\": {\"name\": \"scrape_website\", " +
                    "\"arguments\": \"{\\\"partName1\\\": \\\"nothing\\\", \\\"vin\\\": \\\"nothing\\\"}\"}}]"
            } else {
                "\"Заказ оформлен\""
            }
            WebReply(200, "{\"choices\": [{\"message\": {\"role\": \"assistant\", \"content\": ${content}}, " +
                "\"finish_reason\": \"stop\"}]}")
        }
        let target = ChatTarget("openai", "https://api.example/v1", "gpt-4.1", "sk-test")
        let maxibot = Maxibot(db, Auth(db, "", None), agent: { => ChatAgent(target, None, transport) },
            partOffers: { job: PartSearchJob =>
                let result = OfferCheckResult()
                result.compatibility.status = "verified"
                result.original = OriginalPart(job.partName, "TOYOTA", "", "0446533471")
                result.offers.add(pricedOffer("Колодки тормозные TRW", "TRW", "GDB3425", 10000))
                result.offers.add(pricedOffer("Колодки тормозные ATE", "ATE", "13046", 12000))
                result
            })
        let chat = "1000000001"
        let before = orderCount(db, 1)
        for (text in ["передние тормозные колодки", "нет", "2", "это всё"]) {
            maxibot.answer(MaxibotTurn(chat, [text], [], userId: 1))
        }
        let ordered = maxibot.answer(MaxibotTurn(chat, ["да"], [], userId: 1))
        @Expect(ordered.orderStatus, "success")
        @Expect(ordered.text.contains("Заказ оформлен"), true)
        @Expect(orderCount(db, 1), before + 1)
        let item = db.json("select row_to_json(i)::text from part_order_items i join part_orders o on o.id = i.part_order_id " +
            "where o.user_id = 1 order by i.id desc limit 1", []).asObject()
        @Expect(jsonText(item, "article"), "13046")
        @Expect(jsonText(item, "vin"), "JT2BF22K1W0123456")
        @Expect(jsonText(item, "oem_number"), "0446533471")
        let row = Int64.parse(jsonScalar(db.json("select id::text from chats where external_id = $1", [chat])))
        @Expect(getCart(db, row).isNone(), true)
        db.close()
    }

    @TestCase
    func placesOneOrderPerSubmission(): Unit {
        let db = freshOrderDb()
        let chat = Int64.parse(jsonScalar(db.json("insert into chats (source, external_id) values ('website', '1000000555') " +
            "returning to_jsonb(id::text)::text", [])))
        let line = OrderLine()
        line.partName = "Колодки"
        line.brand = "TRW"
        line.article = "GDB3425"
        line.orderQuantity = 1
        line.partPrice = 10000.0
        let other = OrderLine()
        other.partName = "Фильтр"
        other.brand = "MANN"
        other.article = "W 610/3"
        other.orderQuantity = 2
        other.partPrice = 3000.0
        @Expect(partsFingerprint([line, other]), partsFingerprint([other, line]))
        let key = turnSubmissionKey("chat", "1000000555", "turn-abc-123", [line, other])
        let first = placePartOrder(db, 1, chat, [line, other], "", submissionKey: key)
        let retry = placePartOrder(db, 1, chat, [line, other], "", submissionKey: key)
        @Expect("${first.created}|${retry.created}|${retry.orderId == first.orderId}", "true|false|true")
        @Expect(db.json("select to_jsonb(count(*))::text from part_order_items where part_order_id = $1::int",
            [first.orderId.toString()]).asInt().getValue(), 2)
        let unkeyed = placePartOrder(db, 1, chat, [line], "")
        @Expect(unkeyed.orderId != first.orderId, true)
        @Expect(db.json("select to_jsonb(origin)::text from part_orders where id = $1::int", [first.orderId.toString()]).asString()
            .getValue(), "maxibot")
        for (good in ["turn-abc-123", "A1b2C3d4_-"]) {
            @Expect(isValidClientTurnId(good), true)
        }
        for (bad in ["short", "has space here", "x" * 65]) {
            @Expect(isValidClientTurnId(bad), false)
        }
        db.close()
    }

    @TestCase
    func holdsAGuestOrderUntilThePhoneIsConfirmed(): Unit {
        let db = freshOrderDb()
        let auth = Auth(db, "", None)
        let maxibot = Maxibot(db, auth, agent: { => None })
        let turn = MaxibotTurn("424260", ["возьму"], [], ip: "10.0.0.9")
        let chat = maxibot.chatRowFor(turn.chatId)
        saveSearchResult(db, chat, OriginalPart("Колодки", "TOYOTA", "", "0446533471"),
            [pricedOffer("Колодки тормозные TRW", "TRW", "GDB3425", 10000)], 1, 1)
        let stored = ArrayList<JsonObject>()
        let tags = ArrayList<String>()
        let held = maxibot.orderParts(turn, [requestedLine("Колодки тормозные TRW", "", 13500.0)], stored, 0.0, tags)
        @Expect(jsonText(held, "status"), "needs_phone")
        @Expect(readPendingOrder(db, chat).getOrThrow().lines.size, 1)
        @Expect(jsonText(maxibot.verifyCode(turn, "123456", stored, 0.0, tags), "status"), "no_pending_phone")
        @Expect(jsonText(maxibot.submitPhone(turn, "12"), "status"), "invalid_phone")
        @Expect(jsonText(maxibot.submitPhone(turn, "+7 701 555 44 33"), "status"), "code_sent")
        let phone = readPendingOrder(db, chat).getOrThrow().phone
        db.query("delete from otp_codes where phone = $1", [phone])
        db.query("insert into otp_codes (phone, code_hash, expires_at) values ($1, $2, now() + interval '5 minutes')",
            [phone, sha256("${phone}:123456")])
        @Expect(jsonText(maxibot.verifyCode(turn, "654321", stored, 0.0, tags), "status"), "invalid_code")
        let placed = maxibot.verifyCode(turn, "123456", stored, 0.0, tags)
        @Expect(jsonText(placed, "status"), "success")
        let owner = Int64.parse(jsonScalar(db.json("select id::text from users where phone = $1", [phone])))
        @Expect(orderCount(db, owner), 1)
        @Expect(readPendingOrder(db, chat).isNone(), true)
        @Expect(tags.toArray() |> any { tag: String => tag.startsWith("[SYSTEM_META: order_id=") }, true)
        db.close()
    }
}
