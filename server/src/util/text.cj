package carmax_server.util

import std.collection.*
import std.math.*

const CYRILLIC_LOOKALIKES = "АAаAВBвBЕEеEКKкKМMмMНHнHОOоOРPрPСCсCТTтTУYуYХXхX"
const NO_BREAK_SPACE = "\u{A0}"
const TENGE = "₸"
const THOUSAND = 1000
const MIN_ARTICLE_LENGTH = 5
const MAX_ARTICLE_LENGTH = 25

func latinLookalike(c: Rune): ?Rune {
    let pairs = CYRILLIC_LOOKALIKES.toRuneArray()
    var i = 0
    while (i < pairs.size) {
        if (pairs[i] == c) {
            return pairs[i + 1]
        }
        i += 2
    }
    None
}

extend String {
    public func normalizeArticle(): String {
        let result = StringBuilder()
        for (c in this.toRuneArray()) {
            let latin = latinLookalike(c) ?? c
            if (latin.isAsciiLetter() || latin.isAsciiNumber()) {
                result.append(latin.toAsciiUpperCase())
            }
        }
        result.toString()
    }
}


public func normalizeArticle(raw: String): String {
    raw.normalizeArticle()
}

public func groupThousands(whole: Int64): String {
    if (whole < THOUSAND) {
        return whole.toString()
    }
    let rest = (whole % THOUSAND).toString().padStart(3, padding: "0")
    "${groupThousands(whole / THOUSAND)}${NO_BREAK_SPACE}${rest}"
}

public func wholeTenge(amount: Float64): String {
    "${groupThousands(Int64(round(max(0.0, amount))))}${NO_BREAK_SPACE}${TENGE}"
}

public func ruPlural(count: Int64, one: String, few: String, many: String): String {
    let mod10 = abs(count) % 10
    let mod100 = abs(count) % 100
    if (mod10 == 1 && mod100 != 11) {
        one
    } else if (mod10 >= 2 && mod10 <= 4 && (mod100 < 10 || mod100 >= 20)) {
        few
    } else {
        many
    }
}

public func looksLikeArticle(input: String): Bool {
    let normalized = normalizeArticle(input)
    let words = input.trimAscii().split(" ", removeEmpty: true)
    let interiorWord = words.size > 2 && (words[1..words.size - 1] |> any { word: String =>
        word.toRuneArray() |> all { r: Rune => r.isAsciiLetter() || (r >= r'а' && r <= r'я') || (r >= r'А' && r <= r'Я') }
    })
    normalized.size >= MIN_ARTICLE_LENGTH && normalized.size <= MAX_ARTICLE_LENGTH && (normalized.toRuneArray() |> any { r: Rune => r.isAsciiNumber() }) &&
        !interiorWord
}
