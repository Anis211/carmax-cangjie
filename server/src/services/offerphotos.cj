package carmax_server.services

import std.collection.*
import std.convert.*
import std.sync.*
import std.time.*
import stdx.encoding.hex.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.integrations.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

public const PICTURES_TOOL = "find_and_send_pictures"
public const MAX_OFFER_PHOTOS = 3
const MAX_PHOTO_BYTES = 5 * 1024 * 1024
const PHOTO_ID_SECONDS = 30 * 24 * 60 * 60
const MIN_BRAND_CHARS = 2
let PHOTO_FETCH_TIMEOUT = Duration.second * 10
let ANY_TYPE = "*"
let PHOTO_CONTENT_TYPES = ["image/jpeg", "image/jpg", "image/png", "image/webp"]
let BROWSER_USER_AGENT = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0 " +
    "Safari/537.36"

public func picturesTool(): JsonObject {
    JsonValue.fromStr("""
{"type": "function", "function": {"name": "find_and_send_pictures",
 "description": "Show the customer photos of one of the options already found for the part being discussed. The backend resolves which option they mean (from their own words first, then from partData), sends the photos itself, and answers with a count -- it never returns links for you to paste. Use it whenever they ask to see or compare a part; never run a new search for a photo request.",
 "parameters": {"type": "object", "properties": {"partData": {"type": "object", "properties": {
   "partName": {"type": "string", "description": "It is the exact name of the part that you have sent to the user before from scraping website function (it must to be translated to russian language)"},
   "brand": {"type": "string", "description": "It is the brand of the part that user wants to see"}},
  "required": []}},
  "required": ["partData"]}}}
""").asObject()
}

public func offerPictureUrls(offer: VendorOffer, limit!: Int64 = MAX_OFFER_PHOTOS): Array<String> {
    let urls = ArrayList<String>()
    for (raw in offer.pictures) {
        let url = raw.trimAscii()
        let scheme = url.toAsciiLower()
        if ((scheme.startsWith("https://") || scheme.startsWith("http://")) && !urls.contains(url)) {
            urls.add(url)
        }
        if (urls.size >= limit) {
            break
        }
    }
    urls.toArray()
}

func selectionText(value: String): String {
    String.join(letterRuns(lower(value).replace("ё", "е"), digits: true), delimiter: " ")
}

func offerByArticle(text: String, offers: Array<VendorOffer>): ?VendorOffer {
    for (token in text.split(" ", removeEmpty: true) where looksLikeArticle(token)) {
        let wanted = normalizeArticle(token)
        let matches = offers |> filter { offer: VendorOffer => normalizeArticle(offer.article) == wanted } |> collectArray
        if (matches.size == 1) {
            return matches[0]
        }
    }
    None
}

func offersByBrand(text: String, offers: Array<VendorOffer>): Array<VendorOffer> {
    let haystack = " ${selectionText(text)} "
    offers |> filter { offer: VendorOffer =>
        let brand = selectionText(offer.brand)
        brand.size >= MIN_BRAND_CHARS && haystack.contains(" ${brand} ")
    } |> collectArray
}

public class OfferSelection {
    public OfferSelection(public let offer: ?VendorOffer, public let matchedBy: String, public let ambiguous: Bool,
        public let candidates!: Array<VendorOffer> = []) {}
}

public func matchOfferSelection(text: String, offers: Array<VendorOffer>, displayedCount: Int64): OfferSelection {
    if (offers.isEmpty() || text.trimAscii() == "") {
        return OfferSelection(None, "", false)
    }
    if (let Some(offer) <- offerByArticle(text, offers)) {
        return OfferSelection(offer, "article", false)
    }
    let brandHits = offersByBrand(text, offers)
    if (brandHits.size == 1) {
        return OfferSelection(brandHits[0], "brand", false)
    }
    if (let Some(ordinal) <- findOrdinalValue(text, min(offers.size, max(1, displayedCount)))) {
        return OfferSelection(offers[ordinal - 1], "ordinal", false)
    }
    OfferSelection(None, "", !brandHits.isEmpty(), candidates: brandHits)
}

public func resolvePhotoOffer(text: String, partData: JsonObject, offers: Array<VendorOffer>): ?(VendorOffer, String) {
    if (offers.isEmpty()) {
        return None
    }
    let spoken = matchOfferSelection(text, offers, offers.size)
    if (let Some(offer) <- spoken.offer) {
        return (offer, "customer_${spoken.matchedBy}")
    }
    let wantedBrand = selectionText(jsonText(partData, "brand"))
    let wantedName = selectionText(jsonText(partData, "partName"))
    if (wantedBrand != "" && wantedName != "") {
        if (let Some(exact) <- (offers |> filter { offer: VendorOffer => selectionText(offer.brand) == wantedBrand &&
            selectionText(offer.name) == wantedName } |> first)) {
            return (exact, "model_exact")
        }
    }
    if (wantedBrand != "") {
        let sameBrand = offers |> filter { offer: VendorOffer => selectionText(offer.brand) == wantedBrand } |> collectArray
        if (sameBrand.size == 1) {
            return (sameBrand[0], "model_brand")
        }
    }
    if (offers.size == 1) { (offers[0], "only_offer") } else { None }
}

public func offersInPlay(db: Db, chatRowId: Int64, loyaltyPercent: Float64): Array<VendorOffer> {
    let rows = jsonObjects(db.json("with latest as (select original_article from chat_search_results where chat_id = $1::int " +
        "order by id desc limit 1), boundary as (select coalesce(max(r.id), 0) as id from chat_search_results r, latest " +
        "where r.chat_id = $1::int and r.original_article is distinct from latest.original_article) " +
        "select coalesce(jsonb_agg(to_jsonb(r) order by r.id), '[]')::text from chat_search_results r, latest, boundary " +
        "where r.chat_id = $1::int and r.id > boundary.id and r.original_article is not distinct from latest.original_article",
        [chatRowId.toString()]))
    let seen = HashSet<String>()
    let offers = ArrayList<VendorOffer>()
    for (row in rows) {
        let saved = savedSearchOf(row) ?? continue
        for (offer in buildClientOfferView(saved.analogs, loyaltyPercent).offers) {
            let key = if (offer.article != "") { "a:${offer.article.toAsciiLower()}" } else {
                "n:${lower(offer.brand)}|${lower(offer.name)}"
            }
            if (seen.add(key)) {
                offers.add(offer)
            }
        }
    }
    offers.toArray()
}

func refererFor(url: String): Array<(String, String)> {
    let rest = url[(url.indexOf("://") ?? return [])+3..]
    let host = rest[..min(rest.indexOf("/") ?? rest.size, rest.indexOf(":") ?? rest.size)]
    let labels = host.split(".", removeEmpty: true)
    if (labels.size < 2) {
        return []
    }
    [("Referer", "https://${labels[labels.size - 2]}.${labels[labels.size - 1]}/")]
}

func photoRequestHeaders(url: String): Array<(String, String)> {
    refererFor(url).concat([("User-Agent", BROWSER_USER_AGENT),
        ("Accept", "image/avif,image/webp,image/${ANY_TYPE},${ANY_TYPE}/${ANY_TYPE};q=0.8")])
}

public func fetchOfferPhoto(url: String, headers: Array<(String, String)>): WebBytes {
    getBytes(url, headers, MAX_PHOTO_BYTES, PHOTO_FETCH_TIMEOUT)
}

public class OfferPhotos {
    public OfferPhotos(let db: Db, let baseUrl: String, let fetch!: (String, Array<(String, String)>) -> WebBytes = fetchOfferPhoto) {}

    public func materialize(offer: VendorOffer, limit!: Int64 = MAX_OFFER_PHOTOS): Array<String> {
        let pending = offerPictureUrls(offer, limit: limit) |> map { url: String => spawn { storeOne(url) } } |> collectArray
        pending |> filterMap { photo: Future<?String> => photo.get() } |> collectArray
    }

    func storeOne(sourceUrl: String): ?String {
        let key = "offer_photo:${sha256(sourceUrl)}"
        if (let Some(hit) <- readAiCache(db, key)) {
            if (let Some(id) <- Int64.tryParse(jsonScalar(hit.get("id"))) && id > 0) {
                return "${baseUrl}/api/images/${id}"
            }
        }
        let reply = try {
            fetch(sourceUrl, photoRequestHeaders(sourceUrl))
        } catch (e: Exception) {
            println("[Pictures] fetch failed (${e.message})")
            return None
        }
        let contentType = reply.contentType.split(";")[0].trimAscii().toAsciiLower()
        if (reply.status < 200 || reply.status >= 300 || !PHOTO_CONTENT_TYPES.contains(contentType) || reply.bytes.isEmpty() ||
            reply.bytes.size > MAX_PHOTO_BYTES) {
            return None
        }
        let extension = match (contentType) {
            case "image/png" => "png"
            case "image/webp" => "webp"
            case _ => "jpg"
        }
        let id = db.query("insert into images (data, content_type, filename) values (decode($1, 'hex'), $2, $3) returning id::text",
            [toHexString(reply.bytes), contentType, "analog_${DateTime.now().toUnixTimeStamp().toMilliseconds()}.${extension}"])[0] ??
            return None
        writeAiCache(db, key, jsonObjectOf([("id", JsonString(id))]), ttlVariable: "OFFER_PHOTO_TTL_SECONDS",
            defaultSeconds: PHOTO_ID_SECONDS)
        "${baseUrl}/api/images/${id}"
    }
}

public func pictureToolResult(db: Db, chatRowId: ?Int64, text: String, partData: JsonObject, loyaltyPercent: Float64,
    photos: OfferPhotos): (JsonObject, Array<String>) {
    try {
        let offers = chatRowId.map { row: Int64 => offersInPlay(db, row, loyaltyPercent) } ?? []
        let (offer, matchedBy) = match (resolvePhotoOffer(text, partData, offers)) {
            case Some(found) => found
            case None =>
                return (jsonOf([("status", JsonString(if (offers.isEmpty()) { "no_search" } else { "ambiguous" })),
                    ("message", JsonString(if (offers.isEmpty()) {
                        "No saved offers to show photos of. Search for the part first."
                    } else {
                        "Could not tell which of the shown options they mean. Ask which one (in Russian), by its number in the " +
                            "list or its brand. Do NOT search again."
                    }))]), Array<String>())
        }
        let urls = photos.materialize(offer)
        println("[Pictures] matchedBy=${matchedBy} photos=${urls.size} offersInPlay=${offers.size}")
        if (urls.isEmpty()) {
            return (jsonOf([("status", JsonString("no_photos")), ("message", JsonString("This option has no usable photos. Say " +
                "so plainly (in Russian) and offer to order it anyway or to show the other options already found. Do NOT " +
                "search again."))]), Array<String>())
        }
        (jsonOf([("status", JsonString("success")), ("photoCount", JsonInt(urls.size)), ("message", JsonString(
            "${urls.size} photo(s) of the selected part were sent to the customer already. Do NOT write any image links or URLs " +
            "in your reply. Ask (in Russian) whether they want to order THIS option or look at the other options that were " +
            "already found for this part -- both are saved, so never run the search again."))]), urls)
    } catch (e: Exception) {
        println("[Pictures] request failed (${e.message})")
        (jsonOf([("status", JsonString("error")), ("message", JsonString("Photos could not be fetched. Tell the customer (in " +
            "Russian) and offer to order from the options already found. Do NOT search again."))]), [])
    }
}
