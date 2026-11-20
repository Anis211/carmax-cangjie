package carmax_server.services

import std.collection.*
import std.convert.*
import std.regex.*
import std.sort.*
import std.time.*
import stdx.crypto.crypto.*
import stdx.encoding.hex.*
import stdx.encoding.json.*
import carmax_server.ai.*
import carmax_server.http.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

const MAX_CITY_TOKENS = 3
const MIN_CITY_RUNES = 3
const OFFER_NAV_ID_BYTES: Int32 = 5
const OFFER_NAV_SECONDS = 7 * 24 * 60 * 60
const MAX_NAV_LABEL_TEXT = 40
const MAX_ORDINAL_VALUE = 99
let CLIENT_LOCATIONS = ["astana", "астана"]
let FRESH_SECTION_TITLE = "Новые варианты с других складов"
let PREVIOUS_SECTION_TITLE = "Показывали ранее"
let NO_SAVED_OFFERS = "По этой детали у меня пока нет сохранённых вариантов.\n\nНапишите название детали, и я поищу заново."
let OFFER_NAV_TAG = Regex("\\[SYSTEM_META:\\s*offer_nav=\"[^\"]*\"\\]")
let BACK_REPLY = Regex("^(?:назад|\u{2B05}(?:\u{FE0F})?\\s*назад|back)$")
let NEXT_REPLY = Regex("^(?:ещ(?:е|ё)|дальше|следующ)")
let ORDINAL_SUFFIXES = ["", "й", "я", "е", "го", "му", "ой", "ый", "ая", "ое"]
let QUANTITY_MARKERS = Regex("\\d\\s*(?:шт|штук|pcs|pieces|ед\\.)|(?:^|\\s)(?:x|×|х)\\s*\\d")

let OPTION_NOUN = "(?:вариант|аналог|предложени|поставщик|склад|позици|опци|нұсқа|option|variant|supplier)${LETTER}*"
let WEAK_TOKEN = "(?:ещ(?:е|ё)|больше|остальн${LETTER}*|друг${LETTER}*|тағы)"
let POLITE_TAIL = "(?:(?:\\s|,)+(?:пожалуйста|плиз|please))?(?:\\s|,|\\.|!|\\?)*"
let WORD_START = "(?:^|\\s|,|\\.|!|\\?|;|:|«|\\(|\")"
let EXPANSION_PHRASE = Regex("show (?:me )?more|more options|other (?:options|suppliers|sources|variants)|not satisfied|" +
    "doesn'?t (?:fit|work)|next (?:page|batch|options?)|друг(?:ие|ой|ую|их|ое)\\s+(?:вариант|аналог|предложени|поставщик|" +
    "склад|позици)|не (?:устраивает|подходит|подходят)|басқа (?:нұсқалар|жеткізушілер)|ұнамады|сәйкес келмейді")
let EXPANSION_ALONE = Regex("^(?:\\s|,|\\.|!|\\?)*(?:ещ(?:е|ё)|больше|дальше|далее|продолжить|остальные|остальное|тағы|more|next)" +
    "${POLITE_TAIL}$")
let EXPANSION_AFTER_VERB = Regex("(?:покаж(?:и|ите|ешь|ете)|показать|показыва(?:й|йте)|скин(?:ь|ьте)|да(?:й|йте|вай|вайте)|" +
    "выведи(?:те)?|есть|көрсет(?:іңіз)?|show|give)\\s+(?:me\\s+)?(?:${WEAK_TOKEN}|more|others?)(?:\\s+${OPTION_NOUN})?" +
    "${POLITE_TAIL}$")
let EXPANSION_WITH_NOUN = Regex("${WORD_START}(?:${WEAK_TOKEN}|more|other)\\s+${OPTION_NOUN}")
let EXPANSION_TRAILING_VERB = Regex("${WORD_START}(?:друг${LETTER}*|остальн${LETTER}*|ещ(?:е|ё)|тағы|басқа)\\s+" +
    "(?:${OPTION_NOUN}\\s+)?(?:есть|остались|будут|бар|көрсет${LETTER}*|бер${LETTER}*)${POLITE_TAIL}$")

let CITY_SPELLINGS = HashMap<String, String>([("астана", "Астана"), ("нурсултан", "Астана"), ("астаны", "Астана"),
    ("astana", "Астана"), ("nursultan", "Астана"), ("алматы", "Алматы"), ("алмаата", "Алматы"), ("almaty", "Алматы"),
    ("almaata", "Алматы"), ("шымкент", "Шымкент"), ("chimkent", "Шымкент"), ("shymkent", "Шымкент"),
    ("караганда", "Караганда"), ("karaganda", "Караганда"), ("qaragandy", "Караганда"), ("актобе", "Актобе"),
    ("aktobe", "Актобе"), ("тараз", "Тараз"), ("taraz", "Тараз"), ("павлодар", "Павлодар"), ("pavlodar", "Павлодар"),
    ("усткаменогорск", "Усть-Каменогорск"), ("оскемен", "Усть-Каменогорск"), ("семей", "Семей"), ("атырау", "Атырау"),
    ("atyrau", "Атырау"), ("костанай", "Костанай"), ("kostanay", "Костанай"), ("кызылорда", "Кызылорда"),
    ("уральск", "Уральск"), ("oral", "Уральск"), ("петропавловск", "Петропавловск"), ("актау", "Актау"), ("aktau", "Актау"),
    ("темиртау", "Темиртау"), ("туркестан", "Туркестан"), ("кокшетау", "Кокшетау"), ("талдыкорган", "Талдыкорган"),
    ("экибастуз", "Экибастуз"), ("рудный", "Рудный"), ("жезказган", "Жезказган"), ("кентау", "Кентау"),
    ("каскелен", "Каскелен"), ("москва", "Москва"), ("moscow", "Москва"), ("московская", "Москва"),
    ("санктпетербург", "Санкт-Петербург"), ("петербург", "Санкт-Петербург"), ("спб", "Санкт-Петербург"),
    ("новосибирск", "Новосибирск"), ("novosibirsk", "Новосибирск"), ("екатеринбург", "Екатеринбург"),
    ("ekaterinburg", "Екатеринбург"), ("казань", "Казань"), ("kazan", "Казань"), ("нижнийновгород", "Нижний Новгород"),
    ("челябинск", "Челябинск"), ("самара", "Самара"), ("омск", "Омск"), ("ростовнадону", "Ростов-на-Дону"),
    ("ростов", "Ростов-на-Дону"), ("уфа", "Уфа"), ("красноярск", "Красноярск"), ("воронеж", "Воронеж"), ("пермь", "Пермь"),
    ("волгоград", "Волгоград"), ("краснодар", "Краснодар"), ("тюмень", "Тюмень"), ("барнаул", "Барнаул"),
    ("иркутск", "Иркутск"), ("хабаровск", "Хабаровск"), ("владивосток", "Владивосток"), ("новокузнецк", "Новокузнецк"),
    ("кемерово", "Кемерово"), ("томск", "Томск"), ("оренбург", "Оренбург"), ("саратов", "Саратов"), ("тольятти", "Тольятти"),
    ("ижевск", "Ижевск"), ("ульяновск", "Ульяновск"), ("курган", "Курган"), ("магнитогорск", "Магнитогорск"),
    ("сургут", "Сургут"), ("уланудэ", "Улан-Удэ"), ("чита", "Чита"), ("благовещенск", "Благовещенск"), ("бишкек", "Бишкек"),
    ("ташкент", "Ташкент")])
let NON_CITY_WORDS = HashSet<String>(["пр", "просп", "проспект", "ул", "улица", "мкр", "микрорайон", "шоссе", "ш", "д", "дом",
    "стр", "строение", "корп", "корпус", "офис", "оф", "проезд", "переулок", "пер", "бульвар", "бул", "тракт", "квартал", "склад",
    "склады", "warehouse", "sklad", "магазин", "филиал", "терминал", "база", "точка", "пункт", "выдачи", "самовывоз", "доставка",
    "тд", "тц", "ооо", "тоо", "ип", "ао", "зао", "пао", "llc", "ltd", "street", "st", "avenue", "ave", "road", "rd", "block",
    "office", "центр", "сервис", "автозапчасти", "запчасти", "наличие", "остаток"])

public func isVendorExpansionIntent(text: String): Bool {
    let value = lower(text)
    if (value.trimAscii() == "") {
        return false
    }
    [EXPANSION_PHRASE, EXPANSION_ALONE, EXPANSION_AFTER_VERB, EXPANSION_WITH_NOUN, EXPANSION_TRAILING_VERB] |>
        any { pattern: Regex => pattern.find(value).isSome() }
}

public func findOrdinalValue(text: String, displayedCount: Int64): ?Int64 {
    let tokens = letterRuns(lower(text).replace("ё", "е"), digits: true)
    for (i in 0..ORDINAL_STEMS.size) {
        if (tokens |> any { token: String => token.startsWith(ORDINAL_STEMS[i]) }) {
            let value = i % (ORDINAL_STEMS.size / 2) + 1
            return if (value <= displayedCount) { value } else { None }
        }
    }
    if (QUANTITY_MARKERS.find(lower(text)).isSome()) {
        return None
    }
    for (token in tokens) {
        let runes = token.toRuneArray()
        var digits = 0
        while (digits < runes.size && runes[digits].isAsciiNumber()) {
            digits++
        }
        if (digits == 0 || digits > MAX_ORDINAL_DIGITS || !ORDINAL_SUFFIXES.contains(String(runes[digits..]))) {
            continue
        }
        let value = Int64.parse(String(runes[..digits]))
        if (value >= 1 && value <= displayedCount) {
            return value
        }
    }
    None
}

func placeTokens(value: String): Array<String> {
    letterRuns(lower(value).replace("ё", "е"), digits: true)
}

public func cityFromPlace(place: String): String {
    let tokens = placeTokens(place)
    for (size in MAX_CITY_TOKENS..=1 : -1) {
        for (start in 0..=(tokens.size - size)) {
            if (let Some(city) <- CITY_SPELLINGS.get(String.join(tokens[start..start + size], delimiter: ""))) {
                return city
            }
        }
    }
    for (raw in letterRuns(place, digits: true)) {
        let token = lower(raw).replace("ё", "е")
        if (token.toRuneArray() |> any { r: Rune => r.isAsciiNumber() }) {
            return ""
        }
        if (NON_CITY_WORDS.contains(token)) {
            return ""
        }
        if (token.toRuneArray().size >= MIN_CITY_RUNES) {
            return raw
        }
    }
    ""
}

public func cityFromStock(stock: Stock): String {
    for (place in [stock.city, stock.place, stock.location]) {
        let city = cityFromPlace(place)
        if (city != "") {
            return city
        }
    }
    ""
}

public class ClientOfferView {
    public ClientOfferView(public let offers: Array<VendorOffer>, public let locationMatched: Bool, public let preferredCount: Int64) {}
}

func clientStock(stock: Stock, loyaltyPercent: Float64): Stock {
    let priced = Stock()
    priced.place = stock.place
    priced.city = stock.city
    priced.location = stock.location
    priced.currency = stock.currency
    priced.availability = stock.availability
    priced.inventory = stock.inventory
    priced.deliveryStart = stock.deliveryStart
    priced.deliveryEnd = stock.deliveryEnd
    let cost = numeric(stock.partPrice)
    if (!isPriceable(cost)) {
        priced.partPrice = stock.partPrice
        return priced
    }
    let retail = applyRetailMargin(cost)
    let charged = discountedPrice(retail, loyaltyPercent)
    priced.partPrice = JsonFloat(charged)
    priced.vendorPartPrice = cost
    priced.listPartPrice = if (charged == retail) { None } else { retail }
    priced
}

func stockInClientCity(stock: Stock): Bool {
    let placeText = lower("${stock.place} ${stock.city} ${stock.location}")
    CLIENT_LOCATIONS |> any { location: String => placeText.contains(location) }
}

public func buildClientOfferView(offers: Iterable<VendorOffer>, loyaltyPercent: Float64): ClientOfferView {
    let matching = ArrayList<VendorOffer>()
    let elsewhere = ArrayList<VendorOffer>()
    let all = ArrayList<VendorOffer>()
    for (offer in offers) {
        let local = offer.stocks.toArray() |> filter { stock: Stock => stockInClientCity(stock) } |> collectArray
        let priced = copyOffer(offer)
        priced.stocks = ArrayList<Stock>(offer.stocks.toArray() |> map { s: Stock => clientStock(s, loyaltyPercent) } |> collectArray)
        all.add(priced)
        if (local.isEmpty()) {
            elsewhere.add(priced)
        } else {
            let narrowed = copyOffer(offer)
            narrowed.stocks = ArrayList<Stock>(local |> map { s: Stock => clientStock(s, loyaltyPercent) } |> collectArray)
            matching.add(narrowed)
        }
    }
    if (matching.isEmpty()) {
        return ClientOfferView(all.toArray(), false, 0)
    }
    let ordered = ArrayList<VendorOffer>(matching)
    ordered.add(all: elsewhere)
    ClientOfferView(ordered.toArray(), true, matching.size)
}

public func clientPageEnd(start: Int64, pageSize: Int64, total: Int64, preferredCount: Int64): Int64 {
    let limit = if (start < preferredCount) { preferredCount } else { total }
    max(start, min(start + pageSize, limit))
}

public class CountryGroup {
    public CountryGroup(public let key: String, public let label: String, public let offers: ArrayList<VendorOffer>) {}
}

func firstPrice(offer: VendorOffer): Float64 {
    offer.stocks.toArray() |> first |> { stock: ?Stock => stock.map { s: Stock => numeric(s.partPrice) } ?? Float64.NaN }
}

func minPrice(offers: ArrayList<VendorOffer>): Float64 {
    var lowest = Float64.Inf
    for (offer in offers) {
        let price = firstPrice(offer)
        if (!price.isNaN() && price < lowest) {
            lowest = price
        }
    }
    lowest
}

public func groupOffersByCountry(offers: Array<VendorOffer>, resolved: HashMap<String, BrandCountry>): Array<CountryGroup> {
    let groups = HashMap<String, CountryGroup>()
    let order = ArrayList<String>()
    for (offer in offers) {
        let brand = offer.brand.trimAscii()
        let country = match (lookupBrandCountry(brand)) {
            case Some(known) => Some(known)
            case None => resolved.get(normalizeBrandKey(brand))
        }
        let (key, label) = match (country) {
            case Some(found) where found.label != "" => (found.countryKey, found.label)
            case _ => ("other", OTHER_COUNTRY_LABEL)
        }
        if (!groups.contains(key)) {
            groups[key] = CountryGroup(key, label, ArrayList<VendorOffer>())
            order.add(key)
        }
        groups[key].offers.add(offer)
    }
    let sorted = order.toArray() |> map { key: String => groups[key] } |> collectArray
    sort(sorted, by: { a: CountryGroup, b: CountryGroup =>
        if (a.offers.size != b.offers.size) {
            b.offers.size.compare(a.offers.size)
        } else if (minPrice(a.offers) != minPrice(b.offers)) {
            minPrice(a.offers).compare(minPrice(b.offers))
        } else {
            a.label.compare(b.label)
        }
    }, stable: true)
    sorted
}

func countPhrase(count: Int64): String {
    "${count} ${ruPlural(count, "вариант", "варианта", "вариантов")}"
}

func moneyText(price: Float64, discountPercent: Float64): String {
    if (normalizeDiscountPercent(discountPercent) > 0.0) {
        formatReferencePricePair(price, percent: discountPercent)
    } else {
        "${formatDiscountMoney(price)} ₸"
    }
}

func moneyLine(offers: Array<VendorOffer>, discountPercent: Float64): ?String {
    let prices = offers |> map { offer: VendorOffer => firstPrice(offer) } |> filter { p: Float64 => !p.isNaN() && p > 0.0 } |>
        collectArray
    if (prices.isEmpty()) {
        return None
    }
    let low = prices |> fold(Float64.Inf) { lowest: Float64, p: Float64 => min(lowest, p) }
    let high = prices |> fold(0.0) { highest: Float64, p: Float64 => max(highest, p) }
    if (normalizeDiscountPercent(discountPercent) == 0.0) {
        return if (low == high) { "💰 ${formatDiscountMoney(low)} ₸" } else {
            "💰 ${formatDiscountMoney(low)} – ${formatDiscountMoney(high)} ₸"
        }
    }
    if (low == high) { "💰 ${moneyText(low, discountPercent)}" } else {
        "💰 ${moneyText(low, discountPercent)} – ${moneyText(high, discountPercent)}"
    }
}

func locationLine(offers: Array<VendorOffer>, now: DateTime): ?String {
    let withStart = offers |> filter { offer: VendorOffer => (offer.stocks.toArray() |> first).map { s: Stock => s.deliveryStart != "" } ?? false } |>
        collectArray
    let source = if (withStart.isEmpty()) {
        offers |> filter { offer: VendorOffer => (offer.stocks.toArray() |> first).map { s: Stock => cityFromStock(s) != "" } ?? false } |>
            first
    } else {
        var earliest = withStart[0]
        for (candidate in withStart) {
            if (timestamp(candidate.stocks[0].deliveryStart) < timestamp(earliest.stocks[0].deliveryStart)) {
                earliest = candidate
            }
        }
        Some(earliest)
    }
    let stock = source.flatMap { offer: VendorOffer => offer.stocks.toArray() |> first } ?? return None
    let city = cityFromStock(stock)
    let when = if (stock.deliveryStart == "") { None<String> } else { describeAvailability(stock.deliveryStart, now: now) }
    match ((city, when)) {
        case ("", Some(text)) => "📍 Наличие: ${text}"
        case ("", None) => None
        case (_, Some(text)) => "📍 Наличие: ${city} — ${text}"
        case (_, None) => "📍 Наличие: ${city}"
    }
}

func offerBlock(offer: VendorOffer, position: Int64, discountPercent: Float64, now: DateTime): String {
    let lines = ArrayList<String>(["${position}) ${offer.name}${if (offer.isOriginal) { " — оригинал" } else { "" }}"])
    if (let Some(line) <- moneyLine([offer], discountPercent)) {
        lines.add(" ${line}")
    }
    if (let Some(line) <- locationLine([offer], now)) {
        lines.add(" ${line}")
    }
    String.join(lines.toArray(), delimiter: "\n")
}

public func splitOfferSections(offers: Array<VendorOffer>): Array<(String, Array<VendorOffer>)> {
    let runs = ArrayList<(String, ArrayList<VendorOffer>)>()
    for (offer in offers) {
        let title = if (offer.previouslyShown) { PREVIOUS_SECTION_TITLE } else { FRESH_SECTION_TITLE }
        if (runs.isEmpty() || runs[runs.size - 1][0] != title) {
            runs.add((title, ArrayList<VendorOffer>()))
        }
        runs[runs.size - 1][1].add(offer)
    }
    if (runs.size < 2) {
        return []
    }
    runs.toArray() |> map { run: (String, ArrayList<VendorOffer>) => (run[0], run[1].toArray()) } |> collectArray
}

public func isSectionedOfferList(offers: Array<VendorOffer>): Bool {
    splitOfferSections(offers).size >= 2
}

public func formatCountryGroupExpansion(group: CountryGroup, discountPercent: Float64, now!: DateTime = DateTime.now()): String {
    let offers = group.offers.toArray()
    let blocks = (0..offers.size) |> map { i: Int64 => offerBlock(offers[i], i + 1, discountPercent, now) } |> collectArray
    let body = String.join(blocks, delimiter: "\n\n")
    if (group.key == "other" || group.label == OTHER_COUNTRY_LABEL) {
        body
    } else {
        "${group.label} — ${countPhrase(offers.size)}\n\n${body}"
    }
}

public func formatCountryGroupSummary(offers: Array<VendorOffer>, resolved: HashMap<String, BrandCountry>, discountPercent: Float64,
    now!: DateTime = DateTime.now()): String {
    if (offers.isEmpty()) {
        return ""
    }
    let sections = splitOfferSections(offers)
    if (sections.size >= 2) {
        var position = 0
        let parts = ArrayList<String>()
        for ((title, sectionOffers) in sections) {
            parts.add(title)
            for (offer in sectionOffers) {
                position++
                parts.add(offerBlock(offer, position, discountPercent, now))
            }
        }
        return String.join(parts.toArray(), delimiter: "\n\n")
    }
    let groups = groupOffersByCountry(offers, resolved)
    if (groups.size == 1) {
        return formatCountryGroupExpansion(groups[0], discountPercent, now: now)
    }
    let blocks = (0..groups.size) |> map { i: Int64 =>
        let group = groups[i]
        let lines = ArrayList<String>(["${i + 1}) ${group.label} — ${countPhrase(group.offers.size)}" +
            (if (group.offers |> any { offer: VendorOffer => offer.isOriginal }) { " (есть оригинал)" } else { "" })])
        if (let Some(line) <- moneyLine(group.offers.toArray(), discountPercent)) {
            lines.add(" ${line}")
        }
        if (let Some(line) <- locationLine(group.offers.toArray(), now)) {
            lines.add(" ${line}")
        }
        String.join(lines.toArray(), delimiter: "\n")
    } |> collectArray
    String.join(blocks, delimiter: "\n\n")
}

public class OfferListNotes {
    public var offers: Array<VendorOffer> = []
    public var remainingCount = 0
    public var moreSourcesAvailable = false
    public var locationMatched = true
    public var elsewherePage = false
    public var remainingElsewhere = false
    public var compatibilityStatus = ""
    public var expansionFoundNothing = false
    public var expansionUnavailable = false
}

public func formatOfferListNotes(notes: OfferListNotes): String {
    let lines = ArrayList<String>()
    if (!notes.locationMatched) {
        lines.add("В Астане подходящих предложений не нашлось — показанные варианты в наличии в других городах.")
    } else if (notes.elsewherePage) {
        lines.add("Эти варианты — в наличии на складах в других городах, с доставкой в Астану.")
    }
    if (notes.offers |> any { offer: VendorOffer => offer.cached }) {
        lines.add("Часть предложений — это недавно сохранённый снимок наличия, а не подтверждённый остаток на складе прямо сейчас.")
    }
    if (notes.offers |> any { offer: VendorOffer => offer.isOriginal }) {
        lines.add("Позиция с пометкой «есть оригинал» — это оригинальная деталь от производителя автомобиля, остальные — аналоги.")
    }
    if (notes.compatibilityStatus == "original_only") {
        lines.add("Аналоги, не прошедшие проверку совместимости с этим автомобилем, скрыты — показаны только оригинальные предложения.")
    }
    if (notes.expansionFoundNothing) {
        lines.add("Проверил другие склады — новых аналогов для этой детали там нет.")
    } else if (notes.expansionUnavailable) {
        lines.add("Сейчас не получилось проверить другие склады — можно выбрать из уже найденных вариантов.")
    }
    if (notes.moreSourcesAvailable) {
        lines.add("Могу проверить наличие на других складах по запросу.")
    } else if (notes.remainingCount > 0) {
        let count = countPhrase(notes.remainingCount)
        lines.add(if (notes.remainingElsewhere) {
            "Есть ещё ${count} на складах в других городах, с доставкой. Напишите «покажи ещё», чтобы увидеть их."
        } else {
            "Есть ещё ${count}. Напишите «покажи ещё», чтобы увидеть остальные."
        })
    } else {
        lines.add("Это все доступные варианты.")
    }
    String.join(lines.toArray(), delimiter: "\n")
}

public func assembleOfferReply(parts: Array<String>): String {
    String.join(parts |> map { part: String => part.trimAscii() } |> filter { part: String => part != "" } |> collectArray,
        delimiter: "\n\n")
}

public class OfferNavSnapshot {
    public var id = toHexString(SecureRandom().nextBytes(OFFER_NAV_ID_BYTES))
    public var oemNumber = ""
    public var offers: Array<VendorOffer> = []
    public var preferredCount = 0
    public var resolved = HashMap<String, BrandCountry>()
    public var discountPercent = 0.0
    public var moreSourcesAvailable = false
    public var locationMatched = true

    public prop pages: Array<(Int64, Int64)> {
        get() { offerNavPages(offers.size, OFFER_PAGE_SIZE, preferredCount) }
    }

    public func json(): JsonObject {
        let countries = JsonObject()
        for ((key, country) in resolved) {
            countries.put(key, jsonObjectOf([("countryKey", JsonString(country.countryKey)), ("label", JsonString(country.label)),
                ("source", JsonString(country.source))]))
        }
        jsonObjectOf([("id", JsonString(id)), ("oemNumber", JsonString(oemNumber)),
            ("offers", JsonArray(offers |> map { o: VendorOffer => (vendorOfferJson(o) as JsonValue).getOrThrow() } |> collectArrayList)),
            ("preferredCount", JsonInt(preferredCount)), ("resolved", countries),
            ("discountPercent", JsonFloat(discountPercent)), ("moreSourcesAvailable", JsonBool(moreSourcesAvailable)),
            ("locationMatched", JsonBool(locationMatched))])
    }

    public static func fromJson(json: JsonObject): OfferNavSnapshot {
        let snapshot = OfferNavSnapshot()
        snapshot.id = jsonText(json, "id")
        snapshot.oemNumber = jsonText(json, "oemNumber")
        snapshot.offers = jsonObjects(json.get("offers")) |> map { item: JsonObject => vendorOfferFromJson(item) } |> collectArray
        snapshot.preferredCount = Int64.tryParse(jsonScalar(json.get("preferredCount"))) ?? 0
        if (let Some(countries: JsonObject) <- json.get("resolved")) {
            for ((key, value) in countries.getFields()) {
                let country = value.asObject()
                snapshot.resolved[key] = BrandCountry(jsonText(country, "countryKey"), jsonText(country, "label"),
                    jsonText(country, "source"))
            }
        }
        snapshot.discountPercent = Float64.tryParse(jsonScalar(json.get("discountPercent"))) ?? 0.0
        snapshot.moreSourcesAvailable = jsonTruthy(json.get("moreSourcesAvailable"))
        snapshot.locationMatched = jsonTruthy(json.get("locationMatched"))
        snapshot
    }
}

public func offerNavPages(total: Int64, pageSize: Int64, preferredCount: Int64): Array<(Int64, Int64)> {
    let pages = ArrayList<(Int64, Int64)>()
    var start = 0
    while (start < total) {
        let end = clientPageEnd(start, pageSize, total, preferredCount)
        if (end <= start) {
            break
        }
        pages.add((start, end))
        start = end
    }
    pages.toArray()
}

func offerNavKey(id: String): String {
    "offer-nav:${id}"
}

public func saveOfferNav(db: Db, snapshot: OfferNavSnapshot): Unit {
    writeAiCache(db, offerNavKey(snapshot.id), snapshot.json(), ttlVariable: "OFFER_NAV_TTL_SECONDS", defaultSeconds: OFFER_NAV_SECONDS)
}

public func loadOfferNav(db: Db, id: String): ?OfferNavSnapshot {
    if (!isNavId(id)) {
        return None
    }
    readAiCache(db, offerNavKey(id)).map { json: JsonObject => OfferNavSnapshot.fromJson(json) }
}

func isNavId(id: String): Bool {
    id.size == Int64(OFFER_NAV_ID_BYTES) * 2 && (id.toRuneArray() |> all { r: Rune => r.isAsciiNumber() || (r >= r'a' && r <= r'f') })
}

public func parseOfferNavLevel(value: String): ?(Int64, ?Int64) {
    if (!value.startsWith("p")) {
        return None
    }
    let rest = value[1..]
    let (pageText, groupText) = match (rest.indexOf("g")) {
        case Some(at) => (rest[..at], Some(rest[at + 1..]))
        case None => (rest, None<String>)
    }
    let small = { text: String => text.size >= 1 && text.size <= MAX_ORDINAL_DIGITS &&
        (text.toRuneArray() |> all { r: Rune => r.isAsciiNumber() }) }
    if (!small(pageText) || (groupText.map { g: String => !small(g) } ?? false)) {
        return None
    }
    (Int64.parse(pageText), groupText.map { g: String => Int64.parse(g) })
}

public func formatOfferNavLevel(page: Int64, group: ?Int64): String {
    match (group) {
        case Some(index) => "p${page}g${index}"
        case None => "p${page}"
    }
}

public class OfferNavView {
    public OfferNavView(public let level: String, public let text: String, public let kind: String, public let groupCount: Int64,
        public let parent: ?String, public let next: ?String, public let offerIndexes: Array<Int64>) {}

    public var groups = Array<CountryGroup>()
    public var expandedKey: ?String = None

    public func descriptor(id: String): JsonObject {
        let link = { value: ?String => value.map { v: String => (JsonString(v) as JsonValue).getOrThrow() } ?? JsonNull() }
        jsonObjectOf([("id", JsonString(id)), ("level", JsonString(level)), ("kind", JsonString(kind)), ("parent", link(parent)),
            ("next", link(next))])
    }

    public func tag(id: String): String {
        "[SYSTEM_META: offer_nav=\"${id}|${level}|${kind}|${parent ?? ""}|${next ?? ""}\"]"
    }
}

func withPageNotes(text: String, snapshot: OfferNavSnapshot, page: Int64, offers: Array<VendorOffer>): String {
    let (start, end) = snapshot.pages[page]
    let notes = OfferListNotes()
    notes.offers = offers
    notes.remainingCount = max(0, snapshot.offers.size - end)
    notes.moreSourcesAvailable = notes.remainingCount == 0 && snapshot.moreSourcesAvailable
    notes.locationMatched = snapshot.locationMatched
    notes.elsewherePage = snapshot.preferredCount > 0 && start >= snapshot.preferredCount
    notes.remainingElsewhere = snapshot.preferredCount > 0 && end >= snapshot.preferredCount
    assembleOfferReply([text, formatOfferListNotes(notes)])
}

public func renderOfferNavLevel(snapshot: OfferNavSnapshot, levelText: String, now!: DateTime = DateTime.now()): ?OfferNavView {
    let (page, group) = parseOfferNavLevel(levelText) ?? return None
    if (page >= snapshot.pages.size) {
        return None
    }
    let (start, end) = snapshot.pages[page]
    let offers = snapshot.offers[start..end]
    if (offers.isEmpty()) {
        return None
    }
    let groups = groupOffersByCountry(offers, snapshot.resolved)
    let next = if (page == snapshot.pages.size - 1) { None<String> } else { formatOfferNavLevel(page + 1, None) }
    let previous = if (page > 0) { formatOfferNavLevel(page - 1, None) } else { None<String> }
    if (group.isNone() && groups.size > 1) {
        let text = formatCountryGroupSummary(offers, snapshot.resolved, snapshot.discountPercent, now: now)
        let view = OfferNavView(formatOfferNavLevel(page, None), withPageNotes(text, snapshot, page, offers), "groups", groups.size,
            previous, next, [])
        view.groups = groups
        return view
    }
    let index = group ?? 0
    if (index >= groups.size) {
        return None
    }
    let text = formatCountryGroupExpansion(groups[index], snapshot.discountPercent, now: now)
    let inside = group.isSome() && groups.size > 1
    let indexes = groups[index].offers.toArray() |> map { offer: VendorOffer =>
        ((0..snapshot.offers.size) |> filter { i: Int64 => refEq(snapshot.offers[i], offer) } |> first) ?? -1
    } |> collectArray
    let view = OfferNavView(formatOfferNavLevel(page, group), if (inside) { text } else { withPageNotes(text, snapshot, page, offers) },
        "offers", groups.size, if (inside) { formatOfferNavLevel(page, None) } else { previous }, if (inside) { None } else { next },
        indexes)
    view.groups = groups
    view.expandedKey = if (inside) { groups[index].key } else { None }
    view
}

public class OfferNavTag {
    public OfferNavTag(public let id: String, public let level: String, public let kind: String, public let parent: ?String,
        public let next: ?String) {}
}

public func readOfferNavTag(message: String): ?OfferNavTag {
    let found = OFFER_NAV_TAG.find(message) ?? return None
    let whole = message[found.matchPosition().start..found.matchPosition().end]
    let open = (whole.indexOf("\"") ?? return None) + 1
    let fields = whole[open..(whole.lastIndexOf("\"") ?? return None)].split("|")
    if (fields.size != 5 || !isNavId(fields[0]) || parseOfferNavLevel(fields[1]).isNone()) {
        return None
    }
    let link = { value: String => if (parseOfferNavLevel(value).isSome()) { Some(value) } else { None<String> } }
    OfferNavTag(fields[0], fields[1], if (fields[2] == "groups") { "groups" } else { "offers" }, link(fields[3]), link(fields[4]))
}

public class NavAction {
    public NavAction(public let open: ?String, public let pick: ?Int64) {}
}

public func offerNavEntry(snapshot: OfferNavSnapshot, level: String, entry: ?Int64): ?NavAction {
    let n = entry ?? return NavAction(level, None)
    let rendered = renderOfferNavLevel(snapshot, level) ?? return None
    let (page, _) = parseOfferNavLevel(rendered.level) ?? return None
    if (rendered.kind == "groups") {
        return if (n >= 1 && n <= rendered.groupCount) { NavAction(formatOfferNavLevel(page, n - 1), None) } else { None }
    }
    if (n >= 1 && n <= rendered.offerIndexes.size && rendered.offerIndexes[n - 1] >= 0) {
        NavAction(None, rendered.offerIndexes[n - 1])
    } else {
        None
    }
}

public func typedOfferNavAction(snapshot: OfferNavSnapshot, tag: OfferNavTag, text: String): ?NavAction {
    let value = lower(text.trimAscii())
    if (value == "") {
        return None
    }
    if (let Some(parent) <- tag.parent) {
        if (BACK_REPLY.find(value).isSome()) {
            return NavAction(parent, None)
        }
    }
    if (let Some(next) <- tag.next) {
        if (isVendorExpansionIntent(value) || NEXT_REPLY.find(value).isSome()) {
            return NavAction(next, None)
        }
    }
    let rendered = renderOfferNavLevel(snapshot, tag.level) ?? return None
    let targets = if (rendered.kind == "groups") { rendered.groupCount } else { rendered.offerIndexes.size }
    if (let Some(ordinal) <- findOrdinalValue(value, targets)) {
        return offerNavEntry(snapshot, tag.level, ordinal)
    }
    if (rendered.kind != "groups" || value.toRuneArray().size > MAX_NAV_LABEL_TEXT) {
        return None
    }
    let (page, _) = parseOfferNavLevel(rendered.level) ?? return None
    let (start, end) = snapshot.pages[page]
    let groups = groupOffersByCountry(snapshot.offers[start..end], snapshot.resolved)
    for (i in 0..groups.size) {
        if (value.contains(lower(groups[i].label))) {
            return NavAction(formatOfferNavLevel(page, i), None)
        }
    }
    None
}

public class SavedSearch {
    public SavedSearch(public let id: Int64, public let original: OriginalPart, public let analogs: Array<VendorOffer>,
        public let currentIndex: Int64) {}
}

public func saveSearchResult(db: Db, chatRowId: Int64, original: OriginalPart, analogs: Array<VendorOffer>, total: Int64,
    currentIndex: Int64): Unit {
    db.query("insert into chat_search_results (chat_id, original_article, original_brand, original_name, original_guid, analogs, " +
        "pagination_total, pagination_current_index, pagination_has_more) values ($1::int, $2, $3, $4, $5, $6::jsonb, $7::int, " +
        "$8::int, $9::boolean)", [chatRowId.toString(), original.article, original.brand, original.name, original.guid,
        JsonArray(analogs |> map { o: VendorOffer => (vendorOfferJson(o) as JsonValue).getOrThrow() } |> collectArrayList).toString(),
        total.toString(), currentIndex.toString(), (total > currentIndex).toString()])
    ()
}

func savedSearchOf(row: JsonValue): ?SavedSearch {
    let found = row as JsonObject ?? return None
    Some(SavedSearch(Int64.parse(jsonScalar(found.get("id"))), OriginalPart(jsonText(found, "original_name"),
        jsonText(found, "original_brand"), jsonText(found, "original_guid"), jsonText(found, "original_article")),
        jsonObjects(found.get("analogs")) |> map { item: JsonObject => vendorOfferFromJson(item) } |> collectArray,
        Int64.parse(jsonScalar(found.get("pagination_current_index")))))
}

public func latestSearch(db: Db, chatRowId: Int64, article!: ?String = None): ?SavedSearch {
    savedSearchOf(db.json("select to_jsonb(r)::text from chat_search_results r where r.chat_id = $1::int " +
        "and ($2::text is null or r.original_article = $2) order by r.id desc limit 1", [chatRowId.toString(), article]))
}

public func updateSearchCursor(db: Db, searchId: Int64, currentIndex: Int64, hasMore: Bool): Unit {
    try {
        db.query("update chat_search_results set pagination_current_index = $2::int, pagination_has_more = $3::boolean " +
            "where id = $1::int", [searchId.toString(), currentIndex.toString(), hasMore.toString()])
        ()
    } catch (e: PgError) {
        println("[Catalog] pagination cursor not saved (${e.message})")
    }
}
