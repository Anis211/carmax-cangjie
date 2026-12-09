package carmax_server.services

import std.collection.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.storage.*

func newChatRow(db: Db): Int64 {
    match (db.json("insert into chats (source, external_id) values ('website', '777001') returning id", [])) {
        case id: JsonInt => id.getValue()
        case _ => throw Exception("chat row was not created")
    }
}

@Test
class RepairDiscountTest {
    @TestCase
    func readsTypedAndTappedAnswers(): Unit {
        for (yes in ["да", "Да", "ага", "конечно", "давайте", "ok", "yes", "Да, ремонт у вас", " , да!"]) {
            @Expect(readYesNoReply(yes), Some("accepted"))
        }
        for (no in ["нет", "Нет", "неа", "no", "не надо", "не нужно", "Нет, только запчасть"]) {
            @Expect(readYesNoReply(no), Some("declined"))
        }
        for (neither in ["дайте масляный фильтр", "нету времени ждать", "нужен фильтр", "окно не закрывается",
            "масляный фильтр на камри", "", "возможно"]) {
            @Expect(readYesNoReply(neither), None<String>)
        }
        @Expect(parseRepairDiscountAnswer("repair_yes"), Some("accepted"))
        @Expect(parseRepairDiscountAnswer("repair_no"), Some("declined"))
        @Expect(parseRepairDiscountAnswer("other"), None<String>)
        let question = repairDiscountQuestion("масляный фильтр")
        for (part in ["«масляный фильтр»", "5%", "«да»", "«нет»"]) {
            @Expect(question.contains(part), true)
        }
        @Expect(repairDiscountQuestion("").contains("нужную деталь"), true)
    }

    @TestCase
    func asksAgainAfterASlip(): Unit {
        for (slip in ["la", "?", "ок?", ""]) {
            @Expect(looksLikeBotchedReply(slip), true)
        }
        for (message in ["чо там по запчастям моим", "а доставка у вас есть?"]) {
            @Expect(looksLikeBotchedReply(message), false)
        }
        @Expect(readYesNoReply("lf"), Some("accepted"))
        @Expect(readYesNoReply("ytn"), Some("declined"))
        for (nudge in ["чо там по запчастям моим", "чё там", "шо там"]) {
            @Expect(isQueueNudge(nudge), true)
        }
    }

    @TestCase
    func opensOnceParksTheQueryAndAnswersOnce(): Unit {
        let db = freshDb()
        let chat = newChatRow(db)
        @Expect(readRepairDiscountPrompt(db, chat).status, "unasked")
        let nonce = openRepairDiscountPrompt(db, chat, "масляный фильтр").getOrThrow()
        @Expect(openRepairDiscountPrompt(db, chat, "свечи"), None<String>)
        let outstanding = readRepairDiscountPrompt(db, chat)
        @Expect(outstanding.status, "asked")
        @Expect(outstanding.parkedQuery, Some("масляный фильтр"))
        @Expect(answerRepairDiscountPrompt(db, chat, "accepted", nonce: "0000000000000000").isNone(), true)
        @Expect(readRepairDiscountPrompt(db, chat).status, "asked")
        @Expect(answerRepairDiscountPrompt(db, chat, "accepted", nonce: nonce), Some(Some("масляный фильтр")))
        @Expect(answerRepairDiscountPrompt(db, chat, "declined", nonce: nonce).isNone(), true)
        @Expect(readChatRepairDiscount(db, chat), 5.0)
        db.close()
    }

    @TestCase
    func settlesATypedReplyAndFallsBackToJev(): Unit {
        let db = freshDb()
        let chat = newChatRow(db)
        @Expect(settleRepairDiscountReply(db, chat, "да").isNone(), true)
        openRepairDiscountPrompt(db, chat, "колодки")
        let asked = ArrayList<String>()
        let unsure = settleRepairDiscountReply(db, chat, "возможно", readWithJev: { question: String, _: String =>
            asked.add(question)
            None
        })
        @Expect(unsure.isNone(), true)
        @Expect(asked.size, 1)
        @Expect(asked[0].contains("«колодки»"), true)
        let (answer, parked) = settleRepairDiscountReply(db, chat, "думаю, лучше без ремонта",
            readWithJev: { _: String, _: String => "declined" }).getOrThrow()
        @Expect(answer, "declined")
        @Expect(parked, Some("колодки"))
        @Expect(readChatRepairDiscount(db, chat), 0.0)
        db.close()
    }
}
