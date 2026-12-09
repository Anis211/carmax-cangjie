package carmax_server.services

import std.collection.*
import std.convert.*
import std.fs.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

func u32(value: Int64): Array<Byte> {
    [UInt8((value >> 24) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
}

func box(kind: String, payload: Array<Byte>): Array<Byte> {
    u32(payload.size + 8).concat(kind.toArray()).concat(payload)
}

func zeros(count: Int64): Array<Byte> {
    Array<Byte>(count, repeat: 0)
}

func sampleMp4(codec: String, brand: String): Array<Byte> {
    let mvhd = box("mvhd", zeros(12).concat(u32(1000)).concat(u32(12500)).concat(zeros(80)))
    let tkhd = box("tkhd", zeros(40).concat(u32(0x10000)).concat(zeros(32)).concat(u32(1080 * 65536)).concat(u32(1920 * 65536)))
    let mdhd = box("mdhd", zeros(12).concat(u32(600)).concat(u32(7500)).concat(zeros(4)))
    let hdlr = box("hdlr", zeros(8).concat("vide".toArray()).concat(zeros(12)))
    let stsd = box("stsd", zeros(8).concat(u32(16)).concat(codec.toArray()).concat(zeros(8)))
    let trak = box("trak", tkhd.concat(box("mdia", mdhd.concat(hdlr).concat(box("minf", box("stbl", stsd))))))
    box("ftyp", brand.toArray().concat(zeros(4))).concat(box("moov", mvhd.concat(trak))).concat(box("mdat", zeros(16)))
}

func writeSample(name: String, bytes: Array<Byte>): String {
    let path = "${mediaRoot()}/test/${name}"
    ensureFolder(path)
    File.writeTo(path, bytes)
    path
}

@Test
class AdminMediaTest {
    @TestCase
    func readsImageSizesFromHeadersAndChecksBannerShapes(): Unit {
        let png = File.readFrom("assets/banners/carmax-loyalty-15.png")
        let info = inspectImage(png)
        @Expect(info.mime, "image/png")
        @Expect((info.width, info.height) == (1983, 793), true)
        let jpeg: Array<Byte> = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x04, 0x00, 0x00, 0xFF, 0xC0, 0x00, 0x11, 0x08, 0x02, 0xA8, 0x04,
            0x38, 0x03]
        let jpegInfo = inspectImage(jpeg)
        @Expect((jpegInfo.width, jpegInfo.height) == (1080, 680), true)
        @Expect(workspaceCode { inspectImage("hello world!".toArray()) }, "not_image")
        @Expect(checkBannerImage(2000, 800, "desktop")[0].isNone(), true)
        @Expect(checkBannerImage(2000, 800, "desktop")[1].isEmpty(), true)
        @Expect(checkBannerImage(1200, 400, "desktop")[1].size, 1)
        @Expect(checkBannerImage(800, 400, "desktop")[0].isSome(), true)
        @Expect(checkBannerImage(1080, 680, "mobile")[0].isNone(), true)
        @Expect(checkBannerImage(2000, 600, "mobile")[0].getOrThrow().contains("соотношение сторон 3.33:1"), true)
    }

    @TestCase
    func managesBannersFromUploadToPublishedOrder(): Unit {
        let db = freshOrderDb()
        let upload = storeBannerUpload(File.readFrom("assets/banners/carmax-second-car-5.png"), "desktop")
        let key = jsonText(upload, "key")
        @Expect(key.startsWith("banners/uploads/"), true)
        let fields = parseBannerFields(JsonValue.fromStr("{\"title\": \"Акция\", \"altText\": \"Скидка на работы\", " +
            "\"destination\": \"booking\", \"desktop\": {\"key\": \"${key}\"}}").asObject())
        let id = db.transaction<Int64> { createBanner(db, fields, "+77010000000") }
        let draft = adminBanner(db, id).asObject()
        @Expect(jsonText(draft, "status"), "draft")
        @Expect(draft.get("position").getOrThrow() is JsonNull, true)
        @Expect(workspaceCode { parseBannerFields(JsonValue.fromStr("{\"title\": \"X\", \"altText\": \"Y\", " +
            "\"destination\": \"nowhere\", \"desktop\": {\"key\": \"${key}\"}}").asObject()) }, "invalid_banner")
        db.transaction<Bool> { setBannerStatus(db, id, "published", "+77010000000") }
        let ids = jsonObjects(listAdminBanners(db)) |> map { b: JsonObject => integer(b, "id").getOrThrow() } |> collectArray
        let reversed = ids.clone()
        reversed.reverse()
        db.transaction<Unit> { reorderBanners(db, reversed, "+77010000000") }
        @Expect(integer(jsonObjects(listAdminBanners(db))[0], "id"), Some(id))
        @Expect(workspaceCode { db.transaction<Unit> { reorderBanners(db, [id], "x") } }, "stale_order")
        let (wasPublished, keys) = db.transaction<(Bool, Array<String>)> { deleteBanner(db, id) }
        @Expect(wasPublished, true)
        @Expect(keys, [key])
        removeMediaKeys(keys)
        @Expect(exists(mediaPathOf(key)), false)
    }

    @TestCase
    func probesMp4FilesAndMovesStoriesToPublished(): Unit {
        let db = freshOrderDb()
        let probe = probeMp4(writeSample("clip.mp4", sampleMp4("avc1", "isom")))
        @Expect(probe.container, "mp4")
        @Expect(probe.durationMs, 12500)
        @Expect(probe.videoCodec, "avc1")
        @Expect((probe.width, probe.height) == (1080, 1920), true)
        @Expect(needsPlaybackCopy(probe), false)
        let hevc = probeMp4(writeSample("clip.mov", sampleMp4("hvc1", "qt  ")))
        @Expect(hevc.container, "mov")
        @Expect(needsPlaybackCopy(hevc), true)
        @Expect(workspaceCode { probeMp4(writeSample("junk.mp4", Array<Byte>(64, repeat: 7))) }, "not_video")
        @Expect(workspaceCode { validateProbe(probeMp4(writeSample("vp9.mp4", sampleMp4("vp09", "isom")))) }, "unsupported_codec")
        let id = db.transaction<Int64> { createStory(db, JsonString("  Новая   акция "), "+77010000000") }
        let (status, _) = db.transaction<(String, Array<String>)> {
            attachVideo(db, id, "stories/test/clip.mp4", 100, Some("clip.mp4"), probe, "+77010000000")
        }
        @Expect(status, "draft")
        @Expect(workspaceCode { db.transaction<(Bool, Bool)> { publishStory(db, id, "x") } }, "no_poster")
        db.transaction<(Bool, Array<String>)> { attachPoster(db, id, "stories/test/poster.jpg", Some(1500), "x") }
        let story = adminStory(db, id).asObject()
        @Expect(jsonText(story, "status"), "ready")
        @Expect(jsonText(story, "title"), "Новая акция")
        @Expect(db.transaction<(Bool, Bool)> { publishStory(db, id, "x") } == (true, false), true)
        @Expect(db.transaction<Bool> { unpublishStory(db, id, "x") }, true)
        @Expect(jsonText(adminStory(db, id).asObject(), "status"), "ready")
        let queued = db.transaction<Int64> { createStory(db, None, "x") }
        db.transaction<(String, Array<String>)> { attachVideo(db, queued, "stories/test/clip.mov", 100, None, hevc, "x") }
        @Expect(jsonText(adminStory(db, queued).asObject(), "status"), "processing")
        @Expect(db.transaction<(Bool, Bool)> { publishStory(db, queued, "x") } == (false, true), true)
        remove("${mediaRoot()}/test", recursive: true)
    }
}
