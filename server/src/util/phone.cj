package carmax_server.util

import std.collection.*

const NATIONAL_DIGITS = 10
const MIN_INTERNATIONAL_DIGITS = 8
const MAX_INTERNATIONAL_DIGITS = 15
const ZONE_CODES_OF_PLUS_SEVEN = "346789"

public func normalizePhone(input: String): ?String {
    let raw = input.trimAscii()
    let digits = String(raw.toRuneArray() |> filter { c: Rune => c.isAsciiNumber() } |> collectArray)
    if (raw.startsWith("+")) {
        return international(digits)
    }
    if (digits.size == NATIONAL_DIGITS + 1 && (digits.startsWith("8") || digits.startsWith("7"))) {
        return plusSeven(digits[1..])
    }
    if (digits.size == NATIONAL_DIGITS) {
        return plusSeven(digits)
    }
    international(digits)
}

func plusSeven(national: String): ?String {
    if (national.size == NATIONAL_DIGITS && ZONE_CODES_OF_PLUS_SEVEN.contains(national[0..1])) {
        "+7${national}"
    } else {
        None
    }
}

func international(digits: String): ?String {
    if (digits.startsWith("7")) {
        return plusSeven(digits[1..])
    }
    if (digits.size >= MIN_INTERNATIONAL_DIGITS && digits.size <= MAX_INTERNATIONAL_DIGITS && !digits.startsWith("0")) {
        "+${digits}"
    } else {
        None
    }
}
