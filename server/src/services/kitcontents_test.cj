package carmax_server.services

import std.collection.*
import std.convert.*
import std.env.*
import std.fs.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.integrations.*
import carmax_server.parts.*
import carmax_server.storage.*

func companion(name: String, reason: String, inKit: ?Bool): CartCompanion {
    let item = CartCompanion(name, reason, "ШРУС наружный", forArticle: "GKN-305", forBrand: "GKN")
    item.inKit = inKit
    item
}

@Test
class KitContentsTest {
    @TestCase
    func reportsWhatTheBoxHoldsAndOffersTheRest(): Unit {
        @Expect(withoutKitHedge("Одноразовая (если нет в комплекте)"), "Одноразовая")
        @Expect(withoutKitHedge("Ставится новым, если нет в комплекте"), "Ставится новым")
        @Expect(withoutKitHedge("Ставится новым"), "Ставится новым")
        let mixed = buildCompanionsMessage([companion("Гайка ступицы", "Одноразовая (если нет в комплекте)", Some(false)),
            companion("Стопорное кольцо", "", Some(true)), companion("Смазка ШРУС", "", None)], false)
        @Expect(mixed.text.startsWith("✅ Уже есть в комплекте (видно на фото товара):\n1) Стопорное кольцо\n\n"), true)
        @Expect(mixed.text.contains("1) Гайка ступицы — Одноразовая; в комплекте выбранной детали её нет\n2) Смазка ШРУС"), true)
        @Expect(mixed.pending, Some(["Гайка ступицы", "Смазка ШРУС"]))
        @Expect(mixed.ack, false)
        let boxed = buildCompanionsMessage([companion("Стопорное кольцо", "", Some(true))], true)
        @Expect(boxed.text.endsWith(KIT_INCLUDED_NOTE), true)
        @Expect(boxed.ack, true)
        @Expect(boxed.shopParts.isNone(), true)
        let shop = buildCompanionsMessage([companion("Гайка ступицы", "", None)], true)
        @Expect(shop.shopParts.map { parts: (String, Array<String>) => parts[0] }, Some("ШРУС наружный"))
    }

    @TestCase
    func looksAtThePhotosOfTheChosenBoxOnce(): Unit {
        let db = Db(getVariable("TEST_DATABASE_URL") ?? MAXIBOT_TEST_DATABASE)
        db.exec("set client_min_messages = warning; drop schema public cascade; create schema public; " +
            String.fromUtf8(File.readFrom("db/schema.sql")))
        let chatRow = Int64.parse(db.query("insert into chats (source, external_id) values ('website', '424299') returning id::text",
            [])[0] ?? "0")
        let boxed = pricedOffer("ШРУС наружный", "GKN", "GKN-305", 30000)
        boxed.pictures.add("https://img.example.kz/gkn-305.jpg")
        let bare = pricedOffer("ШРУС наружный", "LYNX", "CO-3601", 20000)
        saveSearchResult(db, chatRow, OriginalPart("ШРУС наружный", "TOYOTA", "", "43460-09P10"), [bare, boxed], 2, 2)
        let fetched = ArrayList<String>()
        let fetch = { url: String, _: Array<(String, String)> =>
            fetched.add(url)
            WebBytes(200, "image/jpeg; charset=binary", [0xFFu8, 0xD8, 0xFF, 0xE0])
        }
        let vision = ScriptedVision(["```json\n{\"seen\": [\"ШРУС\", \"кольцо\"], \"items\": [{\"n\": 1, \"status\": \"missing\"}, " +
            "{\"n\": 2, \"status\": \"included\"}, {\"n\": 3, \"status\": \"maybe\"}]}\n```"])
        let marked = markCompanionsInKit(db, chatRow, [companion("Гайка ступицы", "", None),
            companion("Стопорное кольцо", "", None), companion("Смазка ШРУС", "", None)], vision, fetch,
            loadPictures: { _: VendorOffer => [] })
        @Expect(marked.map { item: CartCompanion => item.inKit }, [Some(false), Some(true), None<Bool>])
        @Expect(fetched.toArray(), ["https://img.example.kz/gkn-305.jpg"])
        let request = vision.requests[0]
        @Expect(match (request.parts[0]) { case Text(text) => text.contains("GKN GKN-305 «ШРУС наружный»") &&
            text.contains("2) Стопорное кольцо"); case _ => false }, true)
        @Expect(match (request.parts[2]) { case Inline(mime, _) => mime; case _ => "" }, "image/jpeg")
        let again = markCompanionsInKit(db, chatRow, [companion("Гайка ступицы", "", None),
            companion("Стопорное кольцо", "", None)], ScriptedVision([]), fetch, loadPictures: { _: VendorOffer => [] })
        @Expect(again.map { item: CartCompanion => item.inKit }, [Some(false), Some(true)])
        @Expect(fetched.size, 1)
        let unseen = CartCompanion("Болт", "", "Колодки", forArticle: "NOPE-1", forBrand: "TRW")
        @Expect(markCompanionsInKit(db, chatRow, [unseen], ScriptedVision([]), fetch)[0].inKit.isNone(), true)
        db.close()
    }
}
