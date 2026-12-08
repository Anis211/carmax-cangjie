package carmax_server.parts

import std.unicode.*
import carmax_server.util.*

public const OTHER_COUNTRY_LABEL = "Другие"

public func normalizeBrandKey(value: String): String {
    String.join(letterRuns(value.toLower().replace("ё", "е"), digits: true), delimiter: "")
}
