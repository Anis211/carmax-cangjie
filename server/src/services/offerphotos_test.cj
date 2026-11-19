package carmax_server.services

import std.collection.*
import std.convert.*
import std.env.*
import std.fs.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.integrations.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

let JPEG_BYTES: Array<Byte> = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46]

func photoOffer(brand: String, article: String, pictures: Array<String>): VendorOffer {
    let offer = pricedOffer("Колодки тормозные ${brand}", brand, article, 12000)
    offer.pictures = ArrayList<String>(pictures)
    offer
}

@Test
class OfferPhotosTest {
    @TestCase
    func findsTheOptionTheCustomerMeans(): Unit {
        let offers = [photoOffer("TRW", "GDB3425", []), photoOffer("CTR", "GK0301", []), photoOffer("Denso", "DB2210", [])]
        let pick = { text: String, data: JsonObject => resolvePhotoOffer(text, data, offers).map { found: (VendorOffer, String) =>
            "${found[0].brand}:${found[1]}" } }
        @Expect(pick("покажи фото CTR", JsonObject()), Some("CTR:customer_brand"))
        @Expect(pick("фото второго", JsonObject()), Some("CTR:customer_ordinal"))
        @Expect(pick("а DB2210 как выглядит?", JsonObject()), Some("Denso:customer_article"))
        @Expect(pick("покажи фото", jsonObjectOf([("brand", JsonString("denso"))])), Some("Denso:model_brand"))
        @Expect(pick("покажи фото", JsonObject()), None<String>)
        @Expect(resolvePhotoOffer("фото", JsonObject(), [offers[0]]).map { found: (VendorOffer, String) => found[1] },
            Some("only_offer"))
        let photos = offerPictureUrls(photoOffer("TRW", "A", ["ftp://x/a.jpg", "https://a/1.jpg", "https://a/1.jpg", "http://a/2.jpg",
            "https://a/3.jpg", "https://a/4.jpg"]))
        @Expect(photos, ["https://a/1.jpg", "http://a/2.jpg", "https://a/3.jpg"])
    }

    @TestCase
    func copiesVendorPhotosOnceAndAnswersWithOurOwnLinks(): Unit {
        let db = Db(getVariable("TEST_DATABASE_URL") ?? MAXIBOT_TEST_DATABASE)
        db.exec("set client_min_messages = warning; drop schema public cascade; create schema public; " +
            String.fromUtf8(File.readFrom("db/schema.sql")))
        let chat = Int64.parse(jsonScalar(db.json("insert into chats (source, external_id) values ('website', '777') returning id::text",
            [])))
        saveSearchResult(db, chat, OriginalPart("Колодки", "TOYOTA", "", "0446533471"), [photoOffer("TRW", "GDB3425",
            ["https://img.vendor.example/trw.jpg", "https://img.vendor.example/broken.jpg"]), photoOffer("CTR", "GK0301", [])], 2, 2)
        let fetched = ArrayList<(String, String)>()
        let fetch = { url: String, headers: Array<(String, String)> =>
            fetched.add((url, (headers |> filter { h: (String, String) => h[0] == "Referer" } |> first).map { h: (String, String) =>
                h[1] } ?? ""))
            if (url.contains("broken")) { WebBytes(404, "text/html", []) } else { WebBytes(200, "image/jpeg; q=1", JPEG_BYTES) }
        }
        let photos = OfferPhotos(db, "https://shop.example", fetch: fetch)
        let (shown, urls) = pictureToolResult(db, chat, "покажи фото TRW", JsonObject(), 0.0, photos)
        @Expect(jsonText(shown, "status"), "success")
        @Expect(urls.size, 1)
        @Expect(urls[0].startsWith("https://shop.example/api/images/"), true)
        @Expect(shown.toString().contains("vendor.example"), false)
        @Expect(fetched.size, 2)
        @Expect(fetched.toArray() |> any { f: (String, String) => f[0] == "https://img.vendor.example/trw.jpg" && f[1] == "https://vendor.example/" }, true)
        let (again, sameUrls) = pictureToolResult(db, chat, "ещё раз фото TRW", JsonObject(), 0.0, photos)
        @Expect(jsonText(again, "status"), "success")
        @Expect(sameUrls, urls)
        @Expect(fetched.size, 3)
        @Expect(jsonText(pictureToolResult(db, chat, "фото CTR", JsonObject(), 0.0, photos)[0], "status"), "no_photos")
        @Expect(jsonText(pictureToolResult(db, chat, "покажи фото", JsonObject(), 0.0, photos)[0], "status"), "ambiguous")
        @Expect(jsonText(pictureToolResult(db, None, "фото", JsonObject(), 0.0, photos)[0], "status"), "no_search")
        db.close()
    }
}
