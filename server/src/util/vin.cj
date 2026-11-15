package carmax_server.util

import std.collection.*
import std.time.*
import std.unicode.*

public const VIN_LENGTH = 17
const MODEL_YEAR_POSITION = 9
const MODEL_YEAR_CODES = "ABCDEFGHJKLMNPRSTVWXY123456789"
const FIRST_MODEL_YEAR = 1980
const MODEL_YEAR_CYCLE = 30

let MANUFACTURERS: Array<(String, String)> = [
    ("JTJ", "Lexus"), ("JTH", "Lexus"), ("2T2", "Lexus"), ("JT", "Toyota"), ("4T", "Toyota"), ("5TD", "Toyota"),
    ("KMH", "Hyundai"), ("Z94", "Hyundai"), ("5NP", "Hyundai"), ("KNA", "Kia"), ("KNM", "Kia"), ("XWE", "Kia"),
    ("WVW", "Volkswagen"), ("WVG", "Volkswagen"), ("XW8", "Volkswagen"), ("WAU", "Audi"), ("WBA", "BMW"),
    ("WBS", "BMW"), ("WDB", "Mercedes-Benz"), ("WDD", "Mercedes-Benz"), ("W1K", "Mercedes-Benz"),
    ("JA", "Mitsubishi"), ("JMB", "Mitsubishi"), ("JN", "Nissan"), ("JHM", "Honda"), ("JF", "Subaru"),
    ("JM", "Mazda"), ("XTA", "Lada"), ("VF1", "Renault"), ("X7L", "Renault"), ("VF3", "Peugeot"),
    ("KL", "Chevrolet"), ("XUU", "Chevrolet"), ("1G", "Chevrolet"), ("1F", "Ford"), ("LVV", "Chery"),
    ("LGW", "Haval"), ("LB3", "Geely"), ("YV1", "Volvo"), ("SAL", "Land Rover"), ("TMB", "Skoda")
]

public struct VinInfo {
    public VinInfo(public let vin: String, public let make: ?String, public let year: ?Int64) {}
}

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

public func decodeVin(raw: String): ?VinInfo {
    let vin = normalizeVin(raw) ?? return None
    var make: ?String = None
    for ((prefix, brand) in MANUFACTURERS) {
        if (vin.startsWith(prefix)) {
            make = brand
            break
        }
    }
    VinInfo(vin, make, modelYear(vin[MODEL_YEAR_POSITION..MODEL_YEAR_POSITION + 1]))
}

func modelYear(code: String): ?Int64 {
    let index = MODEL_YEAR_CODES.indexOf(code) ?? return None
    let latestPossible = DateTime.now().year + 1
    var year = FIRST_MODEL_YEAR + index
    while (year + MODEL_YEAR_CYCLE <= latestPossible) {
        year += MODEL_YEAR_CYCLE
    }
    year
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
