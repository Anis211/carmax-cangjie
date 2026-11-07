package carmax_server.services

import std.collection.*
import std.convert.*
import std.time.*
import stdx.encoding.base64.*
import stdx.encoding.hex.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*

const MAX_PIXELS: UInt64 = 50_000_000
const JPEG_QUALITY: UIntNative = 88
const REMOVE_ALPHA_CHANNEL: Int32 = 12
const MAGICK_TRUE: Int32 = 1
const MAGICK_FALSE: Int32 = 0
const SNIFF_BYTES = 12
const IMAGE_CACHE = "public, max-age=86400"
const IMAGE_CSP = "default-src 'none'; style-src 'unsafe-inline'; sandbox"

foreign func MagickCoreGenesis(path: CString, establishSignalHandlers: Int32): Unit
foreign func NewMagickWand(): CPointer<Unit>
foreign func DestroyMagickWand(wand: CPointer<Unit>): CPointer<Unit>
foreign func MagickSetFormat(wand: CPointer<Unit>, format: CString): Int32
foreign func MagickPingImageBlob(wand: CPointer<Unit>, blob: CPointer<UInt8>, length: UIntNative): Int32
foreign func MagickReadImageBlob(wand: CPointer<Unit>, blob: CPointer<UInt8>, length: UIntNative): Int32
foreign func MagickGetImageWidth(wand: CPointer<Unit>): UIntNative
foreign func MagickGetImageHeight(wand: CPointer<Unit>): UIntNative
foreign func MagickSetIteratorIndex(wand: CPointer<Unit>, index: IntNative): Int32
foreign func MagickGetImage(wand: CPointer<Unit>): CPointer<Unit>
foreign func MagickAutoOrientImage(wand: CPointer<Unit>): Int32
foreign func NewPixelWand(): CPointer<Unit>
foreign func DestroyPixelWand(pixel: CPointer<Unit>): CPointer<Unit>
foreign func PixelSetColor(pixel: CPointer<Unit>, color: CString): Int32
foreign func MagickSetImageBackgroundColor(wand: CPointer<Unit>, pixel: CPointer<Unit>): Int32
foreign func MagickSetImageAlphaChannel(wand: CPointer<Unit>, kind: Int32): Int32
foreign func MagickStripImage(wand: CPointer<Unit>): Int32
foreign func MagickSetImageFormat(wand: CPointer<Unit>, format: CString): Int32
foreign func MagickSetImageCompressionQuality(wand: CPointer<Unit>, quality: UIntNative): Int32
foreign func MagickGetImageBlob(wand: CPointer<Unit>, length: CPointer<UIntNative>): CPointer<UInt8>
foreign func MagickRelinquishMemory(memory: CPointer<UInt8>): CPointer<UInt8>

public func sniffImageType(bytes: Array<Byte>): ?String {
    if (bytes.size < SNIFF_BYTES) {
        return None
    }
    let ascii = { offset: Int64, text: String => text.toArray() == bytes[offset..offset + text.size] }
    if (bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) {
        "JPEG"
    } else if (bytes[..8] == [0x89u8, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
        "PNG"
    } else if (ascii(0, "GIF87a") || ascii(0, "GIF89a")) {
        "GIF"
    } else if (ascii(0, "RIFF") && ascii(8, "WEBP")) {
        "WEBP"
    } else {
        None
    }
}

public func sanitizeImage(bytes: Array<Byte>): Array<Byte> {
    let format = sniffImageType(bytes) ?? throw IllegalArgumentException("not an allowed image")
    unsafe {
        MagickCoreGenesis(CString(CPointer<UInt8>()), MAGICK_FALSE)
        let all = NewMagickWand()
        let formatName = LibC.mallocCString(format)
        let handle = acquireArrayRawData(bytes)
        try {
            MagickSetFormat(all, formatName)
            if (MagickPingImageBlob(all, handle.pointer, UIntNative(bytes.size)) != MAGICK_TRUE) {
                throw IllegalArgumentException("unreadable image")
            }
            if (UInt64(MagickGetImageWidth(all)) * UInt64(MagickGetImageHeight(all)) > MAX_PIXELS) {
                throw IllegalArgumentException("image is too large")
            }
            if (MagickReadImageBlob(all, handle.pointer, UIntNative(bytes.size)) != MAGICK_TRUE) {
                throw IllegalArgumentException("unreadable image")
            }
        } finally {
            releaseArrayRawData(handle)
            LibC.free(formatName)
        }
        MagickSetIteratorIndex(all, 0)
        let frame = MagickGetImage(all)
        DestroyMagickWand(all)
        let white = NewPixelWand()
        let colour = LibC.mallocCString("#ffffff")
        let jpeg = LibC.mallocCString("JPEG")
        let size = LibC.malloc<UIntNative>()
        try {
            PixelSetColor(white, colour)
            MagickAutoOrientImage(frame)
            MagickSetImageBackgroundColor(frame, white)
            MagickSetImageAlphaChannel(frame, REMOVE_ALPHA_CHANNEL)
            MagickStripImage(frame)
            MagickSetImageFormat(frame, jpeg)
            MagickSetFormat(frame, jpeg)
            MagickSetImageCompressionQuality(frame, JPEG_QUALITY)
            let blob = MagickGetImageBlob(frame, size)
            if (blob.isNull()) {
                throw IllegalStateException("cannot encode image")
            }
            let length = Int64(size.read())
            let output = Array<Byte>(length) { i => blob.read(i) }
            MagickRelinquishMemory(blob)
            output
        } finally {
            LibC.free(size)
            LibC.free(jpeg)
            LibC.free(colour)
            DestroyPixelWand(white)
            DestroyMagickWand(frame)
        }
    }
}

public class Images {
    let db: Db

    public init(db: Db) {
        this.db = db
    }

    public func register(router: Router): Unit {
        router.get("/api/images/:id", image)
        router.post("/api/images/bulk-upload", upload)
        router.post("/api/images/bulk-delete", remove)
    }

    func image(request: Request): Response {
        let id = Int64.tryParse(request.param("id")) ?? 0
        let notFound = Response(404, "Not found".toArray(), [("Content-Type", "text/plain")])
        if (id <= 0) {
            return notFound
        }
        let found = db.json("select json_build_object('type', content_type, 'hex', encode(data, 'hex'))::text " +
            "from images where id = $1", [id.toString()])
        if (found is JsonNull) {
            return notFound
        }
        let row = found.asObject()
        Response(200, fromHexString(row.get("hex").getOrThrow().asString().getValue()).getOrThrow(),
            [("Content-Type", row.get("type").getOrThrow().asString().getValue()), ("X-Content-Type-Options", "nosniff"),
            ("Content-Security-Policy", IMAGE_CSP), ("Cache-Control", IMAGE_CACHE)])
    }

    func upload(request: Request): Response {
        let entries = match (request.json().get("images")) {
            case Some(v) where v is JsonArray && v.asArray().size() > 0 => v.asArray().getItems()
            case _ => throw ApiError(400, "images must be a non-empty array")
        }
        let urls = JsonArray()
        for (i in 0..entries.size) {
            try {
                let raw = entries[i].asString().getValue()
                let payload = if (raw.contains(",")) { raw.split(",")[1] } else { raw }
                let data = sanitizeImage(fromBase64String(payload.trimAscii()).getOrThrow())
                let id = db.query("insert into images (data, content_type, filename) values (decode($1, 'hex'), " +
                    "'image/jpeg', $2) returning id::text",
                    [toHexString(data), "chat_${DateTime.now().toUnixTimeStamp().toMilliseconds()}_${i}.jpg"])[0]
                urls.add(JsonString("${request.baseUrl}/api/images/${id ?? ""}"))
            } catch (e: Exception) {
                eprintln("image upload entry ${i} skipped: ${e.message}")
            }
        }
        ok(jsonOf([("urls", urls)]))
    }

    func remove(request: Request): Response {
        let raw = match (request.json().get("ids")) {
            case Some(v) where v is JsonArray && v.asArray().size() > 0 => v.asArray().getItems()
            case _ => throw ApiError(400, "ids must be a non-empty array")
        }
        let ids = ArrayList<Int64>()
        let failures = JsonArray()
        for (value in raw) {
            match (imageId(value)) {
                case Some(id) where !ids.contains(id) => ids.add(id)
                case Some(_) => ()
                case None => failures.add(jsonOf([("id", JsonString(display(value))), ("error", JsonString("Invalid id"))]))
            }
        }
        let wanted = "{${String.join(ids.toArray().map { id => id.toString() }, delimiter: ",")}}"
        let deleted = HashSet<Int64>(db.query("delete from images where id = any($1::int[]) returning id::text",
            [wanted]).map { id => Int64.parse(id ?? "0") })
        let successes = JsonArray()
        for (id in ids) {
            if (deleted.contains(id)) {
                successes.add(jsonOf([("id", JsonString(id.toString())), ("success", JsonBool(true))]))
            } else {
                failures.add(jsonOf([("id", JsonString(id.toString())), ("error", JsonString("Not found"))]))
            }
        }
        ok(jsonOf([("message", JsonString("Bulk delete completed")), ("deleted", JsonInt(successes.size())),
            ("failed", JsonInt(failures.size())),
            ("details", jsonOf([("successes", successes), ("failures", failures)]))]))
    }
}

func display(value: JsonValue): String {
    if (value is JsonString) { value.asString().getValue() } else { value.toString() }
}

public func imageId(value: JsonValue): ?Int64 {
    let text = display(value).trimAscii()
    let tail = match (text.lastIndexOf("/api/images/")) {
        case Some(at) => text[at + "/api/images/".size..]
        case None => text
    }
    match (Int64.tryParse(tail)) {
        case Some(id) where id > 0 && !tail.startsWith("+") && !tail.startsWith("0") => id
        case _ => None
    }
}
