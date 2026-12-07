package carmax_server.services

import std.collection.*
import std.env.*
import std.fs.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.integrations.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

let PRODUCT_CARD = "{\"card\": {\"mainPart\": {\"guid\": \"NSI001\", \"brandName\": \"TRW\", \"partNumber\": \"GDB3425\", " +
    "\"goodsName\": \"Колодки тормозные\", \"marketGroupName\": \"Тормоза\", \"unit\": \"шт\", \"crossType\": \"Original\", " +
    "\"images\": [\"https://img.rossko.ru/%size%/a.jpg\", \"http://evil.example/b.jpg\"], \"characteristics\": [" +
    "{\"name\": \"OEM\", \"value\": \"04465-33471\\n04465-33471\\n04465-33450\"}, {\"name\": \"Ширина\", \"value\": \"131 мм\"}, " +
    "{\"name\": \"Пусто\", \"value\": \"\"}]}}, \"crosses\": {\"pair\": [{\"guid\": \"NSI002\", \"brandName\": \"TRW\", " +
    "\"partNumber\": \"GDB3426\", \"goodsName\": \"Колодки задние\"}, {\"guid\": \"NSI001\", \"brandName\": \"TRW\", " +
    "\"partNumber\": \"GDB3425\"}, {\"guid\": \"NSI002\", \"brandName\": \"TRW\", \"partNumber\": \"GDB3426\"}], \"kits\": []}, " +
    "\"carTypes\": [{\"name\": \"TOYOTA\", \"carModels\": [{\"name\": \"Camry\", \"beginDate\": \"2006-01-01\", " +
    "\"endDate\": \"2011-12-31\", \"engines\": [\"2AZ-FE\", \" \", 7]}]}, {\"name\": \"\", \"carModels\": []}]}"

@Test
class ProductDetailsTest {
    @TestCase
    func turnsARosskoCardIntoAProductSheet(): Unit {
        let product = productFromCard(JsonValue.fromStr(PRODUCT_CARD).asObject())
        @Expect(jsonText(product, "name"), "Колодки тормозные")
        @Expect(jsonTruthy(product.get("isOriginal")), true)
        @Expect(jsonObjects(product.get("characteristics")).size, 1)
        @Expect(product.get("oemReferences").getOrThrow().toString(), "[\"04465-33471\",\"04465-33450\"]")
        @Expect(product.get("imageSources").getOrThrow().toString(), "[\"https://img.rossko.ru/source/a.jpg\"]")
        let related = jsonObjects(product.get("related"))
        @Expect(related.size, 1)
        @Expect(jsonText(related[0], "title"), "Парная деталь")
        @Expect(jsonObjects(related[0].get("parts")).size, 1)
        let makes = jsonObjects(product.get("applicability"))
        @Expect(makes.size, 1)
        @Expect(jsonObjects(makes[0].get("models"))[0].get("engines").getOrThrow().toString(), "[\"2AZ-FE\"]")
    }

    @TestCase
    func opensTheProductBehindAnOfferRow(): Unit {
        let db = Db(getVariable("TEST_DATABASE_URL") ?? MAXIBOT_TEST_DATABASE)
        db.exec("set client_min_messages = warning; drop schema public cascade; create schema public; " +
            String.fromUtf8(File.readFrom("db/schema.sql")))
        let snapshot = OfferNavSnapshot()
        snapshot.offers = (0..5) |> map { i: Int64 => stockedOffer(if (i % 2 == 0) { "TRW" } else { "CTR" }, "A${i % 3}", 1000 + i) } |>
            collectArray
        snapshot.offers[4].source = "rossko"
        snapshot.offers[4].guid = "NSI001"
        snapshot.offers[1].pictures.add("https://img.example.kz/ctr.jpg")
        saveOfferNav(db, snapshot)
        let cards = ArrayList<String>()
        let details = ProductDetails(db, card: { guid: String =>
            cards.add(guid)
            JsonValue.fromStr(PRODUCT_CARD).asObject()
        }, fetch: { _: String, _: Array<(String, String)> => WebBytes(200, "image/jpeg", [0xFFu8, 0xD8, 0xFF, 0xE0]) })
        let router = Router()
        details.register(router)
        let post = { path: String, body: String => router.handle("POST", path, body, ip: "10.1.1.1") }
        let groups = JsonValue.fromStr(post(OFFER_ROW_PRODUCT_PATH,
            "{\"navId\": \"${snapshot.id}\", \"level\": \"p0\", \"n\": 1}").body).asObject()
        @Expect(jsonText(groups, "kind"), "variants")
        let variants = jsonObjects(groups.get("variants"))
        @Expect(variants.size >= 2, true)
        @Expect(variants |> all { v: JsonObject => jsonScalar(v.get("offerCount")) == "1" }, true)
        @Expect(post(OFFER_ROW_PRODUCT_PATH, "{\"navId\": \"${snapshot.id}\", \"level\": \"p0\", \"n\": 9}").status, 404)
        @Expect(post(OFFER_ROW_PRODUCT_PATH, "{\"navId\": \"nope\", \"level\": \"p0\", \"n\": 1}").status, 400)
        let other = JsonValue.fromStr(post(PRODUCT_PATH, "{\"navId\": \"${snapshot.id}\", \"offerIndex\": 1}").body).asObject()
        @Expect(jsonText(other, "source"), "other")
        let otherProduct = other.get("product").getOrThrow().asObject()
        @Expect(jsonText(otherProduct, "photoStatus"), "ok")
        @Expect(otherProduct.get("photos").getOrThrow().asArray().size(), 1)
        let rossko = JsonValue.fromStr(post(PRODUCT_PATH, "{\"navId\": \"${snapshot.id}\", \"offerIndex\": 4}").body).asObject()
        @Expect(jsonText(rossko, "source"), "rossko")
        let rosskoProduct = rossko.get("product").getOrThrow().asObject()
        @Expect(rosskoProduct.get("imageSources").isNone(), true)
        @Expect(rosskoProduct.get("oemReferences").getOrThrow().toString(), "[]")
        let revealed = JsonValue.fromStr(post(PRODUCT_PATH, "{\"guid\": \"NSI001\", \"showArticles\": true}").body).asObject()
        @Expect(revealed.get("product").getOrThrow().asObject().get("oemReferences").getOrThrow().asArray().size(), 2)
        post(PRODUCT_PATH, "{\"guid\": \"NSI001\"}")
        @Expect(cards.toArray(), ["NSI001"])
        @Expect(post(PRODUCT_PATH, "{\"guid\": \"bad guid!\"}").status, 400)
        @Expect(post(PRODUCT_PATH, "{\"navId\": \"${snapshot.id}\", \"offerIndex\": 40}").status, 404)
        db.close()
    }
}
