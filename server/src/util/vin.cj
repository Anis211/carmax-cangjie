package carmax_server.util

import std.collection.*
import std.unicode.*

public const VIN_LENGTH = 17

func isVinChar(c: Rune): Bool {
    (c >= r'A' && c <= r'Z' && c != r'I' && c != r'O' && c != r'Q') || (c >= r'0' && c <= r'9')
}

public func normalizeVin(raw: String): ?String {
    let vin = raw.trimAscii().toAsciiUpper()
    if (vin.size == VIN_LENGTH && (vin.toRuneArray() |> all(isVinChar))) {
        vin
    } else {
        None
    }
}

public func extractVin(text: String): ?String {
    let runes = text.toRuneArray()
    var start = 0
    while (start < runes.size) {
        var end = start
        while (end < runes.size && (runes[end].isLetter() || runes[end].isNumber())) {
            end++
        }
        if (end - start == VIN_LENGTH && (runes[start..end] |> all(isVinChar))) {
            return String(runes[start..end])
        }
        start = end + 1
    }
    None
}

public func stripVinTokens(text: String): String {
    let runes = text.toRuneArray()
    let kept = StringBuilder()
    var start = 0
    while (start < runes.size) {
        var end = start
        while (end < runes.size && (runes[end].isLetter() || runes[end].isNumber())) {
            end++
        }
        if (end > start) {
            if (end - start == VIN_LENGTH && (runes[start..end] |> all(isVinChar))) {
                kept.append(r' ')
            } else {
                kept.append(String(runes[start..end]))
            }
        }
        if (end < runes.size) {
            kept.append(runes[end])
        }
        start = end + 1
    }
    let lines = kept.toString().split("\n") |> map { line: String =>
        String.join(line.split(" ", removeEmpty: true), delimiter: " ")
    } |> collectArray
    String.join(lines, delimiter: "\n").trimAscii()
}
