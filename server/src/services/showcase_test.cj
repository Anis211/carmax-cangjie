package carmax_server.services

import std.collection.*
import std.env.*
import std.fs.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

func rangeText(range: ?(Int64, Int64)): String {
    range.map { r: (Int64, Int64) => "${r[0]}-${r[1]}" } ?? "none"
}

func mediaRequest(headers: Array<(String, String)>): Request {
    Request("GET", "/api/stories/x/video", "", HashMap<String, String>(), "", "", "", headers: HashMap<String, String>(headers))
}

@Test
class ShowcaseTest {
    @TestCase
    func readsByteRanges(): Unit {
        @Expect(rangeText(parseByteRange("bytes=0-9", 100)), "0-9")
        @Expect(rangeText(parseByteRange("bytes=90-", 100)), "90-99")
        @Expect(rangeText(parseByteRange("bytes=-10", 100)), "90-99")
        @Expect(rangeText(parseByteRange("bytes=200-300", 100)), "-1--1")
        @Expect(parseByteRange("items=0-1", 100).isNone(), true)
        @Expect(validMediaKey("banners/seed/a.png"), true)
        @Expect(validMediaKey("../etc/passwd"), false)
        @Expect(validMediaKey("Banners/x.png"), false)
    }

    @TestCase
    func servesPublishedBannersAndStories(): Unit {
        let root = "/tmp/carmax-media-test-${DateTime.now().toUnixTimeStamp().toMilliseconds()}"
        setVariable("MEDIA_STORAGE_DIR", root)
        let db = freshOrderDb()
        let banners = listPublishedBanners(db)
        @Expect(banners.size(), 3)
        let first = banners[0].asObject()
        @Expect(jsonText(first, "destination"), "discount_card")
        ensureSeedBannerMedia(db)
        @Expect(exists("${root}/banners/seed/carmax-loyalty-15.png"), true)
        Directory.create("${root}/stories", recursive: true)
        File.writeTo("${root}/stories/clip.mp4", "0123456789".toArray())
        File.writeTo("${root}/stories/poster.jpg", "jpg".toArray())
        db.query("insert into stories (title, status, playback_key, poster_key, published_at) values ('Новинки', 'published', " +
            "'stories/clip.mp4', 'stories/poster.jpg', now()), ('Черновик', 'draft', null, null, null)", [])
        let feed = listPublishedStories(db, 1)
        @Expect(feed.size(), 1)
        let story = feed[0].asObject()
        @Expect(jsonTruthy(story.get("viewed")), false)
        @Expect(jsonText(story, "videoUrl").startsWith("/api/stories/${jsonText(story, "id")}/video?v="), true)
        db.query("insert into story_views (story_id, account_id) select id, 1 from stories where status = 'published'", [])
        @Expect(jsonTruthy(listPublishedStories(db, 1)[0].asObject().get("viewed")), true)
        let whole = sendMedia(mediaRequest([]), "stories/clip.mp4", "video/mp4", "private, no-cache")
        @Expect("${whole.status}|${whole.bytes.map { b: Array<Byte> => b.size } ?? -1}", "200|10")
        let part = sendMedia(mediaRequest([("range", "bytes=2-4")]), "stories/clip.mp4", "video/mp4", "private, no-cache")
        @Expect("${part.status}|${String.fromUtf8(part.bytes.getOrThrow())}", "206|234")
        @Expect(part.headers |> any { h: (String, String) => h[0] == "Content-Range" && h[1] == "bytes 2-4/10" }, true)
        @Expect(sendMedia(mediaRequest([("range", "bytes=50-")]), "stories/clip.mp4", "video/mp4", "x").status, 416)
        @Expect(sendMedia(mediaRequest([]), "stories/missing.mp4", "video/mp4", "x").status, 404)
        removeVariable("MEDIA_STORAGE_DIR")
        db.close()
    }
}
