package carmax_server.services

import std.collection.*
import std.sync.*
import std.time.*
import stdx.encoding.base64.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.integrations.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*
import carmax_server.vendors.*

const KIT_INCLUDED = "included"
const KIT_MISSING = "missing"
const KIT_UNKNOWN = "unknown"
const ROSSKO_GUID_PREFIX = "NSI"
let KIT_STATUSES = [KIT_INCLUDED, KIT_MISSING, KIT_UNKNOWN]
let KIT_CHECK_TIMEOUT = Duration.second * 15
let KIT_PHOTO_TIMEOUT = Duration.second * 6
let KIT_CARD_TIMEOUT = Duration.second * 10

public type PhotoFetch = (String, Array<(String, String)>) -> WebBytes

public func fetchKitPhoto(url: String, headers: Array<(String, String)>): WebBytes {
    getBytes(url, headers, MAX_PHOTO_BYTES, KIT_PHOTO_TIMEOUT)
}

func kitPrompt(offer: VendorOffer, names: Array<String>): String {
    let listed = String.join(names |> enumerate |> map { entry: (Int64, String) => "${entry[0] + 1}) ${entry[1]}" } |> collectArray,
        delimiter: "\n")
    "На фото — товар, который выбрал клиент: ${squeezeSpaces(offer.brand)} ${squeezeSpaces(offer.article)} " +
        "«${squeezeSpaces(offer.name)}».\n\n" +
        "Посмотри на фото (и на название товара) и для каждой детали ниже определи, входит ли она в комплект поставки ЭТОГО товара:\n" +
        "${listed}\n\n" +
        "Сначала в \"seen\" перечисли ВСЕ отдельные предметы на фото, включая мелкие (кольца, гайки, шайбы, хомуты, болты, тюбики), " +
        "и только потом сопоставляй.\n" +
        "Как выглядят мелкие детали комплекта:\n" +
        "- стопорное кольцо (фиксатор, circlip) — маленькое разрезное C-образное кольцо из проволоки, обычно лежит отдельно;\n" +
        "- гайка — шестигранник; она бывает накручена на резьбовой хвостовик. Голая резьба без шестигранника — это НЕ гайка;\n" +
        "- хомуты — металлические ленты или кольца с замком;\n" +
        "- смазка — тюбик, пакетик (саше) или баночка.\n\n" +
        "- \"included\" — деталь ЯВНО видна на фото (в \"evidence\" напиши, где именно и как она выглядит) или прямо названа в " +
        "названии товара.\n" +
        "- \"missing\" — на фото показан весь комплект, ты проверил мелкие предметы, и этой детали в нём нет.\n" +
        "- \"unknown\" — по фото нельзя уверенно сказать. Если сомневаешься — \"unknown\".\n\n" +
        "Ответь СТРОГО одним JSON-объектом, без markdown:\n" +
        "{ \"seen\": [\"\"], \"items\": [ { \"n\": 1, \"evidence\": \"\", \"status\": \"unknown\" } ] }"
}

func sameBrand(wanted: String, found: String): Bool {
    wanted.trimAscii() == "" || found.trimAscii() == "" || lower(squeezeSpaces(wanted)) == lower(squeezeSpaces(found))
}

public func savedOfferFor(db: Db, chatRowId: Int64, article: String, brand: String): ?VendorOffer {
    let key = normalizeArticle(article)
    if (key == "") {
        return None
    }
    let rows = jsonObjects(db.json("select coalesce(jsonb_agg(to_jsonb(r) order by r.id desc), '[]')::text " +
        "from chat_search_results r where r.chat_id = $1::int", [chatRowId.toString()]))
    for (row in rows) {
        let saved = savedSearchOf(row) ?? continue
        let original = VendorOffer()
        original.name = saved.original.name
        original.brand = saved.original.brand
        original.guid = saved.original.guid
        original.article = saved.original.article
        for (offer in [original].concat(saved.analogs)) {
            if (normalizeArticle(offer.article) == key && sameBrand(brand, offer.brand)) {
                return offer
            }
        }
    }
    None
}

func kitCacheKey(offer: VendorOffer, urls: Array<String>, name: String): String {
    let sorted = ArrayList<String>(urls)
    sorted.sort()
    let identity = String.join([squeezeSpaces(offer.brand), normalizeArticle(offer.article),
        String.join(sorted.toArray(), delimiter: " "), name], delimiter: "|")
    "kit-contents:${sha256(identity)}"
}

func kitPhoto(url: String, fetch: PhotoFetch): ?Part {
    try {
        let reply = fetch(url, photoRequestHeaders(url))
        let mimeType = reply.contentType.split(";")[0].trimAscii().toAsciiLower()
        if (reply.status < 200 || reply.status >= 300 || !PHOTO_CONTENT_TYPES.contains(mimeType) || reply.bytes.isEmpty() ||
            reply.bytes.size > MAX_PHOTO_BYTES) {
            return None
        }
        Inline(mimeType, toBase64String(reply.bytes))
    } catch (_: Exception) {
        None
    }
}

public func checkKitContents(db: Db, offer: VendorOffer, names: Array<String>, genai: GenAI, fetch: PhotoFetch): Array<String> {
    let unknown = names |> map { _: String => KIT_UNKNOWN } |> collectArray
    let urls = offerPictureUrls(offer)
    if (names.isEmpty() || urls.isEmpty()) {
        return unknown
    }
    let cached = names |> map { name: String => readAiCache(db, kitCacheKey(offer, urls, name)).map { hit: JsonObject =>
        jsonText(hit, "status") } ?? "" } |> collectArray
    if (cached |> all { status: String => status != "" }) {
        return cached
    }
    let started = MonoTime.now()
    let photos = urls |> map { url: String => spawn { kitPhoto(url, fetch) } } |> collectArray |>
        filterMap { pending: Future<?Part> => pending.get() } |> collectArray
    if (photos.isEmpty()) {
        return unknown
    }
    let request = GenRequest(kitPrompt(offer, names))
    for ((index, photo) in photos |> enumerate) {
        request.parts.add(Text("Фото ${index + 1}:"))
        request.parts.add(photo)
    }
    request.temperature = 0.0
    request.responseMimeType = "application/json"
    request.deadline = started + KIT_CHECK_TIMEOUT
    let statuses = try {
        let items = jsonObjects(extractJson(genai.generate(request).text).get("items"))
        (1..=names.size) |> map { n: Int64 =>
            let status = (items |> filter { item: JsonObject => jsonScalar(item.get("n")) == n.toString() } |> first).map {
                item: JsonObject => jsonText(item, "status") } ?? ""
            if (KIT_STATUSES.contains(status)) { status } else { KIT_UNKNOWN }
        } |> collectArray
    } catch (e: Exception) {
        println("[KitContents] failed (${e.message})")
        return unknown
    }
    let verdicts = String.join((0..names.size) |> map { i: Int64 => "${clipRunes(names[i], 40)}=${statuses[i]}" } |> collectArray,
        delimiter: ", ")
    let elapsed = (MonoTime.now() - started).toMilliseconds()
    println("[KitContents] ${offer.brand} ${offer.article}: ${verdicts} (${photos.size} photo(s), ${elapsed}ms)")
    for ((index, name) in names |> enumerate where statuses[index] != KIT_UNKNOWN) {
        writeAiCache(db, kitCacheKey(offer, urls, name), jsonObjectOf([("status", JsonString(statuses[index]))]))
    }
    statuses
}

public func rosskoCardPictures(db: Db, offer: VendorOffer): Array<String> {
    let guid = offer.guid.trimAscii().toAsciiUpper()
    if (!guid.startsWith(ROSSKO_GUID_PREFIX) || guid.size == ROSSKO_GUID_PREFIX.size ||
        !(guid.toRuneArray() |> all { r: Rune => r.isAsciiLetter() || r.isAsciiNumber() })) {
        return []
    }
    try {
        let card = rosskoProductCard(db, offer.guid.trimAscii(), deadline: MonoTime.now() + KIT_CARD_TIMEOUT)
        let images = match (card.get("card")) {
            case Some(inner: JsonObject) => match (inner.get("mainPart")) {
                case Some(mainPart: JsonObject) => match (mainPart.get("images")) {
                    case Some(list: JsonArray) => list.getItems()
                    case _ => ArrayList<JsonValue>()
                }
                case _ => ArrayList<JsonValue>()
            }
            case _ => ArrayList<JsonValue>()
        }
        images |> map { image: JsonValue => match (image) {
            case url: JsonString => url.getValue()
            case object: JsonObject => jsonText(object, "url")
            case _ => ""
        } } |> filter { url: String => url.toAsciiLower().startsWith("https://") || url.toAsciiLower().startsWith("http://") } |>
            collectArray
    } catch (_: Exception) {
        []
    }
}

public func markCompanionsInKit(db: Db, chatRowId: Int64, companions: Array<CartCompanion>, genai: GenAI, fetch: PhotoFetch,
    loadPictures!: (VendorOffer) -> Array<String> = { offer: VendorOffer => rosskoCardPictures(db, offer) }): Array<CartCompanion> {
    let groups = HashMap<String, ArrayList<CartCompanion>>()
    let order = ArrayList<String>()
    for (companion in companions) {
        let key = "${normalizeArticle(companion.forArticle)}|${lower(squeezeSpaces(companion.forBrand))}"
        if (!groups.contains(key)) {
            groups[key] = ArrayList<CartCompanion>()
            order.add(key)
        }
        groups[key].add(companion)
    }
    let checks = order |> map { key: String =>
        let group = groups[key]
        spawn {
            if (let Some(offer) <- savedOfferFor(db, chatRowId, group[0].forArticle, group[0].forBrand)) {
                if (offerPictureUrls(offer).isEmpty()) {
                    offer.pictures = ArrayList<String>(loadPictures(offer))
                }
                let statuses = checkKitContents(db, offer, group.toArray() |> map { item: CartCompanion => item.name } |>
                    collectArray, genai, fetch)
                for ((index, companion) in group |> enumerate) {
                    companion.inKit = match (statuses[index]) {
                        case "included" => Some(true)
                        case "missing" => Some(false)
                        case _ => None<Bool>
                    }
                }
            }
        }
    } |> collectArray
    for (check in checks) {
        check.get()
    }
    companions
}
