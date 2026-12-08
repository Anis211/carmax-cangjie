package carmax_server.parts

import std.collection.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.util.*

public const CONFIDENT_REJECT_PERCENT = 40
const MIN_BRAND_STEM = 2
const MIN_VARIANT_STEM = 5
const MAX_VARIANT_SUFFIX = 3
let BRAND_NOISE_WORDS = HashSet<String>(["FILTER", "FILTERS", "GMBH", "AG", "GROUP", "AUTOMOTIVE", "PARTS", "CORP", "CORPORATION",
    "CO", "LTD", "INC", "SPA", "SA"])
let BRAND_ALIASES = HashMap<String, String>([("LEMFOERDER", "LEMFORDER"), ("ZFLEMFORDER", "LEMFORDER"), ("FEBIBILSTEIN", "FEBI"),
    ("ZFSACHS", "SACHS"), ("KAYABA", "KYB"), ("HYUNDAIKIA", "HYUNDAIKIA"), ("KIAHYUNDAI", "HYUNDAIKIA"), ("MOBIS", "HYUNDAIKIA"),
    ("HYUNDAIMOBIS", "HYUNDAIKIA"), ("HYUNDAI", "HYUNDAIKIA"), ("KIA", "HYUNDAIKIA")])
let CATALOG_TIERS = HashSet<String>(["rossko", "carreta", "exist", "cross_list", "carreta_reverse", "exist_reverse",
    "cross_list_reverse"])
let INDEPENDENT_TIERS = HashSet<String>(["carreta", "exist", "carreta_reverse", "exist_reverse", "cross_list_reverse"])
let DIACRITIC_FOLDS = [("ÀÁÂÃÄÅĀĂĄ", "A"), ("ÇĆČ", "C"), ("ĎĐ", "D"), ("ÈÉÊËĒĖĘĚ", "E"), ("ÌÍÎÏĪĮ", "I"), ("ŁĹĽ", "L"),
    ("ÑŃŇ", "N"), ("ÒÓÔÕÖŌŐ", "O"), ("ŔŘ", "R"), ("ŚŠŞ", "S"), ("ŤŢ", "T"), ("ÙÚÛÜŪŮŰŲ", "U"), ("ÝŸ", "Y"), ("ŹŻŽ", "Z")]

func foldRune(rune: Rune): String {
    match (rune) {
        case r'ß' | r'ẞ' => "SS"
        case r'Æ' => "AE"
        case r'Ø' => "O"
        case _ => (DIACRITIC_FOLDS |> filter { fold: (String, String) => fold[0].contains(String(rune)) } |> first)
            .map { fold: (String, String) => fold[1] } ?? String(rune)
    }
}

func foldDiacritics(value: String): String {
    let folded = StringBuilder()
    for (rune in value.toUpper().toRuneArray()) {
        folded.append(foldRune(rune))
    }
    folded.toString()
}

public func normalizeBrand(raw: String): String {
    let words = ArrayList<String>(letterRuns(foldDiacritics(raw), digits: true))
    while (words.size > 1 && BRAND_NOISE_WORDS.contains(normalizeArticle(words[words.size - 1])) &&
        normalizeArticle(String.join(words.toArray()[..words.size - 1], delimiter: "")).size >= MIN_BRAND_STEM) {
        words.remove(at: words.size - 1)
    }
    let compact = normalizeArticle(String.join(words.toArray(), delimiter: " "))
    BRAND_ALIASES.get(compact) ?? compact
}

public func sameBrand(left: String, right: String): Bool {
    let key = normalizeBrand(left)
    key != "" && key == normalizeBrand(right)
}

public func isArticleVariant(left: String, right: String): Bool {
    let a = normalizeArticle(left)
    let b = normalizeArticle(right)
    if (a == "" || b == "" || a == b) {
        return false
    }
    let (short, long) = if (a.size <= b.size) { (a, b) } else { (b, a) }
    if (short.size < MIN_VARIANT_STEM || !long.startsWith(short)) {
        return false
    }
    let suffix = long[short.size..]
    suffix.size <= MAX_VARIANT_SUFFIX && (suffix.toRuneArray() |> all { rune: Rune => rune.isAsciiUpperCase() })
}

public func isCatalogTier(tier: String): Bool {
    CATALOG_TIERS.contains(tier)
}

func offerTiers(offer: VendorOffer): Array<String> {
    let compatibility = offer.compatibility as JsonObject ?? return []
    if (jsonText(compatibility, "status") != "verified") {
        return []
    }
    let tiers = stringsFrom(compatibility.get("confirmedBy"))
    let tier = jsonText(compatibility, "tier")
    if (tier != "") {
        tiers.add(tier)
    }
    tiers.toArray()
}

public func isCatalogConfirmedOffer(offer: VendorOffer): Bool {
    offerTiers(offer) |> any { tier: String => CATALOG_TIERS.contains(tier) }
}

public func isIndependentlyConfirmedOffer(offer: VendorOffer): Bool {
    offerTiers(offer) |> any { tier: String => INDEPENDENT_TIERS.contains(tier) }
}
