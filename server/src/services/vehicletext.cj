package carmax_server.services

import std.collection.*
import std.convert.*
import std.sort.*
import std.time.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.util.*

public let REFERENCE_MAKE_ALIASES: Array<(String, Array<String>)> = [
    ("Mercedes-Benz", ["mercedes-benz", "mercedes", "мерседес", "mb"]),
    ("Land Rover", ["land rover", "landrover", "ленд ровер"]),
    ("SsangYong", ["ssang yong", "ssangyong", "ссанг енг"]),
    ("Volkswagen", ["volkswagen", "voikswageh", "vw", "фольксваген"]),
    ("Mitsubishi", ["mitsubishi", "митсубиси", "мицубиси"]),
    ("Chevrolet", ["chevrolet", "шевроле"]),
    ("Infiniti", ["infiniti", "инфинити"]),
    ("Hyundai", ["hyundai", "хендай", "хундай"]),
    ("Chrysler", ["chrysler"]),
    ("Daihatsu", ["daihatsu"]),
    ("Porsche", ["porsche", "порше"]),
    ("Renault", ["renault", "рено"]),
    ("Subaru", ["subaru", "subary", "субару"]),
    ("Suzuki", ["suzuki", "сузуки"]),
    ("Toyota", ["toyota", "тойота"]),
    ("Daewoo", ["daewoo", "дэу"]),
    ("Nissan", ["nissan", "ниссан"]),
    ("Honda", ["honda", "xonda", "хонда"]),
    ("Lexus", ["lexus", "лексус"]),
    ("Mazda", ["mazda", "мазда"]),
    ("Skoda", ["skoda", "шкода"]),
    ("Volvo", ["volvo", "вольво"]),
    ("Opel", ["opel", "опель"]),
    ("Audi", ["audi", "ауди"]),
    ("Ford", ["ford", "форд"]),
    ("Lada", ["lada", "лада", "ваз"]),
    ("BMW", ["bmw", "бмв"]),
    ("Kia", ["kia", "киа"])
]

let EXTRA_MAKE_ALIASES: Array<(String, Array<String>)> = [
    ("Kia", ["кия", "киа", "kia"]),
    ("Hyundai", ["хюндай", "хендэ", "хёндай", "хундай", "хьюндай", "hundai", "hyndai"]),
    ("Volkswagen", ["фольц", "фольксваген", "фольксвоген", "вольксваген", "volkswagen", "фв"]),
    ("Toyota", ["тоета", "тойоту", "тоёта", "toyota"]),
    ("Nissan", ["нисан", "ниссан", "nisan"]),
    ("Mitsubishi", ["митсубиши", "мицубиши", "mitsubisi"]),
    ("Mercedes-Benz", ["мерс", "мерседес-бенц", "mercedes benz"]),
    ("Chevrolet", ["шевролет", "шеви", "chevy"]),
    ("Lexus", ["лексуз"]),
    ("Ford", ["фордa"]),
    ("Daewoo", ["дэо", "деу", "daewo"]),
    ("SsangYong", ["санг йонг", "ссангйонг", "саньенг"]),
    ("Renault", ["реноу"]),
    ("Skoda", ["шкоду"]),
    ("Geely", ["geely", "джили"]),
    ("Chery", ["chery", "чери"]),
    ("Haval", ["haval", "хавал", "хавейл"]),
    ("Peugeot", ["peugeot", "пежо"]),
    ("Citroen", ["citroen", "ситроен"]),
    ("Jeep", ["jeep", "джип"])
]

let MODEL_ALIASES: Array<(String, String, Array<String>)> = [
    ("Ford", "Focus", ["фокус", "focus"]),
    ("Ford", "Mondeo", ["мондео", "mondeo"]),
    ("Ford", "Fiesta", ["фиеста", "fiesta"]),
    ("Ford", "Kuga", ["куга", "kuga"]),
    ("Ford", "Explorer", ["эксплорер", "explorer"]),
    ("Nissan", "Patrol", ["патрол", "патрул", "patrol"]),
    ("Nissan", "X-Trail", ["x-trail", "xtrail", "x trail", "икс трейл", "х-трейл", "хтрейл"]),
    ("Nissan", "Qashqai", ["кашкай", "qashqai"]),
    ("Nissan", "Almera", ["альмера", "almera"]),
    ("Nissan", "Teana", ["теана", "teana"]),
    ("Nissan", "Juke", ["жук", "juke"]),
    ("Toyota", "Camry", ["камри", "camry", "кэмри"]),
    ("Toyota", "Corolla", ["королла", "корола", "corolla"]),
    ("Toyota", "Land Cruiser Prado", ["прадо", "prado", "land cruiser prado", "ленд крузер прадо"]),
    ("Toyota", "Land Cruiser", ["крузак", "land cruiser", "ленд крузер", "ландкрузер", "крузер"]),
    ("Toyota", "RAV4", ["рав4", "рав 4", "rav4", "rav 4", "рафик"]),
    ("Toyota", "Highlander", ["хайлендер", "highlander"]),
    ("Toyota", "Estima", ["эстима", "estima"]),
    ("Toyota", "Ipsum", ["ипсум", "ipsum"]),
    ("Toyota", "Avensis", ["авенсис", "avensis"]),
    ("Lexus", "RX", ["лексус rx", "рх"]),
    ("Hyundai", "Solaris", ["солярис", "solaris"]),
    ("Hyundai", "Accent", ["акцент", "accent"]),
    ("Hyundai", "Elantra", ["элантра", "елантра", "elantra"]),
    ("Hyundai", "Sonata", ["соната", "sonata"]),
    ("Hyundai", "Tucson", ["туксон", "тусон", "туссан", "tucson"]),
    ("Hyundai", "Santa Fe", ["санта фе", "санта-фе", "santa fe", "santafe"]),
    ("Kia", "Rio", ["рио", "rio"]),
    ("Kia", "Cerato", ["церато", "серато", "cerato"]),
    ("Kia", "Sportage", ["спортейдж", "спортаж", "sportage"]),
    ("Kia", "Sorento", ["соренто", "sorento"]),
    ("Kia", "Picanto", ["пиканто", "picanto"]),
    ("Kia", "Optima", ["оптима", "optima"]),
    ("Volkswagen", "Polo", ["поло", "polo"]),
    ("Volkswagen", "Golf", ["гольф", "golf"]),
    ("Volkswagen", "Passat", ["пассат", "passat"]),
    ("Volkswagen", "Jetta", ["джетта", "jetta"]),
    ("Volkswagen", "Tiguan", ["тигуан", "tiguan"]),
    ("Skoda", "Octavia", ["октавия", "octavia"]),
    ("Skoda", "Rapid", ["рапид", "rapid"]),
    ("Renault", "Logan", ["логан", "logan"]),
    ("Renault", "Duster", ["дастер", "duster"]),
    ("Mitsubishi", "Lancer", ["лансер", "lancer"]),
    ("Mitsubishi", "Pajero", ["паджеро", "pajero"]),
    ("Mitsubishi", "Outlander", ["аутлендер", "outlander"]),
    ("Mazda", "CX-5", ["cx-5", "cx5", "сх-5", "сх5"]),
    ("Mazda", "Mazda6", ["мазда 6", "мазда6", "mazda 6", "mazda6"]),
    ("Toyota", "Hilux", ["хайлюкс", "хайлакс", "хайлукс", "hilux"]),
    ("SsangYong", "Kyron", ["кайрон", "kyron"]),
    ("Honda", "Accord", ["аккорд", "accord"]),
    ("Mitsubishi", "Galant", ["галант", "galant"]),
    ("Chevrolet", "Cobalt", ["кобальт", "cobalt"]),
    ("Chevrolet", "Lacetti", ["лачетти", "лачети", "lacetti"]),
    ("Chevrolet", "Niva", ["нива шевроле", "шнива"]),
    ("Daewoo", "Nexia", ["нексия", "nexia"]),
    ("Daewoo", "Matiz", ["матиз", "matiz"]),
    ("Honda", "CR-V", ["cr-v", "crv", "срв"]),
    ("Subaru", "Forester", ["форестер", "forester"]),
    ("Subaru", "Outback", ["аутбек", "outback"]),
    ("Lada", "Priora", ["приора", "priora"]),
    ("Lada", "Granta", ["гранта", "granta"]),
    ("Lada", "Vesta", ["веста", "vesta"])
]

let NOT_MODEL = HashSet<String>(["на", "для", "в", "и", "с", "по", "год", "года", "г", "двигатель", "мотор", "объем", "объём",
    "литра", "л", "vin", "вин", "нет", "передние", "задние", "передняя", "задняя", "передний", "задний", "левая", "правая"])

let PART_STEMS: Array<String> = ["стойк", "стоек", "колодк", "колодок", "фильтр", "амортиз", "рычаг", "рычаж", "втулк",
    "наконечник", "тяг", "подшипник", "ступиц", "шрус", "гранат", "пыльник", "сайлент", "опор", "ремн", "ремен", "ремень",
    "ролик", "свеч", "датчик", "насос", "помп", "радиатор", "термостат", "сцеплен", "тормозн", "диск", "барабан", "суппорт",
    "шланг", "патрубок", "патрубк", "фар", "фонар", "зеркал", "стекл", "бампер", "крыл", "капот", "двер", "ручк", "прокладк",
    "сальник", "катушк", "форсунк", "генератор", "стартер", "аккумулятор", "щетк", "дворник", "масл", "антифриз", "пружин",
    "стабилизатор", "линк", "глушител", "катализатор", "лямбд", "трос", "цеп", "натяжител", "грм", "крестовин", "полуос",
    "привод", "кулак", "рейк", "подушк", "сцепл", "маховик", "корзин", "бачок", "бачк", "клапан", "тормоз", "шаров",
    "отбойник", "сайлентблок", "успокоител", "поршн", "кольц", "вкладыш", "компрессор", "кондиционер", "испаритель",
    "вентилятор", "мотор", "рулев", "редуктор", "кардан", "решетк", "молдинг", "подкрылок", "брызговик", "лампа", "лампочк",
    "реле", "предохранител", "провод", "зонд", "выжимн", "ламп", "кнопк", "хомут"]

let ALIAS_SUFFIXES = ["а", "у", "е", "о", "ы", "ом", "ой"]
let SPAN_SUFFIXES = ["а", "у", "е", "о", "ы", "ом"]
let YEAR_SUFFIXES = ["г.", "г", "года", "год", "гв", "г.в.", "г.в"]
let LITRE_UNITS = ["л.", "л"]
let MIN_YEAR_IN_TEXT = 1960
let MAX_YEAR_IN_TEXT = 2049
let YEAR_DIGITS = 4
let MAX_QUANTITY_DIGITS = 2
let MIN_MALFORMED_VIN = 15
let MAX_MALFORMED_VIN = 19
let MAX_MODEL_TOKEN = 20
let MAX_MODEL_TOKENS = 2
let MODEL_TOKEN_STRIP = "()«»\"'.!?"
let NAME_STRIP = "?!.«»\""
let READ_REPLY_LEAD = " ,.!"

class PhraseWord {
    PhraseWord(let runes: Array<Rune>, let prefix: Bool, let dot: Bool, let gapRequired: Bool) {}
}

func phraseWord(spec: String, gapRequired: Bool): PhraseWord {
    let dot = spec.endsWith("?")
    let undotted = if (dot) { spec[..spec.size - 1] } else { spec }
    let prefix = undotted.endsWith("*")
    PhraseWord(lowerRunes(if (prefix) { undotted[..undotted.size - 1] } else { undotted }), prefix, dot, gapRequired)
}

func phrase(spec: String): Array<PhraseWord> {
    let words = ArrayList<PhraseWord>()
    var gapRequired = true
    let current = StringBuilder()
    for (rune in (spec + " ").toRuneArray()) {
        if (rune == r' ' || rune == r'~') {
            if (current.size > 0) {
                words.add(phraseWord(current.toString(), gapRequired))
                current.reset()
            }
            gapRequired = rune == r' '
        } else {
            current.append(rune)
        }
    }
    words.toArray()
}

func phrases(specs: Array<String>): Array<Array<PhraseWord>> {
    specs |> map { spec: String => phrase(spec) } |> collectArray
}

let FILLER = phrases(["здравствуйте", "привет", "салам", "добрый день", "пожалуйста", "пж", "плиз", "найдите", "найди",
    "найти", "подберите", "подбери", "подобрать", "поберите", "побери", "давайте~-~ка", "давай~-~ка", "давайте ка", "давай ка",
    "давайте", "давай", "нужн*", "надо", "ищу", "интересует", "есть ли", "есть", "ест", "у вас", "в продаже", "в наличии",
    "наличи*", "такие", "такой", "такая", "такое", "такую", "ли", "пикап", "седан", "хэтчбек", "хетчбек", "хэтчбэк", "хетчбэк",
    "универсал", "кроссовер", "минивэн", "минивен", "покажите",
    "покажи", "хочу", "купить", "заказать", "мне", "у меня", "машина", "машину", "авто", "автомобиль", "автомобиля", "на",
    "для", "от", "и", "с", "двигатель", "двигателем", "мотор", "объем*", "объём*", "года", "год", "г", "гв", "л", "литр*"])
let POSITION_FRONT = phrases(["передн*"])
let POSITION_REAR = phrases(["задн*"])
let RIGHT_FORMS = ["правая", "правый", "правое", "правые", "правую", "правой", "правого", "правых"]
let SIDE_LEFT = phrases(["лев*", "left"])
let SIDE_RIGHT = phrases(RIGHT_FORMS.concat(["right"]))
let SIDE_BOTH = phrases(["обе", "оба", "с двух сторон", "лев* и прав*", "пара", "пару", "пары", "пар", "комплект"])
let SIDE_WORDS = phrases(["лев*"].concat(RIGHT_FORMS).concat(["обе", "оба", "пара", "пару", "пары", "пар", "комплект"]))
let BOTH_SIDES_SPELLED = phrases(["лев*? и прав*?"])
let STARTS_WITH_PAIR = phrases(["пар"])
let QUANTITY_UNITS = phrases(["шт.", "шт", "штук*", "pcs"])
let VIN_WORD_SPECS = ["vin", "вин", "вина", "вины"] |> flatMap { word: String => [word, "${word}~код*", "${word}~-~код*"] } |>
    collectArray
let NO_VIN = phrases((VIN_WORD_SPECS |> map { word: String => "${word}~нет" } |> collectArray).concat(["нет~vin", "нет~вин",
    "нету~vin", "нету~вин", "без~vin", "без~вин"]).concat(VIN_WORD_SPECS |> map { word: String => "не имею ${word}" } |>
    collectArray).concat(["не знаю", "нет под рукой", "не помню", "подбер* по сво* баз*", "подбер* по ваш* баз*", "по сво* баз*",
    "по ваш* баз*", "из баз*"]))
let GENERATION_PRE = phrases(["дорест*", "до рест*"])
let GENERATION_POST = phrases(["рестайл*", "рест"])
let SHORT_YEAR_SUFFIXES = ["года", "год", "гв", "г.", "г"]
let SHORT_YEAR_DIGITS = 2
let SHORT_YEAR_CENTURY_CUTOFF = 60
let CANCEL = phrases(["отмена", "отменить", "стоп", "не надо искать", "забудь"])
let WANTS_VIN = phrases(["введу vin", "ввести vin", "напишу vin", "есть vin", "скину vin"])
let WANTS_PHOTO = phrases(["отправ* фото", "скину фото", "пришлю фото", "фото техпаспорт*"])
let REPLY_YES = phrases(["да", "ага", "угу", "конечно", "давайте", "давай", "хорошо", "окей", "ок", "ok", "okay", "yes",
    "продолж*", "верно", "правильно", "подходит", "добав*"])
let REPLY_NO = phrases(["нет", "неа", "не надо", "не нужно", "не добавл*", "no", "nope"])
let CONNECTORS = phrases(["и", "а также", "плюс", "ещё", "еще"])

public class VehicleMention {
    public var make = ""
    public var model = ""
    public var year: ?Int64 = None
    public var engine = ""
    public var ambiguous = ""
    public var span = ""
    public var chassis = ""
    public var generation = ""
}

class ChassisEntry {
    ChassisEntry(let make: String, let model: String, let letter: String, let brands: Array<Array<PhraseWord>>,
        let codeLetters: Array<String>, let letterAfterBrandOptional: Bool, let codes: Array<String>) {}
}

let MERCEDES_BRANDS = phrases(["mercedes~-~benz", "mercedes", "мерс*", "mb", "мб"])
let BMW_BRANDS = phrases(["бмв", "bmw"])
let HONDA_BRANDS = phrases(["хонда", "honda"])
let CHASSIS_TABLE = [
    ChassisEntry("Mercedes-Benz", "C-Class", "W", MERCEDES_BRANDS, ["w", "в"], true, ["202", "203", "204", "205"]),
    ChassisEntry("Mercedes-Benz", "E-Class", "W", MERCEDES_BRANDS, ["w", "в"], true, ["124", "210", "211", "212", "213"]),
    ChassisEntry("Mercedes-Benz", "S-Class", "W", MERCEDES_BRANDS, ["w", "в"], true, ["140", "220", "221", "222"]),
    ChassisEntry("Mercedes-Benz", "M-Class", "W", MERCEDES_BRANDS, ["w", "в"], true, ["163", "164", "166"]),
    ChassisEntry("BMW", "3 Series", "E", BMW_BRANDS, ["e", "е"], false, ["30", "36", "46", "90"]),
    ChassisEntry("BMW", "5 Series", "E", BMW_BRANDS, ["e", "е"], false, ["34", "39", "60"]),
    ChassisEntry("BMW", "X5", "E", BMW_BRANDS, ["e", "е"], false, ["53", "70"]),
    ChassisEntry("Honda", "Accord", "CL", HONDA_BRANDS, ["cl", "сл"], false, ["7", "9"])
]

func chassisCodeEnd(runes: Array<Rune>, at: Int64, entry: ChassisEntry): ?(Int64, String) {
    for (code in entry.codes) {
        if (runesAt(runes, at, code.toRuneArray()) && wordEnd(runes, at + code.size)) {
            return (at + code.size, code)
        }
    }
    None
}

func chassisLetterEnd(runes: Array<Rune>, at: Int64, entry: ChassisEntry, letterOptional: Bool): ?(Int64, String) {
    for (letter in entry.codeLetters) {
        let word = letter.toRuneArray()
        if (runesAt(runes, at, word)) {
            if (let Some(found) <- chassisCodeEnd(runes, at + word.size, entry)) {
                return found
            }
        }
    }
    if (letterOptional) { chassisCodeEnd(runes, at, entry) } else { None }
}

func chassisAt(runes: Array<Rune>, start: Int64, entry: ChassisEntry): ?(Int64, String) {
    for (brand in entry.brands) {
        let brandEnd = matchPhrase(runes, start, brand)
        if (brandEnd <= start) {
            continue
        }
        let after = if (brandEnd < runes.size && (runes[brandEnd].isWhiteSpace() || runes[brandEnd] == r'-')) {
            [brandEnd + 1, brandEnd]
        } else {
            [brandEnd]
        }
        for (at in after) {
            if (let Some(found) <- chassisLetterEnd(runes, at, entry, entry.letterAfterBrandOptional)) {
                return found
            }
        }
    }
    chassisLetterEnd(runes, start, entry, false)
}

func readChassis(source: String): ?(ChassisEntry, String, String) {
    let runes = lowerRunes(source)
    for (entry in CHASSIS_TABLE) {
        for (start in 0..runes.size where wordStart(runes, start)) {
            if (let Some((end, code)) <- chassisAt(runes, start, entry)) {
                return (entry, "${entry.letter}${code}", String(runes[start..end]))
            }
        }
    }
    None
}

func readGeneration(source: String): String {
    let runes = lowerRunes(source)
    let pre = findPhrase(runes, GENERATION_PRE)
    let post = findPhrase(runes, GENERATION_POST)
    match ((pre, post)) {
        case (Some(a), Some(b)) => if (a[0] <= b[0]) { "дорестайлинг" } else { "рестайлинг" }
        case (Some(_), None) => "дорестайлинг"
        case (None, Some(_)) => "рестайлинг"
        case _ => ""
    }
}

public class VehiclePart {
    public var name = ""
    public var position = ""
    public var positionWord = ""
    public var side = ""
    public var sideWord = ""
    public var quantity = 0

    public func copy(): VehiclePart {
        VehiclePart.fromJson(toJson())
    }

    public func toJson(): JsonObject {
        jsonObjectOf([("name", JsonString(name)), ("position", JsonString(position)), ("positionWord", JsonString(positionWord)),
            ("side", JsonString(side)), ("sideWord", JsonString(sideWord)), ("quantity", JsonInt(quantity))])
    }

    public static func fromJson(json: JsonObject): VehiclePart {
        let part = VehiclePart()
        part.name = jsonText(json, "name")
        part.position = jsonText(json, "position")
        part.positionWord = jsonText(json, "positionWord")
        part.side = jsonText(json, "side")
        part.sideWord = jsonText(json, "sideWord")
        part.quantity = Int64.tryParse(jsonScalar(json.get("quantity"))) ?? 0
        part
    }
}

public class PartModifiers {
    public var position = ""
    public var positionWord = ""
    public var side = ""
    public var sideWord = ""
    public var quantity = 0
}

class AliasEntry {
    AliasEntry(let alias: String, let make: String, let model: String) {}
}

func isWordRune(rune: Rune): Bool {
    rune.isLetter() || rune.isNumber()
}

func isDigitRune(rune: Rune): Bool {
    rune >= r'0' && rune <= r'9'
}

func isAsciiAlnum(rune: Rune): Bool {
    rune.isAsciiLetter() || rune.isAsciiNumber()
}

func lowerRune(rune: Rune): Rune {
    let low = rune.toLowerCase()
    if (low == r'ё') { r'е' } else { low }
}

func lowerRunes(text: String): Array<Rune> {
    text.toRuneArray() |> map { rune: Rune => lowerRune(rune) } |> collectArray
}

public func ruLower(text: String): String {
    String(lowerRunes(text))
}

func wordStart(runes: Array<Rune>, at: Int64): Bool {
    at == 0 || !isWordRune(runes[at - 1])
}

func wordEnd(runes: Array<Rune>, at: Int64): Bool {
    at >= runes.size || !isWordRune(runes[at])
}

func runesAt(runes: Array<Rune>, at: Int64, word: Array<Rune>): Bool {
    if (at < 0 || at + word.size > runes.size) {
        return false
    }
    for (i in 0..word.size) {
        if (runes[at + i] != word[i]) {
            return false
        }
    }
    true
}

func matchPhrase(runes: Array<Rune>, start: Int64, words: Array<PhraseWord>): Int64 {
    var at = start
    for (k in 0..words.size) {
        let word = words[k]
        if (k > 0) {
            var spaces = 0
            while (at < runes.size && runes[at].isWhiteSpace()) {
                at++
                spaces++
            }
            if (word.gapRequired && spaces == 0) {
                return -1
            }
        }
        if (!runesAt(runes, at, word.runes)) {
            return -1
        }
        at += word.runes.size
        if (word.prefix) {
            while (at < runes.size && runes[at].isLetter()) {
                at++
            }
        }
        if (word.dot && at < runes.size && runes[at] == r'.') {
            at++
        }
    }
    at
}

func findPhrase(runes: Array<Rune>, alternatives: Array<Array<PhraseWord>>, from!: Int64 = 0, boundaryAfter!: Bool = true,
    anchored!: Bool = false): ?(Int64, Int64) {
    let last = if (anchored) { min(from, runes.size - 1) } else { runes.size - 1 }
    for (start in from..=last) {
        if (!wordStart(runes, start)) {
            continue
        }
        for (words in alternatives) {
            let end = matchPhrase(runes, start, words)
            if (end > start && (!boundaryAfter || wordEnd(runes, end))) {
                return (start, end)
            }
        }
    }
    None
}

func spliceSpace(text: String, span: (Int64, Int64), replacement!: String = " "): String {
    let runes = text.toRuneArray()
    String(runes[..span[0]]) + replacement + String(runes[span[1]..])
}

func removePhrases(text: String, alternatives: Array<Array<PhraseWord>>, all!: Bool = true, boundaryAfter!: Bool = true,
    replacement!: String = " "): String {
    var current = text
    var from = 0
    while (let Some(span) <- findPhrase(lowerRunes(current), alternatives, from: from, boundaryAfter: boundaryAfter)) {
        current = spliceSpace(current, span, replacement: replacement)
        from = span[0] + replacement.toRuneArray().size
        if (!all) {
            break
        }
    }
    current
}

func removeSpans(text: String, find: (Array<Rune>, Int64) -> ?(Int64, Int64)): String {
    var current = text
    var from = 0
    while (let Some(span) <- find(lowerRunes(current), from)) {
        current = spliceSpace(current, span)
        from = span[0] + 1
    }
    current
}

func phraseText(text: String, alternatives: Array<Array<PhraseWord>>, boundaryAfter!: Bool = true): ?String {
    findPhrase(lowerRunes(text), alternatives, boundaryAfter: boundaryAfter).map { span: (Int64, Int64) =>
        String(lowerRunes(text)[span[0]..span[1]])
    }
}

func tailMatch(runes: Array<Rune>, at: Int64, options: Array<String>, boundary: (Array<Rune>, Int64) -> Bool): ?Int64 {
    let spaced = if (at < runes.size && runes[at].isWhiteSpace()) { [at + 1, at] } else { [at] }
    for (start in spaced) {
        for (option in options) {
            let word = lowerRunes(option)
            if (runesAt(runes, start, word) && boundary(runes, start + word.size)) {
                return start + word.size
            }
        }
    }
    None
}

func yearSpan(runes: Array<Rune>, from: Int64): ?(Int64, Int64) {
    for (start in from..runes.size) {
        if (!wordStart(runes, start) || start + YEAR_DIGITS > runes.size ||
            !(runes[start..start + YEAR_DIGITS] |> all { rune: Rune => isDigitRune(rune) })) {
            continue
        }
        let year = Int64.parse(String(runes[start..start + YEAR_DIGITS]))
        if (year < MIN_YEAR_IN_TEXT || year > MAX_YEAR_IN_TEXT) {
            continue
        }
        let digitsEnd = start + YEAR_DIGITS
        if (let Some(end) <- tailMatch(runes, digitsEnd, YEAR_SUFFIXES, wordEnd)) {
            return (start, end)
        }
        if (wordEnd(runes, digitsEnd)) {
            return (start, digitsEnd)
        }
    }
    None
}

func decimalUnitEnd(runes: Array<Rune>, at: Int64): ?Int64 {
    let spaced = if (at < runes.size && runes[at].isWhiteSpace()) { [at + 1, at] } else { [at] }
    for (start in spaced) {
        for (unit in ["л.", "л"]) {
            let word = lowerRunes(unit)
            if (runesAt(runes, start, word) && wordEnd(runes, start + word.size)) {
                return start + word.size
            }
        }
        if (runesAt(runes, start, lowerRunes("литр"))) {
            var end = start + 4
            while (end < runes.size && runes[end].isLetter()) {
                end++
            }
            if (wordEnd(runes, end)) {
                return end
            }
        }
        if (runesAt(runes, start, [r'l']) && wordEnd(runes, start + 1)) {
            return start + 1
        }
    }
    None
}

func displacementSpan(runes: Array<Rune>, from: Int64): ?(Int64, Int64) {
    for (start in from..runes.size) {
        if (!wordStart(runes, start) || start + 3 > runes.size || !isDigitRune(runes[start]) ||
            (runes[start + 1] != r'.' && runes[start + 1] != r',') || !isDigitRune(runes[start + 2])) {
            continue
        }
        if (let Some(end) <- decimalUnitEnd(runes, start + 3)) {
            return (start, end)
        }
        if (wordEnd(runes, start + 3)) {
            return (start, start + 3)
        }
    }
    None
}

func litresSpan(runes: Array<Rune>, from: Int64): ?(Int64, Int64) {
    for (start in from..runes.size) {
        if (!wordStart(runes, start) || runes[start] < r'1' || runes[start] > r'6') {
            continue
        }
        var at = start + 1
        if (at < runes.size && runes[at].isWhiteSpace()) {
            at++
        }
        let noLetterAfter = { end: Int64 => end >= runes.size || !runes[end].isLetter() }
        if (runesAt(runes, at, lowerRunes("литр"))) {
            var end = at + 4
            while (end < runes.size && runes[end].isLetter()) {
                end++
            }
            return (start, end)
        }
        for (unit in LITRE_UNITS) {
            let word = lowerRunes(unit)
            if (runesAt(runes, at, word) && noLetterAfter(at + word.size)) {
                return (start, at + word.size)
            }
        }
    }
    None
}

func quantitySpan(runes: Array<Rune>, from: Int64): ?(Int64, Int64, Int64) {
    for (start in from..runes.size) {
        if (!wordStart(runes, start) || !isDigitRune(runes[start])) {
            continue
        }
        var digitsEnd = start
        while (digitsEnd < runes.size && isDigitRune(runes[digitsEnd])) {
            digitsEnd++
        }
        if (digitsEnd - start > MAX_QUANTITY_DIGITS) {
            continue
        }
        var at = digitsEnd
        if (at < runes.size && runes[at].isWhiteSpace()) {
            at++
        }
        for (words in QUANTITY_UNITS) {
            let end = matchPhrase(runes, at, words)
            if (end > at && wordEnd(runes, end)) {
                return (start, end, Int64.parse(String(runes[start..digitsEnd])))
            }
        }
    }
    None
}

func vinRunSpan(runes: Array<Rune>): ?(Int64, Int64) {
    var start = 0
    while (start < runes.size) {
        if (!isAsciiAlnum(runes[start])) {
            start++
            continue
        }
        var end = start
        while (end < runes.size && isAsciiAlnum(runes[end])) {
            end++
        }
        if (end - start == VIN_LENGTH && normalizeVin(String(runes[start..end])).isSome()) {
            return (start, end)
        }
        start = end
    }
    None
}

public func readDisplacement(text: String): ?String {
    let runes = text.toRuneArray()
    if (let Some((start, _)) <- displacementSpan(lowerRunes(text), 0)) {
        return "${runes[start]}.${runes[start + 2]}"
    }
    litresSpan(lowerRunes(text), 0).map { span: (Int64, Int64) => "${runes[span[0]]}.0" }
}

func shortYearSpan(runes: Array<Rune>, from: Int64): ?(Int64, Int64) {
    for (start in from..runes.size) {
        let digitsEnd = start + SHORT_YEAR_DIGITS
        if (!wordStart(runes, start) || digitsEnd > runes.size ||
            !(runes[start..digitsEnd] |> all { rune: Rune => isDigitRune(rune) }) ||
            (digitsEnd < runes.size && isDigitRune(runes[digitsEnd]))) {
            continue
        }
        if (let Some(end) <- tailMatch(runes, digitsEnd, SHORT_YEAR_SUFFIXES, { r: Array<Rune>, at: Int64 =>
            at >= r.size || !r[at].isLetter() })) {
            return (start, end)
        }
    }
    None
}

public func readYear(text: String): ?Int64 {
    let runes = text.toRuneArray()
    if (let Some(span) <- yearSpan(runes, 0)) {
        return Int64.parse(String(runes[span[0]..span[0] + YEAR_DIGITS]))
    }
    let (start, _) = shortYearSpan(lowerRunes(text), 0) ?? return None
    let value = Int64.parse(String(runes[start..start + SHORT_YEAR_DIGITS]))
    if (value <= DateTime.now().year % 100) {
        2000 + value
    } else if (value >= SHORT_YEAR_CENTURY_CUTOFF) {
        1900 + value
    } else {
        None
    }
}

public func readVin(text: String): ?String {
    let runes = text.toRuneArray()
    vinRunSpan(runes).flatMap { span: (Int64, Int64) => normalizeVin(String(runes[span[0]..span[1]])) }
}

public func readMalformedVin(text: String): ?String {
    if (readVin(text).isSome()) {
        return None
    }
    let runes = text.toRuneArray()
    var start = 0
    while (start < runes.size) {
        if (!isWordRune(runes[start])) {
            start++
            continue
        }
        var end = start
        while (end < runes.size && isWordRune(runes[end])) {
            end++
        }
        let length = end - start
        if (length >= MIN_MALFORMED_VIN && length <= MAX_MALFORMED_VIN) {
            let token = runes[start..end]
            if ((token |> any { rune: Rune => isDigitRune(rune) }) && (token |> any { rune: Rune => rune.isLetter() })) {
                return String(token).toUpper()
            }
            return None
        }
        start = end
    }
    None
}

let DECLINED_ENDINGS = ["а", "я", "ы", "и", "е", "у", "ю", "ой", "ей", "ою"]
let MIN_DECLINED_WORD = 4

func declinableAt(alias: Array<Rune>, index: Int64): Bool {
    if ((alias[index] != r'а' && alias[index] != r'я') || (index + 1 < alias.size && alias[index + 1] != r' ')) {
        return false
    }
    var start = index
    while (start > 0 && alias[start - 1] != r' ') {
        start--
    }
    index - start + 1 >= MIN_DECLINED_WORD
}

func aliasMatchAt(runes: Array<Rune>, at: Int64, alias: Array<Rune>, index: Int64, suffixes: Array<String>): ?Int64 {
    if (index == alias.size) {
        for (suffix in suffixes) {
            let word = lowerRunes(suffix)
            if (runesAt(runes, at, word) && wordEnd(runes, at + word.size)) {
                return at + word.size
            }
        }
        return if (wordEnd(runes, at)) { at } else { None }
    }
    if (declinableAt(alias, index)) {
        for (ending in DECLINED_ENDINGS) {
            let word = ending.toRuneArray()
            if (runesAt(runes, at, word)) {
                if (let Some(end) <- aliasMatchAt(runes, at + word.size, alias, index + 1, suffixes)) {
                    return end
                }
            }
        }
        return None
    }
    if (alias[index] == r' ') {
        if (at < runes.size && (runes[at].isWhiteSpace() || runes[at] == r'-')) {
            if (let Some(end) <- aliasMatchAt(runes, at + 1, alias, index + 1, suffixes)) {
                return end
            }
        }
        return aliasMatchAt(runes, at, alias, index + 1, suffixes)
    }
    if (at < runes.size && runes[at] == alias[index]) {
        return aliasMatchAt(runes, at + 1, alias, index + 1, suffixes)
    }
    None
}

func findAlias(runes: Array<Rune>, alias: String, suffixes!: Array<String> = ALIAS_SUFFIXES): ?(Int64, Int64) {
    let aliasRunes = lowerRunes(alias)
    for (start in 0..runes.size) {
        if (wordStart(runes, start)) {
            if (let Some(end) <- aliasMatchAt(runes, start, aliasRunes, 0, suffixes)) {
                return (start, end)
            }
        }
    }
    None
}

func byLongestAlias(entries: ArrayList<AliasEntry>): Array<AliasEntry> {
    let sorted = entries.toArray()
    sort(sorted, by: { a: AliasEntry, b: AliasEntry => b.alias.toRuneArray().size.compare(a.alias.toRuneArray().size) }, stable: true)
    sorted
}

let MAKE_TABLE: Array<AliasEntry> = {
    =>
    let order = ArrayList<String>()
    let makes = HashMap<String, String>()
    for ((make, aliases) in REFERENCE_MAKE_ALIASES.concat(EXTRA_MAKE_ALIASES)) {
        for (alias in aliases.concat([make.toAsciiLower()])) {
            let key = ruLower(alias)
            if (!makes.contains(key)) {
                order.add(key)
            }
            makes[key] = make
        }
    }
    let entries = ArrayList<AliasEntry>()
    for (alias in order) {
        if (alias != "mb" && alias != "фв") {
            entries.add(AliasEntry(alias, makes[alias], ""))
        }
    }
    byLongestAlias(entries)
}()

let MODEL_TABLE: Array<AliasEntry> = {
    =>
    let entries = ArrayList<AliasEntry>()
    for ((make, model, aliases) in MODEL_ALIASES) {
        for (alias in aliases) {
            entries.add(AliasEntry(ruLower(alias), make, model))
        }
    }
    byLongestAlias(entries)
}()

func stripChars(text: String, chars: String): String {
    String(text.toRuneArray() |> filter { rune: Rune => !chars.contains(String(rune)) } |> collectArray)
}

public func parseVehicleMention(text: String): ?VehicleMention {
    let source = squeezeSpaces(text)
    if (source == "") {
        return None
    }
    let haystack = lowerRunes(source)
    let mention = VehicleMention()
    let spans = ArrayList<String>()
    let chassis = readChassis(source)
    if (let Some((entry, code, span)) <- chassis) {
        mention.make = entry.make
        mention.model = entry.model
        mention.chassis = code
        spans.add(span)
    }
    for (entry in (if (chassis.isSome()) { Array<AliasEntry>() } else { MODEL_TABLE })) {
        if (let Some((start, end)) <- findAlias(haystack, entry.alias)) {
            mention.make = entry.make
            mention.model = entry.model
            spans.add(String(haystack[start..end]))
            break
        }
    }
    for (entry in (if (chassis.isSome()) { Array<AliasEntry>() } else { MAKE_TABLE })) {
        if (let Some((start, end)) <- findAlias(haystack, entry.alias)) {
            if (mention.make != "" && mention.make != entry.make) {
                mention.model = ""
            }
            mention.make = entry.make
            spans.add(String(haystack[start..end]))
            if (mention.model == "") {
                let after = String(source.toRuneArray()[end..]).trimAscii()
                let picked = ArrayList<String>()
                for (token in after.split(" ", removeEmpty: true) |> flatMap { piece: String => piece.split(",", removeEmpty: true) } |>
                    flatMap { piece: String => piece.split(";", removeEmpty: true) }) {
                    let clean = stripChars(token, MODEL_TOKEN_STRIP)
                    let lowered = ruLower(clean)
                    let tokenRunes = clean.toRuneArray()
                    if (clean == "" || NOT_MODEL.contains(lowered) || readYear(clean).isSome() ||
                        displacementSpan(lowerRunes(clean), 0).isSome() || readVin(clean).isSome() || namesPart(clean) ||
                        phraseText(clean, POSITION_FRONT, boundaryAfter: false).isSome() ||
                        phraseText(clean, POSITION_REAR, boundaryAfter: false).isSome() ||
                        !(tokenRunes |> all { rune: Rune => isWordRune(rune) || rune == r'-' }) || tokenRunes.size > MAX_MODEL_TOKEN) {
                        break
                    }
                    picked.add(clean)
                    if (picked.size == MAX_MODEL_TOKENS || (tokenRunes |> any { rune: Rune => isDigitRune(rune) })) {
                        break
                    }
                }
                if (!picked.isEmpty()) {
                    mention.model = String.join(picked.toArray(), delimiter: " ")
                    spans.add(mention.model)
                }
            }
            break
        }
    }
    if (mention.make == "" && mention.model == "") {
        return None
    }
    mention.year = readYear(source)
    mention.engine = readDisplacement(source) ?? ""
    mention.ambiguous = if (mention.make != "" && mention.model == "") { "make_only" } else { "" }
    mention.span = String.join(spans.toArray(), delimiter: " ")
    mention.generation = readGeneration(source)
    mention
}

func readPosition(text: String, into: PartModifiers): Unit {
    if (let Some(word) <- phraseText(text, POSITION_FRONT, boundaryAfter: false)) {
        into.position = "front"
        into.positionWord = word
    } else if (let Some(word) <- phraseText(text, POSITION_REAR, boundaryAfter: false)) {
        into.position = "rear"
        into.positionWord = word
    }
}

func readSide(text: String, into: PartModifiers): Unit {
    if (let Some(word) <- phraseText(text, SIDE_BOTH)) {
        if (findPhrase(lowerRunes(text.trimAscii()), STARTS_WITH_PAIR, boundaryAfter: false, anchored: true).isNone()) {
            into.side = "both"
            into.sideWord = word
            return
        }
    }
    let left = phraseText(text, SIDE_LEFT)
    let right = phraseText(text, SIDE_RIGHT)
    if (left.isSome() && right.isSome()) {
        into.side = "both"
        into.sideWord = "левая и правая"
    } else if (let Some(word) <- left) {
        into.side = "left"
        into.sideWord = word
    } else if (let Some(word) <- right) {
        into.side = "right"
        into.sideWord = word
    }
}

public func readModifiers(text: String): PartModifiers {
    let value = squeezeSpaces(text)
    let modifiers = PartModifiers()
    if (let Some((_, _, quantity)) <- quantitySpan(lowerRunes(value), 0)) {
        modifiers.quantity = quantity
    }
    readPosition(value, modifiers)
    readSide(value, modifiers)
    modifiers
}

public func namesPart(text: String): Bool {
    let runes = lowerRunes(text)
    for (start in 0..runes.size) {
        if (wordStart(runes, start) && (PART_STEMS |> any { stem: String => runesAt(runes, start, stem.toRuneArray()) })) {
            return true
        }
    }
    false
}

func skipSpaces(runes: Array<Rune>, from: Int64): Int64 {
    var at = from
    while (at < runes.size && runes[at].isWhiteSpace()) {
        at++
    }
    at
}

func isListPunctuation(rune: Rune): Bool {
    rune == r'\n' || rune == r';' || rune == r','
}

func chunkSeparatorEnd(runes: Array<Rune>, lowered: Array<Rune>, at: Int64): ?Int64 {
    if (isListPunctuation(runes[at])) {
        var end = at
        while (end < runes.size && isListPunctuation(runes[end])) {
            end++
        }
        return end
    }
    if (runes[at].isWhiteSpace()) {
        let wordAt = skipSpaces(runes, at)
        for (words in CONNECTORS) {
            let end = matchPhrase(lowered, wordAt, words)
            if (end > wordAt && end < runes.size && runes[end].isWhiteSpace()) {
                return skipSpaces(runes, end)
            }
        }
    }
    let digitsAt = skipSpaces(runes, at)
    var digitsEnd = digitsAt
    while (digitsEnd < runes.size && isDigitRune(runes[digitsEnd])) {
        digitsEnd++
    }
    if (digitsEnd > digitsAt && digitsEnd + 1 < runes.size && (runes[digitsEnd] == r')' || runes[digitsEnd] == r'.') &&
        runes[digitsEnd + 1].isWhiteSpace()) {
        return skipSpaces(runes, digitsEnd + 1)
    }
    None
}

func splitChunks(body: String): Array<String> {
    let runes = body.toRuneArray()
    let lowered = lowerRunes(body)
    let chunks = ArrayList<String>()
    var chunkStart = 0
    var at = 0
    while (at < runes.size) {
        if (let Some(resume) <- chunkSeparatorEnd(runes, lowered, at)) {
            chunks.add(String(runes[chunkStart..at]))
            chunkStart = resume
            at = resume
        } else {
            at++
        }
    }
    chunks.add(String(runes[chunkStart..]))
    chunks.toArray() |> map { chunk: String => squeezeSpaces(chunk) } |> filter { chunk: String => chunk != "" } |> collectArray
}

func squeezeKeepingLines(text: String): String {
    String.join(text.split("\n") |> map { line: String => squeezeSpaces(line) } |> collectArray, delimiter: "\n").trimAscii()
}

func withListScope(parts: Array<VehiclePart>, text: String): Array<VehiclePart> {
    if (parts.size < 2) {
        return parts
    }
    let scope = readListScope(text) ?? return parts
    parts |> map { part: VehiclePart =>
        let next = part.copy()
        next.name = stripScopeQuantifier(part.name)
        if (scope.position != "" && (part.position == "" || part.position == scope.position)) {
            next.position = scope.position
            next.positionWord = scopeAdjective(scope.position, next.name)
        }
        if (scope.side != "" && (part.side == "" || part.side == scope.side)) {
            next.side = scope.side
            next.sideWord = scopeAdjective(scope.side, next.name)
        }
        next
    } |> collectArray
}

public func parsePartRequests(text: String, vehicleSpan!: String = ""): Array<VehiclePart> {
    var body = squeezeKeepingLines(text)
    if (body == "") {
        return []
    }
    if (let Some(span) <- vinRunSpan(body.toRuneArray())) {
        body = spliceSpace(body, span)
    }
    for (piece in vehicleSpan.split(" ", removeEmpty: true)) {
        if (let Some(span) <- findAlias(lowerRunes(body), piece, suffixes: SPAN_SUFFIXES)) {
            body = spliceSpace(body, span)
        }
    }
    body = removeSpans(body, yearSpan)
    body = removeSpans(body, shortYearSpan)
    body = removePhrases(body, GENERATION_PRE)
    body = removePhrases(body, GENERATION_POST)
    body = removeSpans(body, displacementSpan)
    body = removeSpans(body, litresSpan)
    body = removePhrases(body, BOTH_SIDES_SPELLED, replacement: " обе ")
    let parts = ArrayList<VehiclePart>()
    for (rawChunk in splitChunks(body)) {
        let chunk = applyPartSlang(rawChunk)
        if (!namesPart(chunk)) {
            continue
        }
        let modifiers = readModifiers(chunk)
        var name = removePhrases(chunk, POSITION_FRONT, all: false, boundaryAfter: false)
        name = removePhrases(name, POSITION_REAR, all: false, boundaryAfter: false)
        if (let Some((start, end, _)) <- quantitySpan(lowerRunes(name), 0)) {
            name = spliceSpace(name, (start, end))
        }
        name = removePhrases(name, SIDE_WORDS)
        name = removePhrases(name, FILLER)
        name = squeezeSpaces(String(name.toRuneArray() |> map { rune: Rune =>
            if (NAME_STRIP.contains(String(rune))) { r' ' } else { rune }
        } |> collectArray))
        if (name == "" || !namesPart(name)) {
            continue
        }
        let part = VehiclePart()
        part.name = ruLower(name)
        part.position = modifiers.position
        part.positionWord = modifiers.positionWord
        part.side = modifiers.side
        part.sideWord = modifiers.sideWord
        part.quantity = modifiers.quantity
        parts.add(part)
    }
    withListScope(parts.toArray(), text)
}

public func readReplyIntent(text: String): String {
    let runes = squeezeSpaces(text).toRuneArray()
    var lead = 0
    while (lead < runes.size && READ_REPLY_LEAD.contains(String(runes[lead]))) {
        lead++
    }
    let value = lowerRunes(String(runes[lead..]))
    if (value.isEmpty()) {
        return ""
    }
    if (findPhrase(value, CANCEL, anchored: true).isSome()) {
        "cancel"
    } else if (findPhrase(value, NO_VIN, boundaryAfter: false).isSome()) {
        "no_vin"
    } else if (findPhrase(value, WANTS_VIN, boundaryAfter: false).isSome()) {
        "enter_vin"
    } else if (findPhrase(value, WANTS_PHOTO, boundaryAfter: false).isSome()) {
        "send_photo"
    } else if (findPhrase(value, REPLY_NO, anchored: true).isSome()) {
        "no"
    } else if (findPhrase(value, REPLY_YES, anchored: true).isSome()) {
        "yes"
    } else {
        ""
    }
}

func squashed(text: String): String {
    String(lowerRunes(text) |> filter { rune: Rune => isWordRune(rune) } |> collectArray)
}

public func sameVehicleMake(a: String, b: String): Bool {
    a != "" && b != "" && squashed(a) == squashed(b)
}

public func sameVehicleModel(a: String, b: String): Bool {
    let x = squashed(a)
    let y = squashed(b)
    x != "" && y != "" && (x == y || x.startsWith(y) || y.startsWith(x))
}

public func describeVehicle(make: String, model: String, year: ?Int64, engine: String): String {
    let named = [make, model] |> filter { piece: String => piece != "" } |> collectArray
    let title = if (named.isEmpty()) { "автомобиль" } else { String.join(named, delimiter: " ") }
    let extra = ArrayList<String>()
    if (let Some(value) <- year) {
        extra.add(value.toString())
    }
    if (engine != "") {
        extra.add(engine.replace(",", "."))
    }
    if (extra.isEmpty()) { title } else { "${title} ${String.join(extra.toArray(), delimiter: ", ")}" }
}

public func partQueryText(part: VehiclePart): String {
    let position = if (part.positionWord != "") {
        part.positionWord
    } else if (part.position == "front") {
        "передние"
    } else if (part.position == "rear") {
        "задние"
    } else {
        ""
    }
    let side = if (part.sideWord != "") {
        part.sideWord
    } else if (part.side == "left") {
        "левая"
    } else if (part.side == "right") {
        "правая"
    } else if (part.side == "both") {
        "левая и правая"
    } else {
        ""
    }
    let quantity = if (part.quantity > 0) { "${part.quantity} шт" } else { "" }
    squeezeSpaces(String.join([part.name, position, side, quantity] |> filter { piece: String => piece != "" } |> collectArray,
        delimiter: " "))
}

public func partsSummary(parts: Array<VehiclePart>): String {
    let list = parts |> map { part: VehiclePart => partQueryText(part) } |> filter { text: String => text != "" } |> collectArray
    if (list.isEmpty()) {
        return "нужные запчасти"
    }
    String.join(list |> map { item: String => "«${item}»" } |> collectArray, delimiter: ", ")
}

public func modelKeysFor(make: String, model: String): Array<String> {
    if (model == "") {
        return []
    }
    let keys = ArrayList<String>([model])
    for (entry in MODEL_TABLE) {
        if (entry.make == make && sameVehicleModel(entry.model, model) && !keys.contains(entry.alias)) {
            keys.add(entry.alias)
        }
    }
    keys.toArray()
}
