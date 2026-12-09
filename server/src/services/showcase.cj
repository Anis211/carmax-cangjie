package carmax_server.services

import std.collection.*
import std.convert.*
import std.env.*
import std.fs.*
import std.io.*
import std.sync.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

const MAX_MEDIA_KEY = 200
const MIN_MEDIA_KEY = 3
const MAX_FEED_BANNERS = 30
const MAX_FEED_STORIES = 50
const UUID_LENGTH = 36
const SEED_PREFIX = "banners/seed/"
const BANNER_VERSION_CHARS = 20
const STORY_VERSION_CHARS = 12
let BANNER_DESTINATIONS = ["discount_card", "catalog", "garage", "booking", "orders", "visits", "maxibot"]
let seedLock = Mutex()
var seedsCopied = false

public func mediaRoot(): String {
    getVariable("MEDIA_STORAGE_DIR") ?? "storage/media"
}

public func validMediaKey(key: String): Bool {
    let runes = key.toRuneArray()
    runes.size >= MIN_MEDIA_KEY && runes.size <= MAX_MEDIA_KEY && !key.contains("..") && !key.contains("//") &&
        (runes[0].isAsciiLowerCase() || runes[0].isAsciiNumber()) && (runes |> all { r: Rune =>
            r.isAsciiLowerCase() || r.isAsciiNumber() || r == r'/' || r == r'_' || r == r'.' || r == r'-' })
}

func mediaFile(key: String): ?String {
    if (validMediaKey(key)) { "${mediaRoot()}/${key}" } else { None }
}

public func parseByteRange(header: String, size: Int64): ?(Int64, Int64) {
    let value = header.trimAscii()
    if (!value.startsWith("bytes=") || size <= 0) {
        return None
    }
    let spec = value["bytes=".size..]
    let dash = spec.indexOf("-") ?? return None
    let first = spec[..dash]
    let last = spec[dash + 1..]
    if (first == "") {
        let suffix = Int64.tryParse(last) ?? return None
        return if (suffix <= 0) { (-1, -1) } else { (max(0, size - suffix), size - 1) }
    }
    let start = Int64.tryParse(first) ?? return None
    let end = if (last == "") { size - 1 } else { min(Int64.tryParse(last) ?? return None, size - 1) }
    if (start >= size || start > end) { (-1, -1) } else { (start, end) }
}

public func sendMedia(request: Request, key: String, contentType: String, cacheControl: String): Response {
    let notFound = fail(404, "Not found")
    let path = mediaFile(key) ?? return notFound
    if (!exists(path)) {
        return notFound
    }
    let size = FileInfo(path).size
    let etag = "\"${size}-${key.size}\""
    let headers = ArrayList<(String, String)>([("Content-Type", contentType), ("Accept-Ranges", "bytes"), ("ETag", etag),
        ("Cache-Control", cacheControl), ("X-Content-Type-Options", "nosniff"),
        ("Content-Security-Policy", "default-src 'none'; sandbox")])
    if (request.header("if-none-match") == Some(etag)) {
        return Response(304, Array<Byte>(), headers.toArray())
    }
    let range = request.header("range").flatMap { value: String => parseByteRange(value, size) }
    if (let Some((start, end)) <- range) {
        if (start < 0) {
            headers.add(("Content-Range", "bytes */${size}"))
            return Response(416, Array<Byte>(), headers.toArray())
        }
        headers.add(("Content-Range", "bytes ${start}-${end}/${size}"))
        return Response(206, if (request.method == "HEAD") { Array<Byte>() } else { readSlice(path, start, end - start + 1) },
            headers.toArray())
    }
    Response(200, if (request.method == "HEAD") { Array<Byte>() } else { File.readFrom(path) }, headers.toArray())
}

func readSlice(path: String, start: Int64, length: Int64): Array<Byte> {
    let file = File(path, OpenMode.Read)
    try {
        file.seek(SeekPosition.Begin(start))
        let buffer = Array<Byte>(length, repeat: 0)
        var filled = 0
        while (filled < length) {
            let read = file.read(buffer[filled..])
            if (read <= 0) {
                break
            }
            filled += read
        }
        buffer[..filled]
    } finally {
        file.close()
    }
}

public func ensureSeedBannerMedia(db: Db, sourceDir!: String = getVariable("BANNER_SEED_DIR") ?? "assets/banners"): Unit {
    synchronized(seedLock) {
        if (seedsCopied) {
            return
        }
        let keys = jsonStrings(db.json("select coalesce(jsonb_agg(k), '[]')::text from (select desktop_key as k from homepage_banners " +
            "where desktop_key like 'banners/seed/%' union select mobile_key from homepage_banners where mobile_key like " +
            "'banners/seed/%') seeds", []))
        for (key in keys) {
            let target = mediaFile(key) ?? continue
            let source = "${sourceDir}/${key[SEED_PREFIX.size..]}"
            if (exists(target) || !exists(source)) {
                continue
            }
            let folder = target[..(target.lastIndexOf("/") ?? 0)]
            if (!exists(folder)) {
                Directory.create(folder, recursive: true)
            }
            File.writeTo(target, File.readFrom(source))
        }
        seedsCopied = true
    }
}

func validPublicId(value: String): Bool {
    value.size == UUID_LENGTH && (value.toRuneArray() |> all { r: Rune => r.isAsciiNumber() || (r >= r'a' && r <= r'f') || r == r'-' })
}

func bannerMedia(row: JsonObject, kind: String): JsonValue {
    let key = jsonText(row, "${kind}_key")
    if (key == "") {
        return JsonNull()
    }
    jsonObjectOf([("url", JsonString("/api/banners/${jsonText(row, "public_id")}/${kind}?v=${key[max(0, key.size - BANNER_VERSION_CHARS)..]}")),
        ("width", row.get("${kind}_width") ?? JsonNull()), ("height", row.get("${kind}_height") ?? JsonNull())])
}

public func listPublishedBanners(db: Db): JsonArray {
    let rows = jsonObjects(db.json("select coalesce(jsonb_agg(to_jsonb(b) order by b.sort_order, b.id), '[]')::text from (select * " +
        "from homepage_banners where status = 'published' order by sort_order, id limit ${MAX_FEED_BANNERS}) b", []))
    JsonArray(rows |> filter { row: JsonObject => BANNER_DESTINATIONS.contains(jsonText(row, "destination")) &&
        jsonText(row, "desktop_key") != "" } |> map { row: JsonObject =>
        (jsonObjectOf([("id", JsonString(jsonText(row, "public_id"))), ("alt", JsonString(jsonText(row, "alt_text"))),
            ("destination", JsonString(jsonText(row, "destination"))), ("desktop", bannerMedia(row, "desktop")),
            ("mobile", bannerMedia(row, "mobile"))]) as JsonValue).getOrThrow() } |> collectArrayList)
}

func publishedRow(db: Db, table: String, publicId: String): ?JsonObject {
    if (!validPublicId(publicId)) {
        return None
    }
    db.json("select to_jsonb(t)::text from ${table} t where t.public_id = $1::uuid and t.status = 'published'", [publicId]) as JsonObject
}

public func listPublishedStories(db: Db, accountId: Int64): JsonArray {
    let rows = jsonObjects(db.json("select coalesce(jsonb_agg(jsonb_set(to_jsonb(s), '{viewed}', to_jsonb(exists (select 1 from " +
        "story_views v where v.story_id = s.id and v.account_id = $1::int))) order by s.sort_order, s.published_at desc), '[]')::text " +
        "from (select * from stories where status = 'published' order by sort_order, published_at desc limit ${MAX_FEED_STORIES}) s",
        [accountId.toString()]))
    JsonArray(rows |> map { row: JsonObject =>
        let id = jsonText(row, "public_id")
        let poster = jsonText(row, "poster_key")
        let playback = jsonText(row, "playback_key")
        (jsonObjectOf([("id", JsonString(id)), ("title", row.get("title") ?? JsonNull()), ("durationMs", row.get("duration_ms") ?? JsonNull()),
            ("width", row.get("width") ?? JsonNull()), ("height", row.get("height") ?? JsonNull()),
            ("publishedAt", row.get("published_at") ?? JsonNull()), ("viewed", JsonBool(jsonTruthy(row.get("viewed")))),
            ("posterUrl", JsonString("/api/stories/${id}/poster?v=${poster[max(0, poster.size - STORY_VERSION_CHARS)..]}")),
            ("videoUrl", JsonString("/api/stories/${id}/video?v=${playback[max(0, playback.size - STORY_VERSION_CHARS)..]}"))]) as JsonValue)
            .getOrThrow()
    } |> collectArrayList)
}

public class Showcase {
    public Showcase(let db: Db, let auth: Auth) {}

    public func register(router: Router): Unit {
        router.get("/api/account/banners", banners)
        router.get("/api/account/stories", stories)
        router.post("/api/account/stories/:id/view", viewed)
        router.get("/api/banners/:id/:kind", bannerImage)
        router.get("/api/stories/:id/:kind", storyMedia)
    }

    func banners(request: Request): Response {
        auth.requireUser(request)
        ensureSeedBannerMedia(db)
        ok(jsonOf([("banners", listPublishedBanners(db))]))
    }

    func stories(request: Request): Response {
        let user = auth.requireUser(request)
        ok(jsonOf([("stories", listPublishedStories(db, user.id))]))
    }

    func viewed(request: Request): Response {
        let user = auth.requireUser(request)
        let row = publishedRow(db, "stories", request.param("id")) ?? return fail(404, "Not found")
        db.query("insert into story_views (story_id, account_id) values ($1::int, $2::int) on conflict do nothing",
            [jsonScalar(row.get("id")), user.id.toString()])
        Response(204, Array<Byte>(), [])
    }

    func bannerImage(request: Request): Response {
        auth.requireUser(request)
        let kind = request.param("kind")
        if (kind != "desktop" && kind != "mobile") {
            return fail(404, "Not found")
        }
        let row = publishedRow(db, "homepage_banners", request.param("id")) ?? return fail(404, "Not found")
        let key = jsonText(row, "${kind}_key")
        if (key == "") {
            return fail(404, "Not found")
        }
        if (key.startsWith(SEED_PREFIX)) {
            ensureSeedBannerMedia(db)
        }
        let mime = jsonText(row, "${kind}_mime")
        sendMedia(request, key, if (mime == "") { "image/jpeg" } else { mime }, "private, max-age=3600")
    }

    func storyMedia(request: Request): Response {
        auth.requireUser(request)
        let kind = request.param("kind")
        if (kind != "poster" && kind != "video") {
            return fail(404, "Not found")
        }
        let row = publishedRow(db, "stories", request.param("id")) ?? return fail(404, "Not found")
        if (kind == "poster") {
            return sendMedia(request, jsonText(row, "poster_key"), "image/jpeg", "private, max-age=600")
        }
        let mime = jsonText(row, "playback_mime")
        sendMedia(request, jsonText(row, "playback_key"), if (mime == "") { "video/mp4" } else { mime }, "private, no-cache")
    }
}
