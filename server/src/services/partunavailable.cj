package carmax_server.services

import std.collection.*
import std.convert.*
import std.regex.*
import stdx.encoding.json.*
import carmax_server.util.*

public let PART_UNAVAILABLE_QUESTION = "Что делаем с этой позицией?"
public let PART_SKIP_REPLY = "Эта деталь не нужна"
public let PART_ORIGINAL_REPLY = "Заказать оригинал"
public let SPECIAL_ORDER_PRICE_NOTE = "цену и срок поставки подтвердит менеджер"
const MAX_UNAVAILABLE_NAME = 120
const MAX_UNAVAILABLE_OEM = 40
let PART_UNAVAILABLE_TAG = Regex("\\[SYSTEM_META:\\s*part_unavailable=\"[0-9a-f]*\"\\]")
let SKIP_REPLY = Regex("^(?:не\\s+надо|не\\s+нужн${LETTER}*|ненадо|нет|неа|не\\s+буду|пропуст${LETTER}*|дальше|далее|" +
    "следующ${LETTER}*|переходи${LETTER}*|давай${LETTER}*\\s+дальше|отмен${LETTER}*|убер${LETTER}*|без\\s+не(?:е|ё))(?:$|[^a-zа-яё0-9])")
let ORIGINAL_REPLY = Regex("оригинал|под\\s+заказ|закаж|заказать|заказыва")
let NEGATED_REPLY = Regex("^(?:не\\s|нет(?:$|[^a-zа-яё0-9]))")

public class UnavailablePart {
    UnavailablePart(public let name: String, public let oem: String, public let queueItemId: ?Int64) {}
}

public func buildPartUnavailableTag(part: UnavailablePart): String {
    metaTag("part_unavailable", jsonObjectOf([("n", JsonString(clipRunes(part.name, MAX_UNAVAILABLE_NAME))),
        ("o", if (part.oem == "") { JsonNull() } else { JsonString(clipRunes(part.oem, MAX_UNAVAILABLE_OEM)) }),
        ("q", match (part.queueItemId) {
            case Some(id) => JsonInt(id)
            case None => JsonNull()
        })]))
}

public func readPartUnavailableTag(message: String): ?UnavailablePart {
    let value = tagJson(message, PART_UNAVAILABLE_TAG).flatMap { found: JsonValue => found as JsonObject } ?? return None
    let name = jsonText(value, "n").trimAscii()
    if (name == "") {
        return None
    }
    let queueItemId = match (value.get("q")) {
        case Some(id: JsonInt) where id.getValue() > 0 => Some(id.getValue())
        case _ => None<Int64>
    }
    UnavailablePart(name, jsonText(value, "o"), queueItemId)
}

public func classifyPartUnavailableReply(text: String): String {
    var value = text.trimAscii()
    while (value.startsWith(",") || value.startsWith(".") || value.startsWith("!")) {
        value = value[1..].trimAscii()
    }
    if (value == "") {
        return ""
    }
    if (value == PART_SKIP_REPLY) {
        return "skip"
    }
    if (value == PART_ORIGINAL_REPLY) {
        return "original"
    }
    if (value.contains("?")) {
        return ""
    }
    let lowered = lower(value)
    if (ORIGINAL_REPLY.find(lowered).isSome() && NEGATED_REPLY.find(lowered).isNone()) {
        "original"
    } else if (SKIP_REPLY.find(lowered).isSome()) {
        "skip"
    } else {
        ""
    }
}

public func buildPartUnavailableReminder(name: String): String {
    "По позиции «${name.trimAscii()}»: ${PART_UNAVAILABLE_QUESTION} Можно не брать её или заказать оригинал."
}

public func specialOrderCartItem(name: String, oem: String, queueItemId: ?Int64): CartItem {
    let item = CartItem()
    item.queueItemId = queueItemId
    item.partName = "${name.trimAscii()} (оригинал, под заказ)"
    item.brand = "Оригинал"
    item.article = oem
    item.oemNumber = oem
    item.orderQuantity = 1
    item.source = "special_order"
    item.deliveryLabel = "под заказ"
    item
}
