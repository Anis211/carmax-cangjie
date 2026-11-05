package carmax_server.util

import std.math.*

const CYRILLIC_LOOKALIKES = "АAаAВBвBЕEеEКKкKМMмMНHнHОOоOРPрPСCсCТTтTУYуYХXхX"
const NO_BREAK_SPACE = "\u{A0}"
const TENGE = "₸"
const UNKNOWN_PRICE = "Цена уточняется"
const THOUSAND = 1000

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

extend Float64 {
    public func formatMoney(): String {
        if (this.isNaN() || this.isInf()) {
            return UNKNOWN_PRICE
        }
        let cents = Int64(round(abs(this) * 100.0))
        let sign = if (this < 0.0 && cents > 0) { "-" } else { "" }
        let fraction = (cents % 100).toString().padStart(2, padding: "0")
        "${sign}${groupThousands(cents / 100)},${fraction}${NO_BREAK_SPACE}${TENGE}"
    }
}

func groupThousands(whole: Int64): String {
    if (whole < THOUSAND) {
        return whole.toString()
    }
    let rest = (whole % THOUSAND).toString().padStart(3, padding: "0")
    "${groupThousands(whole / THOUSAND)}${NO_BREAK_SPACE}${rest}"
}
