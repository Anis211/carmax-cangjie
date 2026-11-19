package carmax_server.parts

import std.collection.*
import std.env.*
import std.time.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.storage.*
import carmax_server.util.*

const DEFAULT_BRAND_COUNTRY_BUDGET_MILLIS = 22_000
const MAX_BRANDS_PER_CALL = 10
const BRAND_COUNTRY_CACHE_SECONDS = 30 * 24 * 60 * 60
const MAX_BRAND_REASON = 200
public const OTHER_COUNTRY_LABEL = "Другие"

let BRAND_COUNTRIES = HashMap<String, String>([("555", "jp"), ("asva", "jp"), ("ngn", "jp"), ("denso", "jp"), ("ngk", "jp"),
    ("aisin", "jp"), ("koyo", "jp"), ("ntn", "jp"), ("nachi", "jp"), ("toyota", "jp"), ("nissan", "jp"), ("honda", "jp"),
    ("mazda", "jp"), ("mitsubishi", "jp"), ("subaru", "jp"), ("nissin", "jp"), ("kyb", "jp"), ("sakura", "jp"), ("masuma", "jp"),
    ("ctr", "kr"), ("mobis", "kr"), ("hyundai", "kr"), ("kia", "kr"), ("sat", "kr"), ("bosch", "de"), ("mann", "de"),
    ("mannfilter", "de"), ("sachs", "de"), ("luk", "de"), ("zf", "de"), ("febi", "de"), ("meyle", "de"), ("lemforder", "de"),
    ("swag", "de"), ("ate", "de"), ("continental", "de"), ("hella", "de"), ("mahle", "de"), ("trw", "de"), ("vaico", "de"),
    ("topran", "de"), ("ruville", "de"), ("gates", "us"), ("motorcraft", "us"), ("acdelco", "us"), ("monroe", "us"),
    ("moog", "us"), ("timken", "us"), ("dorman", "us"), ("delphi", "us"), ("valeo", "fr"), ("sasic", "fr"), ("mais", "tr"),
    ("metalcaucho", "es"), ("trialli", "it"), ("sufix", "tw"), ("fenox", "ru"), ("febest", "pl"), ("nty", "pl")])

let COUNTRY_LABELS: Array<(String, String)> = [("jp", "Японские"), ("kr", "Корейские"), ("de", "Немецкие"),
    ("us", "Американские"), ("fr", "Французские"), ("tr", "Турецкие"), ("es", "Испанские"), ("it", "Итальянские"),
    ("tw", "Тайваньские"), ("ru", "Российские"), ("pl", "Польские"), ("cn", "Китайские"), ("in", "Индийские"),
    ("th", "Тайские"), ("vn", "Вьетнамские"), ("id", "Индонезийские"), ("my", "Малайзийские"), ("sg", "Сингапурские"),
    ("cz", "Чешские"), ("sk", "Словацкие"), ("si", "Словенские"), ("hu", "Венгерские"), ("ro", "Румынские"),
    ("bg", "Болгарские"), ("rs", "Сербские"), ("gr", "Греческие"), ("gb", "Британские"), ("nl", "Нидерландские"),
    ("be", "Бельгийские"), ("se", "Шведские"), ("dk", "Датские"), ("no", "Норвежские"), ("fi", "Финские"),
    ("at", "Австрийские"), ("ch", "Швейцарские"), ("pt", "Португальские"), ("ua", "Украинские"), ("by", "Белорусские"),
    ("kz", "Казахстанские"), ("uz", "Узбекские"), ("il", "Израильские"), ("ir", "Иранские"), ("br", "Бразильские"),
    ("mx", "Мексиканские"), ("ca", "Канадские"), ("au", "Австралийские"), ("za", "Южноафриканские")]
let COUNTRY_LABEL_BY_KEY = HashMap<String, String>(COUNTRY_LABELS)

let COUNTRY_ALIASES = HashMap<String, String>([("japan", "jp"), ("япония", "jp"), ("японии", "jp"), ("японская", "jp"),
    ("японский", "jp"), ("southkorea", "kr"), ("korea", "kr"), ("republicofkorea", "kr"), ("южнаякорея", "kr"), ("корея", "kr"),
    ("кореи", "kr"), ("республикакорея", "kr"), ("germany", "de"), ("германия", "de"), ("германии", "de"), ("фрг", "de"),
    ("usa", "us"), ("unitedstates", "us"), ("unitedstatesofamerica", "us"), ("сша", "us"), ("америка", "us"),
    ("соединенныештатыамерики", "us"), ("соединенныештаты", "us"), ("france", "fr"), ("франция", "fr"), ("франции", "fr"),
    ("turkey", "tr"), ("turkiye", "tr"), ("турция", "tr"), ("турции", "tr"), ("spain", "es"), ("испания", "es"),
    ("испании", "es"), ("italy", "it"), ("италия", "it"), ("италии", "it"), ("taiwan", "tw"), ("тайвань", "tw"),
    ("тайваня", "tw"), ("russia", "ru"), ("russianfederation", "ru"), ("россия", "ru"), ("россии", "ru"), ("рф", "ru"),
    ("poland", "pl"), ("польша", "pl"), ("польши", "pl"), ("china", "cn"), ("prc", "cn"), ("китай", "cn"), ("китая", "cn"),
    ("кнр", "cn"), ("india", "in"), ("индия", "in"), ("индии", "in"), ("thailand", "th"), ("таиланд", "th"),
    ("таиланда", "th"), ("тайланд", "th"), ("vietnam", "vn"), ("вьетнам", "vn"), ("вьетнама", "vn"), ("indonesia", "id"),
    ("индонезия", "id"), ("malaysia", "my"), ("малайзия", "my"), ("singapore", "sg"), ("сингапур", "sg"), ("czechia", "cz"),
    ("czechrepublic", "cz"), ("чехия", "cz"), ("чехии", "cz"), ("slovakia", "sk"), ("словакия", "sk"), ("slovenia", "si"),
    ("словения", "si"), ("hungary", "hu"), ("венгрия", "hu"), ("romania", "ro"), ("румыния", "ro"), ("bulgaria", "bg"),
    ("болгария", "bg"), ("serbia", "rs"), ("сербия", "rs"), ("greece", "gr"), ("греция", "gr"), ("uk", "gb"),
    ("unitedkingdom", "gb"), ("greatbritain", "gb"), ("england", "gb"), ("великобритания", "gb"), ("англия", "gb"),
    ("британия", "gb"), ("netherlands", "nl"), ("holland", "nl"), ("нидерланды", "nl"), ("голландия", "nl"),
    ("belgium", "be"), ("бельгия", "be"), ("sweden", "se"), ("швеция", "se"), ("denmark", "dk"), ("дания", "dk"),
    ("norway", "no"), ("норвегия", "no"), ("finland", "fi"), ("финляндия", "fi"), ("austria", "at"), ("австрия", "at"),
    ("switzerland", "ch"), ("швейцария", "ch"), ("portugal", "pt"), ("португалия", "pt"), ("ukraine", "ua"),
    ("украина", "ua"), ("украины", "ua"), ("belarus", "by"), ("беларусь", "by"), ("белоруссия", "by"),
    ("kazakhstan", "kz"), ("казахстан", "kz"), ("казахстана", "kz"), ("uzbekistan", "uz"), ("узбекистан", "uz"),
    ("israel", "il"), ("израиль", "il"), ("iran", "ir"), ("иран", "ir"), ("brazil", "br"), ("бразилия", "br"),
    ("mexico", "mx"), ("мексика", "mx"), ("canada", "ca"), ("канада", "ca"), ("australia", "au"), ("австралия", "au"),
    ("southafrica", "za"), ("юар", "za")])

public class BrandCountry {
    public BrandCountry(public let countryKey: String, public let label: String, public let source: String) {}
}

public func normalizeBrandKey(value: String): String {
    String.join(letterRuns(value.toLower().replace("ё", "е"), digits: true), delimiter: "")
}

public func countryLabelFor(countryKey: String): String {
    COUNTRY_LABEL_BY_KEY.get(countryKey.trimAscii().toAsciiLower()) ?? ""
}

public func resolveCountryKey(value: String): String {
    let key = normalizeBrandKey(value)
    if (COUNTRY_LABEL_BY_KEY.contains(key)) {
        return key
    }
    COUNTRY_ALIASES.get(key) ?? ""
}

public func lookupBrandCountry(brand: String): ?BrandCountry {
    BRAND_COUNTRIES.get(normalizeBrandKey(brand)).map { key: String => BrandCountry(key, countryLabelFor(key), "table") }
}

public func distinctBrands(offers: Iterable<VendorOffer>): Array<String> {
    let seen = HashSet<String>()
    let brands = ArrayList<String>()
    for (offer in offers) {
        let brand = offer.brand.trimAscii()
        let key = normalizeBrandKey(brand)
        if (brand != "" && key != "" && seen.add(key)) {
            brands.add(brand)
        }
    }
    brands.toArray()
}

func brandCountryPrompt(brands: Array<String>): String {
    let list = String.join((0..brands.size) |> map { i: Int64 => "${i + 1}. ${brands[i]}" } |> collectArray, delimiter: "\n")
    "You identify the country of origin of AUTOMOTIVE SPARE PART BRANDS -- the country the brand belongs to, as a parts " +
        "catalogue would state it (where the brand is headquartered / whose brand it is), not the country of one particular " +
        "factory shift.\nBrands:\n${list}\nRules:\n1. Answer about the auto-parts brand of that exact name, not a same-named " +
        "company in another industry.\n2. If you are not certain which country a brand belongs to, return an empty \"country\" " +
        "for it. An empty answer is correct and useful; a guess is told to a real customer as fact and loses their trust.\n" +
        "3. Never omit a brand from the array and never add one -- return exactly ${brands.size} objects, in the order given, " +
        "echoing each brand back verbatim in \"brand\".\n4. \"confidence\" must be exactly \"high\", \"medium\" or \"low\". " +
        "Use \"high\" ONLY when the brand's country is well established and you would state it without hedging.\nReturn " +
        "STRICT JSON only, no markdown and no code fences:\n{\"brands\":[{\"brand\":\"\",\"country\":\"\",\"iso2\":\"\"," +
        "\"confidence\":\"high\",\"reason\":\"\"}]}\n\"country\" is the country in Russian (\"Япония\", \"Китай\", " +
        "\"Германия\"); \"iso2\" is its two-letter code (\"JP\", \"CN\", \"DE\"); \"reason\" is at most 12 words."
}

public func parseBrandCountryReply(text: String, requested: Array<String>): HashMap<String, (String, String)> {
    let resolved = HashMap<String, (String, String)>()
    let payload = try { extractJson(text) } catch (_: Exception) { return resolved }
    let wanted = HashSet<String>(requested |> map { brand: String => normalizeBrandKey(brand) } |> collectArray)
    let rows = jsonObjects(payload.get("brands")).toArray()
    for (row in rows[..min(rows.size, MAX_BRANDS_PER_CALL)]) {
        let key = normalizeBrandKey(jsonText(row, "brand"))
        if (key == "" || !wanted.contains(key) || resolved.contains(key) ||
            jsonText(row, "confidence").trimAscii().toAsciiLower() != "high") {
            continue
        }
        let country = if (resolveCountryKey(jsonText(row, "iso2")) != "") {
            resolveCountryKey(jsonText(row, "iso2"))
        } else {
            resolveCountryKey(jsonText(row, "country"))
        }
        if (country != "") {
            resolved[key] = (country, jsonText(row, "reason").trimAscii())
        }
    }
    resolved
}

func brandCountryCacheKey(key: String): String {
    "brand_country:${key}"
}

public func resolveBrandCountries(db: Db, offers: Iterable<VendorOffer>, client: ?GenAI,
    jev!: (Array<String>) -> HashMap<String, String> = { brands: Array<String> =>
        jevBrandCountries(brands, COUNTRY_LABELS |> map { entry: (String, String) => entry[0] } |> collectArray) }):
    HashMap<String, BrandCountry> {
    let resolved = HashMap<String, BrandCountry>()
    var missing = ArrayList<String>()
    for (brand in distinctBrands(offers)) {
        let key = normalizeBrandKey(brand)
        if (let Some(known) <- lookupBrandCountry(brand)) {
            resolved[key] = known
            continue
        }
        let cached = readAiCache(db, brandCountryCacheKey(key)).map { hit: JsonObject => jsonText(hit, "countryKey") } ?? ""
        if (countryLabelFor(cached) != "") {
            resolved[key] = BrandCountry(cached, countryLabelFor(cached), "cache")
        } else {
            missing.add(brand)
        }
    }
    if (missing.isEmpty()) {
        return resolved
    }
    let fromJev = try { jev(missing.toArray()) } catch (e: Exception) {
        println("[BrandCountry] jev lookup failed (${e.message})")
        HashMap<String, String>()
    }
    let left = ArrayList<String>()
    for (brand in missing) {
        let label = countryLabelFor(fromJev.get(brand) ?? "")
        if (label != "") {
            resolved[normalizeBrandKey(brand)] = BrandCountry(fromJev[brand], label, "jev")
        } else {
            left.add(brand)
        }
    }
    let model = client ?? return resolved
    if (left.isEmpty() || getVariable("BRAND_COUNTRY_LOOKUP") == "0") {
        return resolved
    }
    let batch = left.toArray()[..min(left.size, MAX_BRANDS_PER_CALL)]
    let request = GenRequest(brandCountryPrompt(batch))
    request.temperature = 0.0
    request.googleSearch = true
    request.deadline = MonoTime.now() + millisVariable("BRAND_COUNTRY_BUDGET_MS", DEFAULT_BRAND_COUNTRY_BUDGET_MILLIS)
    request.meta.put("stage", JsonString("brand_country"))
    let reply = try { model.generate(request) } catch (e: Exception) {
        println("[BrandCountry] lookup failed (${e.message}) — ${batch.size} brand(s) stay unresolved")
        return resolved
    }
    let answers = parseBrandCountryReply(reply.text, batch)
    println("[BrandCountry] ${batch.size} brand(s) asked, ${answers.size} accepted (grounded=${reply.grounded})")
    for (brand in batch) {
        let key = normalizeBrandKey(brand)
        let (country, reason) = answers.get(key) ?? continue
        resolved[key] = BrandCountry(country, countryLabelFor(country), "gemini")
        writeAiCache(db, brandCountryCacheKey(key), jsonObjectOf([("brand", JsonString(brand)), ("countryKey", JsonString(country)),
            ("source", JsonString("gemini")), ("reason", JsonString(clipText(reason, MAX_BRAND_REASON)))]),
            ttlVariable: "BRAND_COUNTRY_CACHE_TTL_SECONDS", defaultSeconds: BRAND_COUNTRY_CACHE_SECONDS)
    }
    resolved
}
