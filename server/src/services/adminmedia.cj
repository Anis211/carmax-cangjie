package carmax_server.services

import std.collection.*
import std.convert.*
import std.env.*
import std.fs.*
import std.io.*
import std.process.*
import std.sync.*
import std.time.*
import stdx.crypto.crypto.*
import stdx.encoding.hex.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

const MAX_BANNER_BYTES = 12582912
const MAX_BANNER_PIXELS = 40000000
const MAX_BANNER_TITLE = 80
const MAX_BANNER_ALT = 300
const MAX_STORY_BYTES = 536870912
const MAX_POSTER_BYTES = 8388608
const MAX_STORY_TITLE = 80
const MAX_STORY_MS = 180000
const MIN_STORY_MS = 1000
const MAX_MOOV_BYTES = 67108864
const MAX_TOP_BOXES = 4096
const MAX_FILE_NAME = 200
const MAX_REORDER = 200
const STORY_ATTEMPTS = 3
const STORY_BATCH = 5
const UPLOAD_CHUNK = 65536
let STORY_POLL = Duration.second * 20
let STORY_LEASE_MINUTES = 30
let TRANSCODE_TIMEOUT = Duration.hour
let STORY_VIDEO_CODECS = ["avc1", "avc3", "hvc1", "hev1"]
let PLAYABLE_VIDEO_CODECS = ["avc1", "avc3"]
let MEDIA_KINDS = ["desktop", "mobile"]
let mediaNames = SecureRandom()
const MEDIA_NAME_BYTES: Int32 = 12
let storyWake = Mutex()
var storyProcessorRunning = false

public struct BannerSpec {
    BannerSpec(let label: String, let minWidth: Int64, let minHeight: Int64, let minRatio: Float64, let maxRatio: Float64,
        let recommendedRatio: Float64, let comfortLow: Float64, let comfortHigh: Float64, let recommendedSize: String) {}

    func json(): JsonObject {
        jsonOf([("label", JsonString(label)), ("minWidth", JsonInt(minWidth)), ("minHeight", JsonInt(minHeight)),
            ("minRatio", JsonFloat(minRatio)), ("maxRatio", JsonFloat(maxRatio)), ("recommendedRatio", JsonFloat(recommendedRatio)),
            ("comfortableRatio", JsonArray([JsonFloat(comfortLow), JsonFloat(comfortHigh)])),
            ("recommendedSize", JsonString(recommendedSize))])
    }
}

let DESKTOP_BANNER = BannerSpec("Изображение для компьютера", 1200, 400, 2.0, 3.2, 2.5, 2.3, 2.7, "2000×800 px")
let MOBILE_BANNER = BannerSpec("Изображение для телефона", 640, 320, 0.75, 2.0, 1.6, 1.2, 2.0, "1080×680 px")
let BANNER_DESTINATION_LABELS: Array<(String, String, String)> = [
    ("discount_card", "Скидочная карта", "Откроет скидочную карту клиента в настройках"),
    ("catalog", "Каталог запчастей", "Каталог по автомобилю клиента или поиск запчастей"), ("garage", "Гараж", "Вкладка «Гараж»"),
    ("booking", "Запись на сервис", "Запись через Maxibot"), ("orders", "Мои заказы", "Вкладка «Заказы»"),
    ("visits", "Мои визиты", "Вкладка «Визиты»"), ("maxibot", "Maxibot", "Помощник Maxibot")]

func bannerSpec(kind: String): BannerSpec {
    if (kind == "mobile") { MOBILE_BANNER } else { DESKTOP_BANNER }
}

public struct ImageInfo {
    public ImageInfo(public let format: String, public let mime: String, public let width: Int64, public let height: Int64,
        public let animated: Bool) {}
}

func be16(bytes: Array<Byte>, at: Int64): Int64 {
    Int64(bytes[at]) << 8 | Int64(bytes[at + 1])
}

func be32(bytes: Array<Byte>, at: Int64): Int64 {
    Int64(bytes[at]) << 24 | Int64(bytes[at + 1]) << 16 | Int64(bytes[at + 2]) << 8 | Int64(bytes[at + 3])
}

func le16(bytes: Array<Byte>, at: Int64): Int64 {
    Int64(bytes[at]) | Int64(bytes[at + 1]) << 8
}

func le24(bytes: Array<Byte>, at: Int64): Int64 {
    Int64(bytes[at]) | Int64(bytes[at + 1]) << 8 | Int64(bytes[at + 2]) << 16
}

func fourcc(bytes: Array<Byte>, at: Int64): String {
    if (at + 4 > bytes.size) {
        return ""
    }
    String(bytes[at..at + 4] |> map { b: Byte => Rune(UInt32(b)) } |> collectArray)
}

func pngInfo(bytes: Array<Byte>): ?ImageInfo {
    if (bytes.size < 33 || fourcc(bytes, 12) != "IHDR") {
        return None
    }
    var offset = 8
    var animated = false
    while (offset + 8 <= bytes.size) {
        let kind = fourcc(bytes, offset + 4)
        if (kind == "acTL") {
            animated = true
        }
        if (kind == "IDAT") {
            break
        }
        offset += 12 + be32(bytes, offset)
    }
    ImageInfo("png", "image/png", be32(bytes, 16), be32(bytes, 20), animated)
}

func jpegInfo(bytes: Array<Byte>): ?ImageInfo {
    var offset = 2
    while (offset + 9 < bytes.size) {
        if (bytes[offset] != 0xFF) {
            return None
        }
        let marker = bytes[offset + 1]
        if (marker == 0xD8 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
            offset += 2
            continue
        }
        if (marker >= 0xC0 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC) {
            return ImageInfo("jpeg", "image/jpeg", be16(bytes, offset + 7), be16(bytes, offset + 5), false)
        }
        offset += 2 + be16(bytes, offset + 2)
    }
    None
}

func webpInfo(bytes: Array<Byte>): ?ImageInfo {
    if (bytes.size < 30 || fourcc(bytes, 8) != "WEBP") {
        return None
    }
    match (fourcc(bytes, 12)) {
        case "VP8 " => ImageInfo("webp", "image/webp", le16(bytes, 26) & 0x3FFF, le16(bytes, 28) & 0x3FFF, false)
        case "VP8L" =>
            let b1 = Int64(bytes[22])
            let b2 = Int64(bytes[23])
            let b3 = Int64(bytes[24])
            ImageInfo("webp", "image/webp", 1 + (((b1 & 0x3F) << 8) | Int64(bytes[21])),
                1 + (((b3 & 0xF) << 10) | (b2 << 2) | ((b1 & 0xC0) >> 6)), false)
        case "VP8X" => ImageInfo("webp", "image/webp", 1 + le24(bytes, 24), 1 + le24(bytes, 27), (bytes[20] & 0x02) != 0)
        case _ => None
    }
}

public func inspectImage(bytes: Array<Byte>): ImageInfo {
    let notImage = workspaceError(422, "not_image", "Файл не является изображением JPEG, PNG или WebP")
    let info = if (bytes.size > 8 && bytes[0] == 0x89 && fourcc(bytes, 1) == "PNG\r") {
        pngInfo(bytes)
    } else if (bytes.size > 3 && bytes[0] == 0xFF && bytes[1] == 0xD8) {
        jpegInfo(bytes)
    } else if (fourcc(bytes, 0) == "RIFF") {
        webpInfo(bytes)
    } else {
        None<ImageInfo>
    }
    let found = info ?? throw notImage
    if (found.width <= 0 || found.height <= 0) {
        throw notImage
    }
    if (found.animated) {
        throw workspaceError(422, "animated", "Анимированные изображения не поддерживаются")
    }
    found
}

func ratioText(width: Int64, height: Int64): String {
    let ratio = Float64(width) / Float64(height)
    let hundredths = Int64(ratio * 100.0 + 0.5)
    let whole = hundredths / 100
    let fraction = hundredths % 100
    let decimals = if (fraction == 0) { "" } else if (fraction % 10 == 0) { ".${fraction / 10}" } else { ".${pad2(fraction)}" }
    "${whole}${decimals}:1"
}

func numberText(value: Float64): String {
    let tenths = Int64(value * 10.0 + 0.5)
    if (tenths % 10 == 0) { "${tenths / 10}" } else { "${tenths / 10}.${tenths % 10}" }
}

public func checkBannerImage(width: Int64, height: Int64, kind: String): (?String, Array<String>) {
    let spec = bannerSpec(kind)
    if (width <= 0 || height <= 0) {
        return ("Не удалось определить размер изображения", [])
    }
    if (width * height > MAX_BANNER_PIXELS) {
        return ("Изображение слишком большое: ${width}×${height} px. Уменьшите его до 40 Мп.", [])
    }
    if (width < spec.minWidth || height < spec.minHeight) {
        return ("${spec.label}: ${width}×${height} px — слишком маленькое, текст будет нечитаемым. Нужно не меньше " +
            "${spec.minWidth}×${spec.minHeight} px (рекомендуем ${spec.recommendedSize}).", [])
    }
    let ratio = Float64(width) / Float64(height)
    if (ratio < spec.minRatio || ratio > spec.maxRatio) {
        return ("${spec.label}: соотношение сторон ${ratioText(width, height)} не подходит. Допустимо от " +
            "${numberText(spec.minRatio)}:1 до ${numberText(spec.maxRatio)}:1 (рекомендуем ${numberText(spec.recommendedRatio)}:1, " +
            "${spec.recommendedSize}). Мы не растягиваем и не обрезаем изображения.", [])
    }
    if (ratio < spec.comfortLow || ratio > spec.comfortHigh) {
        return (None, ["Соотношение сторон ${ratioText(width, height)} отличается от рекомендуемого " +
            "${numberText(spec.recommendedRatio)}:1 — баннер будет показан целиком, но выше или ниже остальных."])
    }
    (None, [])
}

func newMediaKey(prefix: String, ext: String): String {
    "${prefix}/${toHexString(mediaNames.nextBytes(MEDIA_NAME_BYTES))}.${ext}"
}

func mediaPathOf(key: String): String {
    mediaFile(key) ?? throw workspaceError(422, "invalid_media", "Изображение не найдено — загрузите его заново")
}

func ensureFolder(path: String): Unit {
    let folder = path[..(path.lastIndexOf("/") ?? 0)]
    if (!exists(folder)) {
        Directory.create(folder, recursive: true)
    }
}

func putMedia(key: String, bytes: Array<Byte>): Unit {
    let path = mediaPathOf(key)
    ensureFolder(path)
    File.writeTo(path, bytes)
}

func removeMediaKeys(keys: Array<String>): Unit {
    for (key in keys) {
        if (let Some(path) <- mediaFile(key)) {
            try {
                removeIfExists(path)
            } catch (_: Exception) {}
        }
    }
}

public func storeBannerUpload(bytes: Array<Byte>, kind: String): JsonObject {
    if (bytes.isEmpty()) {
        throw workspaceError(400, "empty", "Файл пустой")
    }
    if (bytes.size > MAX_BANNER_BYTES) {
        throw workspaceError(413, "too_large", "Файл больше 12 МБ")
    }
    let image = inspectImage(bytes)
    let (error, warnings) = checkBannerImage(image.width, image.height, kind)
    if (let Some(message) <- error) {
        throw workspaceError(422, "bad_dimensions", message)
    }
    let key = newMediaKey("banners/uploads", if (image.format == "jpeg") { "jpg" } else { image.format })
    putMedia(key, bytes)
    jsonOf([("key", JsonString(key)), ("mime", JsonString(image.mime)), ("width", JsonInt(image.width)),
        ("height", JsonInt(image.height)), ("bytes", JsonInt(bytes.size)), ("warnings", stringArray(warnings)),
        ("kind", JsonString(kind))])
}

func describeStoredImage(key: String, kind: String): JsonObject {
    let missing = workspaceError(422, "invalid_media", "Изображение не найдено — загрузите его заново")
    if (!key.startsWith("banners/") || !validMediaKey(key)) {
        throw missing
    }
    let path = mediaPathOf(key)
    if (!exists(path)) {
        throw missing
    }
    let bytes = File.readFrom(path)
    let image = inspectImage(bytes)
    if (let Some(message) <- checkBannerImage(image.width, image.height, kind)[0]) {
        throw workspaceError(422, "bad_dimensions", message)
    }
    jsonOf([("key", JsonString(key)), ("mime", JsonString(image.mime)), ("width", JsonInt(image.width)),
        ("height", JsonInt(image.height)), ("bytes", JsonInt(bytes.size))])
}

public class BannerFields {
    public var title: ?String = None
    public var altText: ?String = None
    public var destination: ?String = None
    public var desktop: ?JsonObject = None
    public var mobile: ??JsonObject = None
    public var status: ?String = None
}

func bannerText(body: JsonObject, field: String, maxLength: Int64, label: String, partial: Bool): ?String {
    if (partial && body.get(field).isNone()) {
        return None
    }
    let text = normalizeName(jsonText(body, field))
    if (text == "") {
        throw workspaceError(400, "invalid_banner", "Укажите: ${label}")
    }
    if (text.toRuneArray().size > maxLength) {
        throw workspaceError(400, "invalid_banner", "${label}: не больше ${maxLength} символов")
    }
    text
}

public func parseBannerFields(body: JsonObject, partial!: Bool = false): BannerFields {
    let fields = BannerFields()
    fields.title = bannerText(body, "title", MAX_BANNER_TITLE, "внутреннее название", partial)
    fields.altText = bannerText(body, "altText", MAX_BANNER_ALT, "описание изображения", partial)
    if (!partial || body.get("destination").isSome()) {
        let destination = jsonText(body, "destination")
        if (!BANNER_DESTINATIONS.contains(destination)) {
            throw workspaceError(400, "invalid_banner", "Выберите действие из списка")
        }
        fields.destination = destination
    }
    let mediaKey = { field: String =>
        match (body.get(field)) {
            case Some(found: JsonObject) => describeStoredImage(jsonText(found, "key"), field)
            case _ => throw workspaceError(400, "invalid_banner", "Неверные данные баннера")
        }
    }
    if (!partial || body.get("desktop").isSome()) {
        fields.desktop = mediaKey("desktop")
    }
    match (body.get("mobile")) {
        case Some(_: JsonNull) => fields.mobile = Some(None)
        case Some(_) => fields.mobile = Some(mediaKey("mobile"))
        case None => ()
    }
    if (let Some(status) <- body.get("status")) {
        let value = jsonScalar(Some(status))
        if (value != "draft" && value != "published") {
            throw workspaceError(400, "invalid_banner", "Неверные данные баннера")
        }
        fields.status = value
    }
    fields
}

let ADMIN_BANNER_JSON = "jsonb_build_object('id', b.id, 'publicId', b.public_id, 'title', b.title, 'altText', b.alt_text, " +
    "'destination', b.destination, 'status', b.status, 'sortOrder', b.sort_order, 'seeded', b.seed_key is not null, " +
    "'desktop', jsonb_build_object('key', b.desktop_key, 'url', '/api/admin/workspace/banners/' || b.id || " +
    "'/media/desktop?v=' || right(b.desktop_key, 20), 'mime', b.desktop_mime, 'width', b.desktop_width, " +
    "'height', b.desktop_height, 'bytes', b.desktop_bytes), 'mobile', case when b.mobile_key is not null then " +
    "jsonb_build_object('key', b.mobile_key, 'url', '/api/admin/workspace/banners/' || b.id || '/media/mobile?v=' || " +
    "right(b.mobile_key, 20), 'mime', b.mobile_mime, 'width', b.mobile_width, 'height', b.mobile_height, " +
    "'bytes', b.mobile_bytes) end, 'publishedAt', b.published_at, 'publishedBy', b.published_by, 'createdBy', b.created_by, " +
    "'updatedBy', b.updated_by, 'createdAt', b.created_at, 'updatedAt', b.updated_at)"

public func listAdminBanners(db: Db): JsonArray {
    let rows = jsonObjects(db.json("select coalesce(jsonb_agg(${ADMIN_BANNER_JSON} order by b.sort_order, b.id), '[]')::text " +
        "from homepage_banners b", []))
    let out = JsonArray()
    var position = 0
    for (row in rows) {
        let published = jsonText(row, "status") == "published"
        if (published) {
            position += 1
        }
        let label = (BANNER_DESTINATION_LABELS |> filter { d: (String, String, String) => d[0] == jsonText(row, "destination") } |>
            first).map { d: (String, String, String) => d[1] }
        row.put("destinationLabel", jsonOrNull(label))
        row.put("position", if (published) { JsonInt(position) } else { JsonNull() })
        out.add(row)
    }
    out
}

func adminBanner(db: Db, id: Int64): JsonValue {
    for (banner in listAdminBanners(db).getItems()) {
        if (integer(banner.asObject(), "id") == Some(id)) {
            return banner
        }
    }
    JsonNull()
}

func lockedBanner(db: Db, id: Int64): JsonObject {
    match (db.json("select to_jsonb(b)::text from homepage_banners b where id = $1::int for update", [id.toString()])) {
        case found: JsonObject => found
        case _ => throw workspaceError(404, "not_found", "Баннер не найден")
    }
}

func mediaParams(image: ?JsonObject): Array<?String> {
    match (image) {
        case Some(found) => [jsonText(found, "key"), jsonText(found, "mime"), jsonScalar(found.get("width")),
            jsonScalar(found.get("height")), jsonScalar(found.get("bytes"))]
        case None => [None, None, None, None, None]
    }
}

public func createBanner(db: Db, fields: BannerFields, actor: String): Int64 {
    let published = fields.status == Some("published")
    let params: Array<?String> = [fields.title, fields.altText, fields.destination, published.toString(), actor]
    let id = db.query("insert into homepage_banners (title, alt_text, destination, status, sort_order, desktop_key, desktop_mime, " +
        "desktop_width, desktop_height, desktop_bytes, mobile_key, mobile_mime, mobile_width, mobile_height, mobile_bytes, " +
        "published_at, published_by, created_by, updated_by) values ($1, $2, $3, case when $4::boolean then 'published' else " +
        "'draft' end, (select coalesce(max(sort_order), -1) + 1 from homepage_banners), $6, $7, $8::int, $9::int, $10::bigint, " +
        "$11, $12, $13::int, $14::int, $15::bigint, case when $4::boolean then now() end, case when $4::boolean then $5 end, " +
        "$5, $5) returning id::text", params.concat(mediaParams(fields.desktop)).concat(mediaParams(fields.mobile ?? None)))
    Int64.parse(id[0].getOrThrow())
}

func unreferencedBannerKeys(db: Db, keys: Array<String>): Array<String> {
    keys |> filter { key: String => db.query("select 1::text from homepage_banners where desktop_key = $1 or mobile_key = $1 " +
        "limit 1", [key]).isEmpty() } |> collectArray
}

public func updateBanner(db: Db, id: Int64, fields: BannerFields, actor: String): (Bool, Array<String>) {
    let row = lockedBanner(db, id)
    let mobileChange = fields.mobile.isSome()
    let mobile = fields.mobile ?? None
    let statusChange = fields.status.isSome() && fields.status != Some(jsonText(row, "status"))
    let params: Array<?String> = [id.toString(), fields.title, fields.altText, fields.destination, actor,
        fields.desktop.isSome().toString(), mobileChange.toString(), statusChange.toString(), fields.status]
    let updated = db.json("update homepage_banners set title = coalesce($2, title), alt_text = coalesce($3, alt_text), " +
        "destination = coalesce($4, destination), desktop_key = case when $6::boolean then $10 else desktop_key end, " +
        "desktop_mime = case when $6::boolean then $11 else desktop_mime end, desktop_width = case when $6::boolean then " +
        "$12::int else desktop_width end, desktop_height = case when $6::boolean then $13::int else desktop_height end, " +
        "desktop_bytes = case when $6::boolean then $14::bigint else desktop_bytes end, mobile_key = case when $7::boolean " +
        "then $15 else mobile_key end, mobile_mime = case when $7::boolean then $16 else mobile_mime end, mobile_width = " +
        "case when $7::boolean then $17::int else mobile_width end, mobile_height = case when $7::boolean then $18::int " +
        "else mobile_height end, mobile_bytes = case when $7::boolean then $19::bigint else mobile_bytes end, " +
        "status = case when $8::boolean then $9 else status end, published_at = case when $8::boolean then " +
        "(case when $9 = 'published' then now() end) else published_at end, published_by = case when $8::boolean then " +
        "(case when $9 = 'published' then $5 end) else published_by end, updated_by = $5, updated_at = now() " +
        "where id = $1::int returning jsonb_build_object('desktop', desktop_key, 'mobile', mobile_key, 'status', status)::text",
        params.concat(mediaParams(fields.desktop)).concat(mediaParams(mobile))).asObject()
    let keep = [jsonText(updated, "desktop"), jsonText(updated, "mobile")]
    let replaced = [jsonText(row, "desktop_key"), jsonText(row, "mobile_key")] |> filter { key: String =>
        key != "" && !keep.contains(key) } |> collectArray
    (jsonText(row, "status") == "published" || jsonText(updated, "status") == "published",
        unreferencedBannerKeys(db, replaced))
}

public func setBannerStatus(db: Db, id: Int64, status: String, actor: String): Bool {
    let row = lockedBanner(db, id)
    if (jsonText(row, "status") == status) {
        return false
    }
    db.query("update homepage_banners set status = $2, published_at = case when $2 = 'published' then now() end, " +
        "published_by = case when $2 = 'published' then $3 end, updated_by = $3, updated_at = now() where id = $1::int",
        [id.toString(), status, actor])
    true
}

public func deleteBanner(db: Db, id: Int64): (Bool, Array<String>) {
    let row = lockedBanner(db, id)
    db.query("delete from homepage_banners where id = $1::int", [id.toString()])
    let keys = [jsonText(row, "desktop_key"), jsonText(row, "mobile_key")] |> filter { key: String => key != "" } |> collectArray
    (jsonText(row, "status") == "published", unreferencedBannerKeys(db, keys))
}

func reorderRows(db: Db, table: String, condition: String, ids: Array<Int64>, actor: String, stale: String): Unit {
    let current = db.query("select id::text from ${table} where ${condition} for update", []) |> map { v: ?String =>
        Int64.parse(v.getOrThrow()) } |> collectArray
    let unique = HashSet<Int64>(ids)
    if (ids.size != current.size || unique.size != ids.size || !(ids |> all { id: Int64 => current.contains(id) })) {
        throw workspaceError(409, "stale_order", stale)
    }
    for (i in 0..ids.size) {
        db.query("update ${table} set sort_order = $2::int, updated_by = $3, updated_at = now() where id = $1::int",
            [ids[i].toString(), i.toString(), actor])
    }
}

public func reorderBanners(db: Db, ids: Array<Int64>, actor: String): Unit {
    reorderRows(db, "homepage_banners", "true", ids, actor, "Список баннеров изменился — обновите страницу и повторите")
}

public class Mp4Probe {
    Mp4Probe(public let container: String, public let durationMs: Int64, public let videoCodec: String, public let width: Int64,
        public let height: Int64, public let audioCodec: ?String) {}
}

func probeError(code: String, message: String): ApiError {
    workspaceError(422, code, message)
}

func readAt(path: String, offset: Int64, length: Int64): Array<Byte> {
    readSlice(path, offset, length)
}

func childBoxes(bytes: Array<Byte>, start: Int64, end: Int64): Array<(String, Int64, Int64)> {
    let out = ArrayList<(String, Int64, Int64)>()
    var offset = start
    while (offset + 8 <= end) {
        var size = be32(bytes, offset)
        let kind = fourcc(bytes, offset + 4)
        var header = 8
        if (size == 1) {
            size = be32(bytes, offset + 8) << 32 | be32(bytes, offset + 12)
            header = 16
        } else if (size == 0) {
            size = end - offset
        }
        if (size < header || offset + size > end) {
            break
        }
        out.add((kind, offset + header, offset + size))
        offset += size
    }
    out.toArray()
}

func childBox(bytes: Array<Byte>, box: (String, Int64, Int64), kind: String): ?(String, Int64, Int64) {
    childBoxes(bytes, box[1], box[2]) |> filter { child: (String, Int64, Int64) => child[0] == kind } |> first
}

func boxDuration(bytes: Array<Byte>, box: (String, Int64, Int64)): (Int64, Int64) {
    let base = box[1] + 4
    if (bytes[box[1]] == 1) {
        (be32(bytes, base + 16), be32(bytes, base + 20) << 32 | be32(bytes, base + 24))
    } else {
        (be32(bytes, base + 8), be32(bytes, base + 12))
    }
}

func millis(timing: (Int64, Int64)): ?Int64 {
    let (scale, duration) = timing
    if (scale > 0 && duration > 0) { (duration * 1000 + scale / 2) / scale } else { None }
}

public func probeMp4(path: String): Mp4Probe {
    let size = FileInfo(path).size
    let notVideo = probeError("not_video", "Файл не является видео MP4/MOV")
    let truncated = probeError("truncated", "Файл видео обрезан или повреждён")
    if (size < 32) {
        throw notVideo
    }
    if (!["ftyp", "wide", "mdat", "moov", "free", "skip"].contains(fourcc(readAt(path, 0, 12), 4))) {
        throw notVideo
    }
    let boxes = ArrayList<(String, Int64, Int64, Int64)>()
    var offset = 0
    while (offset + 8 <= size && boxes.size < MAX_TOP_BOXES) {
        let header = readAt(path, offset, 16)
        if (header.size < 8) {
            break
        }
        var boxSize = be32(header, 0)
        var headerSize = 8
        if (boxSize == 1) {
            if (header.size < 16) {
                break
            }
            boxSize = be32(header, 8) << 32 | be32(header, 12)
            headerSize = 16
        } else if (boxSize == 0) {
            boxSize = size - offset
        }
        if (boxSize < headerSize || offset + boxSize > size) {
            throw truncated
        }
        boxes.add((fourcc(header, 4), offset, boxSize, headerSize))
        offset += boxSize
    }
    let ftyp = boxes |> filter { b: (String, Int64, Int64, Int64) => b[0] == "ftyp" } |> first
    let brand = match (ftyp) {
        case Some(box) => fourcc(readAt(path, box[1] + box[3], 4), 0)
        case None => "qt  "
    }
    let moovBox = (boxes |> filter { b: (String, Int64, Int64, Int64) => b[0] == "moov" } |> first) ??
        throw probeError("no_moov", "В файле нет описания дорожек (moov) — файл неполный")
    if (!(boxes |> any { b: (String, Int64, Int64, Int64) => b[0] == "mdat" })) {
        throw probeError("no_media", "В файле нет видеоданных")
    }
    if (moovBox[2] > MAX_MOOV_BYTES) {
        throw probeError("corrupt", "Повреждённый файл видео")
    }
    let moov = readAt(path, moovBox[1], moovBox[2])
    if (moov.size < moovBox[2]) {
        throw truncated
    }
    let root = ("moov", moovBox[3], moovBox[2])
    if (childBox(moov, root, "mvex").isSome()) {
        throw probeError("fragmented", "Фрагментированные MP4 не поддерживаются — экспортируйте видео обычным MP4")
    }
    var durationMs = childBox(moov, root, "mvhd").flatMap { box: (String, Int64, Int64) => millis(boxDuration(moov, box)) }
    var video: ?(String, Int64, Int64, ?Int64) = None
    var audio: ?String = None
    for (trak in childBoxes(moov, root[1], root[2]) where trak[0] == "trak") {
        let mdia = childBox(moov, trak, "mdia") ?? continue
        let hdlr = childBox(moov, mdia, "hdlr") ?? continue
        let handler = fourcc(moov, hdlr[1] + 8)
        let stbl = childBox(moov, mdia, "minf").flatMap { minf: (String, Int64, Int64) => childBox(moov, minf, "stbl") }
        let codec = stbl.flatMap { box: (String, Int64, Int64) => childBox(moov, box, "stsd") }.map {
            stsd: (String, Int64, Int64) => fourcc(moov, stsd[1] + 12) } ?? ""
        let trackMs = childBox(moov, mdia, "mdhd").flatMap { box: (String, Int64, Int64) => millis(boxDuration(moov, box)) }
        if (handler == "vide" && video.isNone()) {
            let dims = match (childBox(moov, trak, "tkhd")) {
                case Some(tkhd) =>
                    let matrix = tkhd[1] + (if (moov[tkhd[1]] == 1) { 36 } else { 24 }) + 16
                    let a = be32(moov, matrix)
                    let b = be32(moov, matrix + 4)
                    let w = (be32(moov, matrix + 36) + 32768) / 65536
                    let h = (be32(moov, matrix + 40) + 32768) / 65536
                    let rotated = a == 0 && (b == 0x10000 || b == 0xFFFF0000)
                    if (rotated) { (h, w) } else { (w, h) }
                case None => (0, 0)
            }
            video = (codec, dims[0], dims[1], trackMs)
        } else if (handler == "soun" && audio.isNone()) {
            audio = codec
        }
    }
    let (videoCodec, width, height, videoMs) = video ?? throw probeError("no_video_track", "В файле нет видеодорожки")
    if (durationMs.isNone()) {
        durationMs = videoMs
    }
    let duration = durationMs ?? throw probeError("no_duration", "Не удалось определить длительность видео")
    if (width <= 0 || height <= 0) {
        throw probeError("no_dimensions", "Не удалось определить размер кадра")
    }
    Mp4Probe(if (brand == "qt  ") { "mov" } else { "mp4" }, duration, videoCodec, width, height, audio)
}

public func validateProbe(probe: Mp4Probe): Unit {
    if (!STORY_VIDEO_CODECS.contains(probe.videoCodec)) {
        throw workspaceError(422, "unsupported_codec",
            "Видеокодек «${if (probe.videoCodec == "") { "неизвестен" } else { probe.videoCodec }}» не поддерживается. Нужен H.264 или HEVC.")
    }
    if (probe.durationMs > MAX_STORY_MS) {
        throw workspaceError(422, "too_long", "Видео длиннее 3 мин. Обрежьте его перед загрузкой — мы не обрезаем видео сами.")
    }
    if (probe.durationMs < MIN_STORY_MS) {
        throw workspaceError(422, "too_short", "Видео короче 1 секунды.")
    }
}

public func needsPlaybackCopy(probe: Mp4Probe): Bool {
    !(probe.container == "mp4" && PLAYABLE_VIDEO_CODECS.contains(probe.videoCodec) &&
        (probe.audioCodec.isNone() || probe.audioCodec == Some("mp4a")))
}

let ADMIN_STORY_JSON = "jsonb_build_object('id', s.id, 'publicId', s.public_id, 'title', s.title, 'status', s.status, " +
    "'error', case when s.status = 'failed' then s.error end, 'publishRequested', s.publish_requested, " +
    "'hasVideo', s.original_key is not null, 'hasPlayback', s.playback_key is not null, 'hasPoster', s.poster_key is not null, " +
    "'transcoded', s.playback_key is not null and s.playback_key <> s.original_key, 'originalName', s.original_name, " +
    "'originalBytes', s.original_bytes, 'playbackBytes', s.playback_bytes, 'durationMs', s.duration_ms, 'width', s.width, " +
    "'height', s.height, 'videoCodec', s.video_codec, 'audioCodec', s.audio_codec, 'posterTimeMs', s.poster_time_ms, " +
    "'sortOrder', s.sort_order, 'publishedAt', s.published_at, 'createdBy', s.created_by, 'createdAt', s.created_at, " +
    "'updatedAt', s.updated_at, 'posterUrl', case when s.poster_key is not null then '/api/admin/workspace/stories/' || s.id || " +
    "'/media/poster?v=' || right(s.poster_key, 12) end, 'videoUrl', case when s.playback_key is not null then " +
    "'/api/admin/workspace/stories/' || s.id || '/media/video?v=' || right(s.playback_key, 12) end, " +
    "'originalUrl', case when s.original_key is not null then '/api/admin/workspace/stories/' || s.id || '/media/original' end)"

public func listAdminStories(db: Db): JsonValue {
    db.json("select coalesce(jsonb_agg(${ADMIN_STORY_JSON} order by case when s.status = 'published' then 0 else 1 end, " +
        "s.sort_order, s.created_at desc), '[]')::text from stories s", [])
}

func adminStory(db: Db, id: Int64): JsonValue {
    db.json("select ${ADMIN_STORY_JSON}::text from stories s where s.id = $1::int", [id.toString()])
}

func lockedStory(db: Db, id: Int64): JsonObject {
    match (db.json("select to_jsonb(s)::text from stories s where id = $1::int for update", [id.toString()])) {
        case found: JsonObject => found
        case _ => throw workspaceError(404, "not_found", "История не найдена")
    }
}

func storyTitle(value: ?JsonValue): ?String {
    let text = normalizeName(jsonScalar(value))
    if (text == "") {
        return None
    }
    if (text.toRuneArray().size > MAX_STORY_TITLE) {
        throw workspaceError(400, "title_too_long", "Заголовок длиннее ${MAX_STORY_TITLE} символов")
    }
    text
}

let SETTLED_STATUS = "case when original_key is not null and playback_key is null then 'processing' when playback_key " +
    "is not null and poster_key is not null then 'ready' else 'draft' end"
let PUBLISH_FIELDS = "status = 'published', publish_requested = false, published_at = now(), published_by = $2, " +
    "sort_order = (select coalesce(min(sort_order), 0) - 1 from stories where status = 'published')"

public func createStory(db: Db, title: ?JsonValue, actor: String): Int64 {
    Int64.parse(db.query("insert into stories (title, status, created_by, updated_by) values ($1, 'draft', $2, $2) " +
        "returning id::text", [storyTitle(title), actor])[0].getOrThrow())
}

public func attachVideo(db: Db, id: Int64, key: String, bytes: Int64, name: ?String, probe: Mp4Probe, actor: String): (String,
    Array<String>) {
    let row = lockedStory(db, id)
    if (jsonText(row, "status") == "published") {
        throw workspaceError(409, "published", "Снимите историю с публикации, прежде чем заменять видео")
    }
    let copy = needsPlaybackCopy(probe)
    let status = jsonScalar(db.json("update stories set original_key = $2, original_mime = $3, original_bytes = $4::bigint, " +
        "original_name = $5, playback_key = case when $6::boolean then null else $2 end, playback_mime = case when $6::boolean " +
        "then null else 'video/mp4' end, playback_bytes = case when $6::boolean then null else $4::bigint end, poster_key = null, " +
        "poster_time_ms = null, duration_ms = $7::int, width = $8::int, height = $9::int, video_codec = $10, audio_codec = $11, " +
        "error = null, processing_owner = null, processing_until = null, processing_attempts = 0, publish_requested = false, " +
        "updated_by = $12, updated_at = now() where id = $1::int returning to_jsonb(status)::text",
        [id.toString(), key, if (probe.container == "mov") { "video/quicktime" } else { "video/mp4" }, bytes.toString(), name,
            copy.toString(), probe.durationMs.toString(), probe.width.toString(), probe.height.toString(), probe.videoCodec,
            probe.audioCodec, actor]))
    let settled = jsonScalar(db.json("update stories set status = ${SETTLED_STATUS} where id = $1::int returning to_jsonb(status)::text",
        [id.toString()]))
    let stale = [jsonText(row, "original_key"), jsonText(row, "playback_key"), jsonText(row, "poster_key")] |> filter {
        old: String => old != "" && old != key } |> collectArray
    (if (settled == "") { status } else { settled }, HashSet<String>(stale).toArray())
}

public func attachPoster(db: Db, id: Int64, key: String, timeMs: ?Int64, actor: String): (Bool, Array<String>) {
    let row = lockedStory(db, id)
    if (jsonText(row, "original_key") == "") {
        throw workspaceError(409, "no_video", "Сначала загрузите видео")
    }
    let status = jsonText(row, "status")
    db.query("update stories set poster_key = $3, poster_time_ms = $4::int, updated_by = $2, updated_at = now() where id = $1::int",
        [id.toString(), actor, key, timeMs.map { t: Int64 => max(0, t).toString() }])
    if (status != "published" && status != "failed") {
        db.query("update stories set status = ${SETTLED_STATUS} where id = $1::int", [id.toString()])
        db.query("update stories set ${PUBLISH_FIELDS} where id = $1::int and publish_requested and status = 'ready'",
            [id.toString(), actor])
    }
    let after = jsonScalar(db.json("select to_jsonb(status)::text from stories where id = $1::int", [id.toString()]))
    let old = jsonText(row, "poster_key")
    (after == "published", if (old != "" && old != key) { [old] } else { [] })
}

public func publishStory(db: Db, id: Int64, actor: String): (Bool, Bool) {
    let row = lockedStory(db, id)
    let status = jsonText(row, "status")
    if (status == "published") {
        return (true, false)
    }
    if (status == "failed") {
        throw workspaceError(409, "failed", jsonText(row, "error").emptyToNone() ?? "Видео не удалось подготовить")
    }
    if (jsonText(row, "original_key") == "") {
        throw workspaceError(409, "no_video", "Загрузите видео")
    }
    if (status == "processing" || jsonText(row, "playback_key") == "") {
        db.query("update stories set publish_requested = true, updated_by = $2, updated_at = now() where id = $1::int",
            [id.toString(), actor])
        return (false, true)
    }
    if (jsonText(row, "poster_key") == "") {
        throw workspaceError(409, "no_poster", "Выберите обложку")
    }
    db.query("update stories set ${PUBLISH_FIELDS}, updated_by = $2, updated_at = now() where id = $1::int", [id.toString(), actor])
    (true, false)
}

public func unpublishStory(db: Db, id: Int64, actor: String): Bool {
    let row = lockedStory(db, id)
    let published = jsonText(row, "status") == "published"
    db.query("update stories set publish_requested = false, updated_by = $2, updated_at = now(), status = case when $3::boolean " +
        "then ${SETTLED_STATUS} else status end, published_at = case when $3::boolean then null else published_at end, " +
        "published_by = case when $3::boolean then null else published_by end where id = $1::int",
        [id.toString(), actor, published.toString()])
    published
}

public func deleteStory(db: Db, id: Int64): (Bool, Array<String>) {
    let row = lockedStory(db, id)
    db.query("delete from stories where id = $1::int", [id.toString()])
    let keys = [jsonText(row, "original_key"), jsonText(row, "playback_key"), jsonText(row, "poster_key")] |>
        filter { key: String => key != "" } |> collectArray
    (jsonText(row, "status") == "published", HashSet<String>(keys).toArray())
}

public func reorderStories(db: Db, ids: Array<Int64>, actor: String): Unit {
    reorderRows(db, "stories", "status = 'published'", ids, actor, "Список историй изменился — обновите страницу и повторите")
}

func ffmpegBinary(): String {
    getVariable("FFMPEG_PATH") ?? "ffmpeg"
}

public func hasFfmpeg(): Bool {
    try {
        execute(ffmpegBinary(), ["-hide_banner", "-version"], stdOut: Discard, stdErr: Discard, timeout: Duration.second * 10) == 0
    } catch (_: Exception) {
        false
    }
}

func playbackArgs(story: JsonObject, input: String, output: String): Array<String> {
    let videoCopy = PLAYABLE_VIDEO_CODECS.contains(jsonText(story, "video_codec"))
    let audio = jsonText(story, "audio_codec")
    let audioCopy = audio == "" || audio == "mp4a"
    let args = ArrayList<String>(["-hide_banner", "-nostdin", "-y", "-i", input, "-map", "0:v:0", "-map", "0:a:0?",
        "-map_metadata", "0"])
    args.add(all: if (videoCopy) { ["-c:v", "copy"] } else {
        ["-c:v", "libx264", "-preset", "slow", "-crf", "17", "-profile:v", "high", "-pix_fmt", "yuv420p"] })
    args.add(all: if (audioCopy) { ["-c:a", "copy"] } else { ["-c:a", "aac", "-b:a", "256k"] })
    args.add(all: ["-movflags", "+faststart", "-f", "mp4", output])
    args.toArray()
}

func failStory(db: Db, story: JsonObject, owner: String, message: String): Unit {
    db.query("update stories set status = 'failed', error = $3, publish_requested = false, processing_owner = null, " +
        "processing_until = null, updated_at = now() where id = $1::int and processing_owner = $2 and original_key = $4",
        [jsonScalar(story.get("id")), owner, message, jsonText(story, "original_key")])
}

func processStory(db: Db, story: JsonObject, owner: String, events: Events): Unit {
    let id = jsonScalar(story.get("id"))
    if (!hasFfmpeg()) {
        failStory(db, story, owner, "Этому видео нужна совместимая копия, но на сервере нет ffmpeg. Загрузите MP4 с H.264/AAC " +
            "или установите ffmpeg.")
        return
    }
    let input = mediaPathOf(jsonText(story, "original_key"))
    let playbackKey = newMediaKey("stories/${jsonText(story, "public_id")}", "mp4")
    let output = mediaPathOf(playbackKey)
    let partial = "${output}.part"
    let created = ArrayList<String>()
    try {
        ensureFolder(output)
        if (execute(ffmpegBinary(), playbackArgs(story, input, partial), stdOut: Discard, stdErr: Discard,
            timeout: TRANSCODE_TIMEOUT) != 0) {
            throw Exception("ffmpeg failed")
        }
        rename(partial, to: output)
        created.add(playbackKey)
        var posterKey = jsonText(story, "poster_key")
        if (posterKey == "") {
            let seek = match (integer(story, "poster_time_ms")) {
                case Some(ms) => ["-ss", "${ms / 1000}.${"${ms % 1000}".padStart(3, padding: "0")}"]
                case None => Array<String>()
            }
            let (code, jpeg, _) = executeWithOutput(ffmpegBinary(), ["-hide_banner", "-nostdin"].concat(seek).concat(["-i", input,
                "-vf", "thumbnail=120", "-frames:v", "1", "-q:v", "2", "-f", "image2", "-c:v", "mjpeg", "pipe:1"]), stdIn: Discard)
            if (code != 0 || jpeg.isEmpty()) {
                throw Exception("poster failed")
            }
            posterKey = newMediaKey("stories/${jsonText(story, "public_id")}", "jpg")
            putMedia(posterKey, jpeg)
            created.add(posterKey)
        }
        let updated = db.json("update stories set playback_key = $3, playback_mime = 'video/mp4', playback_bytes = $4::bigint, " +
            "poster_key = coalesce(poster_key, $5), status = case when publish_requested then 'published' else 'ready' end, " +
            "published_at = case when publish_requested then now() else published_at end, published_by = case when " +
            "publish_requested then updated_by else published_by end, sort_order = case when publish_requested then " +
            "(select coalesce(min(sort_order), 0) - 1 from stories where status = 'published') else sort_order end, " +
            "publish_requested = false, error = null, processing_owner = null, processing_until = null, updated_at = now() " +
            "where id = $1::int and processing_owner = $2 and original_key = $6 and status = 'processing' " +
            "returning jsonb_build_object('status', status, 'poster', poster_key)::text",
            [id, owner, playbackKey, FileInfo(output).size.toString(), posterKey, jsonText(story, "original_key")])
        match (updated) {
            case found: JsonObject =>
                if (jsonText(found, "poster") != posterKey && posterKey != jsonText(story, "poster_key")) {
                    removeMediaKeys([posterKey])
                }
            case _ => removeMediaKeys(created.toArray())
        }
    } catch (e: Exception) {
        try {
            removeIfExists(partial)
        } catch (_: Exception) {}
        removeMediaKeys(created.toArray())
        eprintln("[Stories] processing failed story=${id}: ${e.message}")
        if ((integer(story, "processing_attempts") ?? 0) >= STORY_ATTEMPTS) {
            failStory(db, story, owner, "Не удалось подготовить видео к показу. Попробуйте экспортировать его заново в MP4 (H.264).")
        } else {
            db.query("update stories set processing_owner = null, processing_until = null where id = $1::int and " +
                "processing_owner = $2", [id, owner])
        }
    }
    events.publish("story.updated", 0)
}

public func processStories(db: Db, events: Events): Unit {
    let owner = "stories-${toHexString(mediaNames.nextBytes(4))}"
    for (_ in 0..STORY_BATCH) {
        let claimed = db.json("update stories set processing_owner = $1, processing_until = now() + interval " +
            "'${STORY_LEASE_MINUTES} minutes', processing_attempts = processing_attempts + 1, updated_at = now() where id = (" +
            "select id from stories where status = 'processing' and (processing_until is null or processing_until < now()) " +
            "order by updated_at, id for update skip locked limit 1) returning to_jsonb(stories)::text", [owner])
        match (claimed) {
            case story: JsonObject => processStory(db, story, owner, events)
            case _ => break
        }
    }
}

public func startStoryProcessor(db: Db, events: Events): Unit {
    synchronized(storyWake) {
        if (storyProcessorRunning) {
            return
        }
        storyProcessorRunning = true
    }
    spawn {
        while (true) {
            try {
                processStories(db, events)
            } catch (e: Exception) {
                eprintln("[Stories] processor tick failed: ${e.message}")
            }
            sleep(STORY_POLL)
        }
    }
}

public func wakeStoryProcessor(db: Db, events: Events): Unit {
    spawn {
        try {
            processStories(db, events)
        } catch (e: Exception) {
            eprintln("[Stories] wake failed: ${e.message}")
        }
    }
}

func streamToMedia(body: InputStream, key: String, expected: Int64, limit: Int64): Unit {
    let path = mediaPathOf(key)
    ensureFolder(path)
    let partial = "${path}.part"
    let file = File(partial, OpenMode.Write)
    var total = 0
    try {
        let chunk = Array<Byte>(UPLOAD_CHUNK, repeat: 0)
        while (true) {
            let read = body.read(chunk)
            if (read <= 0) {
                break
            }
            total += read
            if (total > limit) {
                throw workspaceError(413, "too_large", "Файл больше ${limit / 1048576} МБ")
            }
            file.write(chunk[..read])
        }
    } catch (e: Exception) {
        file.close()
        removeIfExists(partial)
        throw e
    }
    file.close()
    if (total != expected) {
        removeIfExists(partial)
        throw workspaceError(400, "incomplete", "Загрузка прервана: получены не все данные")
    }
    rename(partial, to: path)
}

func readUpload(body: InputStream, limit: Int64, message: String): Array<Byte> {
    let bytes = ArrayList<Byte>()
    let chunk = Array<Byte>(UPLOAD_CHUNK, repeat: 0)
    while (true) {
        let read = body.read(chunk)
        if (read <= 0) {
            break
        }
        if (bytes.size + read > limit) {
            throw workspaceError(413, "too_large", message)
        }
        bytes.add(all: chunk[..read])
    }
    bytes.toArray()
}

func idsOf(value: ?JsonValue): Array<Int64> {
    let ids = jsonArrayOf(value) |> map { v: JsonValue => positiveId(jsonScalar(Some(v))) ?? 0 } |> collectArray
    if (ids.size > MAX_REORDER || ids.contains(0)) {
        throw workspaceError(400, "invalid_request", "Неверный порядок")
    }
    ids
}

public class AdminMedia {
    public AdminMedia(let db: Db, let auth: Auth, let events: Events) {}

    public func register(router: Router): Unit {
        router.get("/api/admin/workspace/banners", banners)
        router.post("/api/admin/workspace/banners", createBannerRoute)
        router.post("/api/admin/workspace/banners/reorder", reorderBannerRoute)
        router.patch("/api/admin/workspace/banners/:id", updateBannerRoute)
        router.delete("/api/admin/workspace/banners/:id", deleteBannerRoute)
        router.get("/api/admin/workspace/banners/:id/media/:kind", bannerMedia)
        router.get("/api/admin/workspace/stories", stories)
        router.post("/api/admin/workspace/stories", createStoryRoute)
        router.post("/api/admin/workspace/stories/reorder", reorderStoryRoute)
        router.patch("/api/admin/workspace/stories/:id", updateStoryRoute)
        router.delete("/api/admin/workspace/stories/:id", deleteStoryRoute)
        router.get("/api/admin/workspace/stories/:id/media/:kind", storyMedia)
    }

    func audited(session: Session, action: String, entity: String, body: JsonObject, request: JsonObject,
        mutate: () -> (String, JsonValue)): (Bool, JsonValue) {
        runAudited(db, AuditedMutation(adminActor(session), action, entity, jsonText(body, "submissionKey"), request), mutate)
    }

    func announce(kind: String): Unit {
        events.publish(kind, 0)
    }

    func bannerId(request: Request): Int64 {
        positiveId(request.param("id")) ?? throw workspaceError(404, "not_found", "Баннер не найден")
    }

    func storyId(request: Request): Int64 {
        positiveId(request.param("id")) ?? throw workspaceError(404, "not_found", "История не найдена")
    }

    func banners(request: Request): Response {
        auth.requireAdmin(request)
        ensureSeedBannerMedia(db)
        let destinations = JsonArray()
        for ((key, label, hint) in BANNER_DESTINATION_LABELS) {
            destinations.add(jsonOf([("key", JsonString(key)), ("label", JsonString(label)), ("hint", JsonString(hint))]))
        }
        ok(jsonOf([("banners", listAdminBanners(db)), ("destinations", destinations), ("limits", jsonOf([
            ("maxBytes", JsonInt(MAX_BANNER_BYTES)), ("maxTitleLength", JsonInt(MAX_BANNER_TITLE)),
            ("maxAltLength", JsonInt(MAX_BANNER_ALT)), ("desktop", DESKTOP_BANNER.json()), ("mobile", MOBILE_BANNER.json())]))]))
    }

    func createBannerRoute(request: Request): Response {
        let session = auth.requireAdmin(request)
        let body = request.json()
        let fields = parseBannerFields(body)
        let (_, result) = audited(session, "banner.create", "banner", body, jsonOf([("title", jsonOrNull(fields.title)),
            ("destination", jsonOrNull(fields.destination)), ("status", JsonString(fields.status ?? "draft"))])) {
            let id = createBanner(db, fields, adminActor(session))
            (id.toString(), jsonOf([("bannerId", JsonInt(id))]))
        }
        announce("banner.updated")
        ok(jsonOf([("banner", adminBanner(db, integer(objectAt(result), "bannerId") ?? 0))]), status: 201)
    }

    func updateBannerRoute(request: Request): Response {
        let session = auth.requireAdmin(request)
        let id = bannerId(request)
        let body = request.json()
        let action = jsonText(body, "action")
        if (!["update", "publish", "unpublish"].contains(action)) {
            throw workspaceError(400, "invalid_action", "Неизвестное действие")
        }
        let fields = if (action == "update") { parseBannerFields(body, partial: true) } else { BannerFields() }
        let (duplicate, result) = audited(session, "banner.${action}", "banner", body, jsonOf([("id", JsonInt(id))])) {
            let actor = adminActor(session)
            if (action == "update") {
                let (_, stale) = updateBanner(db, id, fields, actor)
                (id.toString(), jsonOf([("staleKeys", stringArray(stale))]))
            } else {
                setBannerStatus(db, id, if (action == "publish") { "published" } else { "draft" }, actor)
                (id.toString(), jsonOf([("staleKeys", JsonArray())]))
            }
        }
        if (!duplicate) {
            removeMediaKeys(jsonStrings(objectAt(result).get("staleKeys") ?? JsonArray()))
        }
        announce("banner.updated")
        ok(jsonOf([("banner", adminBanner(db, id))]))
    }

    func deleteBannerRoute(request: Request): Response {
        let session = auth.requireAdmin(request)
        let id = bannerId(request)
        let body = if (request.body == "") { JsonObject() } else { request.json() }
        let (duplicate, result) = audited(session, "banner.delete", "banner", body, jsonOf([("id", JsonInt(id))])) {
            let (_, keys) = deleteBanner(db, id)
            (id.toString(), jsonOf([("keys", stringArray(keys))]))
        }
        if (!duplicate) {
            removeMediaKeys(jsonStrings(objectAt(result).get("keys") ?? JsonArray()))
        }
        announce("banner.updated")
        ok(jsonOf([("deleted", JsonBool(true))]))
    }

    func reorderBannerRoute(request: Request): Response {
        let session = auth.requireAdmin(request)
        let body = request.json()
        let ids = idsOf(body.get("ids"))
        audited(session, "banner.reorder", "banner", body, jsonOf([("ids", body.get("ids") ?? JsonArray())])) {
            reorderBanners(db, ids, adminActor(session))
            ("", jsonOf([("count", JsonInt(ids.size))]))
        }
        announce("banner.updated")
        ok(jsonOf([("banners", listAdminBanners(db))]))
    }

    func bannerMedia(request: Request): Response {
        auth.requireAdmin(request)
        let kind = request.param("kind")
        if (!MEDIA_KINDS.contains(kind)) {
            return fail(404, "Not found")
        }
        let row = match (db.json("select to_jsonb(b)::text from homepage_banners b where id = $1::int",
            [bannerId(request).toString()])) {
            case found: JsonObject => found
            case _ => return fail(404, "Not found")
        }
        let key = jsonText(row, "${kind}_key")
        if (key == "") {
            return fail(404, "Not found")
        }
        if (key.startsWith("banners/seed/")) {
            ensureSeedBannerMedia(db)
        }
        let mime = jsonText(row, "${kind}_mime")
        sendMedia(request, key, if (mime == "") { "image/jpeg" } else { mime }, "private, no-cache")
    }

    func stories(request: Request): Response {
        auth.requireAdmin(request)
        ok(jsonOf([("stories", listAdminStories(db)), ("transcoder", JsonBool(hasFfmpeg())), ("limits", jsonOf([
            ("maxBytes", JsonInt(MAX_STORY_BYTES)), ("maxDurationMs", JsonInt(MAX_STORY_MS)),
            ("minDurationMs", JsonInt(MIN_STORY_MS)), ("maxPosterBytes", JsonInt(MAX_POSTER_BYTES)),
            ("maxTitleLength", JsonInt(MAX_STORY_TITLE))]))]))
    }

    func createStoryRoute(request: Request): Response {
        let session = auth.requireAdmin(request)
        let body = request.json()
        let (_, result) = audited(session, "story.create", "story", body, jsonOf([("title", body.get("title") ?? JsonNull())])) {
            let id = createStory(db, body.get("title"), adminActor(session))
            (id.toString(), jsonOf([("storyId", JsonInt(id))]))
        }
        announce("story.updated")
        ok(jsonOf([("story", adminStory(db, integer(objectAt(result), "storyId") ?? 0))]), status: 201)
    }

    func updateStoryRoute(request: Request): Response {
        let session = auth.requireAdmin(request)
        let id = storyId(request)
        let body = request.json()
        let action = jsonText(body, "action")
        if (!["publish", "unpublish", "title"].contains(action)) {
            throw workspaceError(400, "invalid_action", "Неизвестное действие")
        }
        let (_, result) = audited(session, "story.${action}", "story", body, jsonOf([("id", JsonInt(id))])) {
            let actor = adminActor(session)
            match (action) {
                case "title" =>
                    lockedStory(db, id)
                    db.query("update stories set title = $2, updated_by = $3, updated_at = now() where id = $1::int",
                        [id.toString(), storyTitle(body.get("title")), actor])
                    (id.toString(), jsonOf([("queued", JsonBool(false))]))
                case "publish" =>
                    let (_, queued) = publishStory(db, id, actor)
                    (id.toString(), jsonOf([("queued", JsonBool(queued))]))
                case _ =>
                    unpublishStory(db, id, actor)
                    (id.toString(), jsonOf([("queued", JsonBool(false))]))
            }
        }
        announce("story.updated")
        ok(jsonOf([("story", adminStory(db, id)), ("queued", objectAt(result).get("queued") ?? JsonBool(false))]))
    }

    func deleteStoryRoute(request: Request): Response {
        let session = auth.requireAdmin(request)
        let id = storyId(request)
        let body = if (request.body == "") { JsonObject() } else { request.json() }
        let (duplicate, result) = audited(session, "story.delete", "story", body, jsonOf([("id", JsonInt(id))])) {
            let (_, keys) = deleteStory(db, id)
            (id.toString(), jsonOf([("keys", stringArray(keys))]))
        }
        if (!duplicate) {
            removeMediaKeys(jsonStrings(objectAt(result).get("keys") ?? JsonArray()))
        }
        announce("story.updated")
        ok(jsonOf([("deleted", JsonBool(true))]))
    }

    func reorderStoryRoute(request: Request): Response {
        let session = auth.requireAdmin(request)
        let body = request.json()
        let ids = idsOf(body.get("ids"))
        audited(session, "story.reorder", "story", body, jsonOf([("ids", body.get("ids") ?? JsonArray())])) {
            reorderStories(db, ids, adminActor(session))
            ("", jsonOf([("count", JsonInt(ids.size))]))
        }
        announce("story.updated")
        ok(jsonOf([("stories", listAdminStories(db))]))
    }

    func storyMedia(request: Request): Response {
        auth.requireAdmin(request)
        let kind = request.param("kind")
        let row = match (db.json("select to_jsonb(s)::text from stories s where id = $1::int", [storyId(request).toString()])) {
            case found: JsonObject => found
            case _ => return fail(404, "Not found")
        }
        let (key, mime) = match (kind) {
            case "poster" => (jsonText(row, "poster_key"), "image/jpeg")
            case "video" => (jsonText(row, "playback_key"), jsonText(row, "playback_mime"))
            case "original" => (jsonText(row, "original_key"), jsonText(row, "original_mime"))
            case _ => return fail(404, "Not found")
        }
        if (key == "") {
            return fail(404, "Not found")
        }
        sendMedia(request, key, if (mime == "") { "video/mp4" } else { mime }, "private, no-cache")
    }

    public func upload(request: Request, body: InputStream, length: ?Int64, contentType: String): ?Response {
        let segments = request.path.split("/", removeEmpty: true)
        if (segments.size < 5 || segments[0] != "api" || segments[1] != "admin" || segments[2] != "workspace") {
            return None
        }
        let session = auth.requireAdmin(request)
        if (segments.size == 5 && segments[3] == "banners" && segments[4] == "upload") {
            let kind = request.query("kind") ?? ""
            if (!MEDIA_KINDS.contains(kind)) {
                throw workspaceError(400, "invalid_kind", "Неизвестный тип изображения")
            }
            if ((length ?? 0) > MAX_BANNER_BYTES) {
                throw workspaceError(413, "too_large", "Файл больше 12 МБ")
            }
            return ok(jsonOf([("upload", storeBannerUpload(readUpload(body, MAX_BANNER_BYTES, "Файл больше 12 МБ"), kind))]),
                status: 201)
        }
        if (segments.size == 6 && segments[3] == "stories") {
            let id = positiveId(segments[4]) ?? throw workspaceError(404, "not_found", "История не найдена")
            match (segments[5]) {
                case "video" => return uploadVideo(session, request, id, body, length, contentType)
                case "poster" => return uploadPoster(session, request, id, body)
                case _ => ()
            }
        }
        None
    }

    func uploadVideo(session: Session, request: Request, id: Int64, body: InputStream, length: ?Int64,
        contentType: String): Response {
        let size = length ?? throw workspaceError(411, "length_required", "Не указан размер файла")
        if (size <= 0) {
            throw workspaceError(411, "length_required", "Не указан размер файла")
        }
        if (size > MAX_STORY_BYTES) {
            throw workspaceError(413, "too_large", "Файл больше ${MAX_STORY_BYTES / 1048576} МБ")
        }
        let existing = lockedStoryRead(id)
        if (jsonText(existing, "status") == "published") {
            throw workspaceError(409, "published", "Снимите историю с публикации, прежде чем заменять видео")
        }
        let extension = if (contentType.toAsciiLower().contains("quicktime")) { "mov" } else { "mp4" }
        let key = newMediaKey("stories/${jsonText(existing, "public_id")}", extension)
        streamToMedia(body, key, size, MAX_STORY_BYTES)
        let outcome = try {
            let probe = probeMp4(mediaPathOf(key))
            validateProbe(probe)
            let name = request.query("name").map { n: String =>
                let runes = n.toRuneArray() |> filter { c: Rune => UInt32(c) >= 32 } |> collectArray
                String(runes[0..min(runes.size, MAX_FILE_NAME)])
            }
            runAudited(db, AuditedMutation(adminActor(session), "story.video", "story", request.query("submissionKey") ?? "",
                jsonOf([("id", JsonInt(id)), ("bytes", JsonInt(size)), ("durationMs", JsonInt(probe.durationMs)),
                ("codec", JsonString(probe.videoCodec))]))) {
                let (status, stale) = attachVideo(db, id, key, size, name, probe, adminActor(session))
                (id.toString(), jsonOf([("status", JsonString(status)), ("staleKeys", stringArray(stale))]))
            }
        } catch (e: Exception) {
            removeMediaKeys([key])
            throw e
        }
        let result = objectAt(outcome[1])
        removeMediaKeys(jsonStrings(result.get("staleKeys") ?? JsonArray()))
        if (jsonText(result, "status") == "processing") {
            wakeStoryProcessor(db, events)
        }
        announce("story.updated")
        ok(jsonOf([("story", adminStory(db, id))]))
    }

    func lockedStoryRead(id: Int64): JsonObject {
        match (db.json("select to_jsonb(s)::text from stories s where id = $1::int", [id.toString()])) {
            case found: JsonObject => found
            case _ => throw workspaceError(404, "not_found", "История не найдена")
        }
    }

    func uploadPoster(session: Session, request: Request, id: Int64, body: InputStream): Response {
        let story = lockedStoryRead(id)
        let bytes = readUpload(body, MAX_POSTER_BYTES, "Обложка слишком большая")
        if (bytes.size < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8 || jpegInfo(bytes).isNone()) {
            throw workspaceError(422, "not_image", "Обложка должна быть изображением JPEG")
        }
        let timeMs = Int64.tryParse(request.query("timeMs") ?? "")
        let key = newMediaKey("stories/${jsonText(story, "public_id")}", "jpg")
        putMedia(key, bytes)
        let outcome = try {
            runAudited(db, AuditedMutation(adminActor(session), "story.poster", "story", request.query("submissionKey") ?? "",
                jsonOf([("id", JsonInt(id)), ("timeMs", match (timeMs) {
                    case Some(t) => JsonInt(t)
                    case None => JsonNull()
                })]))) {
                let (_, stale) = attachPoster(db, id, key, timeMs, adminActor(session))
                (id.toString(), jsonOf([("staleKeys", stringArray(stale))]))
            }
        } catch (e: Exception) {
            removeMediaKeys([key])
            throw e
        }
        removeMediaKeys(jsonStrings(objectAt(outcome[1]).get("staleKeys") ?? JsonArray()))
        announce("story.updated")
        ok(jsonOf([("story", adminStory(db, id))]))
    }
}
