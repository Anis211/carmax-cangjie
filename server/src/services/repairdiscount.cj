package carmax_server.services

import std.collection.*
import std.regex.*
import std.unicode.*
import stdx.crypto.crypto.*
import stdx.encoding.hex.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.parts.*
import carmax_server.storage.*
import carmax_server.util.*

public const PROMPT_REPAIR_DISCOUNT = "repair_discount"
public const REPAIR_DISCOUNT_YES = "repair_yes"
public const REPAIR_DISCOUNT_NO = "repair_no"
const NONCE_BYTES: Int32 = 8
let YES_REPLY = Regex("^(?:да|ага|угу|конечно|давайте|давай|хорошо|окей|ок|lf|yes|yep|yeah|sure|okay|ok)(?!${LETTER}|\\d)")
let NO_REPLY = Regex("^(?:нет|неа|не\\s+надо|не\\s+нужно|не\\s+буду|ytn|no|nope)(?!${LETTER}|\\d)")
const MAX_BOTCHED_REPLY_CHARS = 12
const MAX_BOTCHED_REPLY_WORDS = 2
let REPLY_LEAD = Regex("^(?:\\s|,|\\.|!)+")

public class RepairDiscountPrompt {
    public RepairDiscountPrompt(public let status: String, public let percent: Float64, public let nonce: ?String,
        public let parkedQuery: ?String) {}
}

public func readRepairDiscountPrompt(db: Db, chatRowId: Int64): RepairDiscountPrompt {
    match (db.json("select jsonb_build_object('status', repair_discount_status, 'percent', repair_discount_percent, " +
        "'nonce', repair_discount_nonce, 'parked', repair_discount_parked_query)::text from chats where id = $1",
        [chatRowId.toString()])) {
        case row: JsonObject => RepairDiscountPrompt(jsonText(row, "status"), number(row, "percent"),
            nonEmptyText(jsonText(row, "nonce")), nonEmptyText(jsonText(row, "parked")))
        case _ => RepairDiscountPrompt("unasked", 0.0, None, None)
    }
}

func nonEmptyText(value: String): ?String {
    if (value == "") { None } else { value }
}

public func openRepairDiscountPrompt(db: Db, chatRowId: Int64, parkedQuery: String): ?String {
    let nonce = toHexString(SecureRandom().nextBytes(NONCE_BYTES))
    let opened = db.query("update chats set repair_discount_status = 'asked', repair_discount_nonce = $2, " +
        "repair_discount_parked_query = nullif($3, ''), updated_at = now() where id = $1 and repair_discount_status = 'unasked' " +
        "returning repair_discount_nonce", [chatRowId.toString(), nonce, parkedQuery])
    if (opened.isEmpty()) { None } else { nonce }
}

public func answerRepairDiscountPrompt(db: Db, chatRowId: Int64, answer: String, nonce!: ?String = None): ??String {
    let settled = db.json("with held as (select id, repair_discount_parked_query as parked from chats where id = $1 " +
        "and repair_discount_status = 'asked' and ($4::text is null or repair_discount_nonce = $4) for update) " +
        "update chats c set repair_discount_status = case when $2 = 'accepted' then 'accepted' else 'declined' end, " +
        "repair_discount_percent = case when $2 = 'accepted' then $3::numeric else 0 end, " +
        "repair_discount_answered_at = now(), repair_discount_nonce = null, repair_discount_parked_query = null, " +
        "updated_at = now() from held where c.id = held.id returning jsonb_build_object('parked', held.parked)::text",
        [chatRowId.toString(), answer, REPAIR_DISCOUNT_PERCENT.toString(), nonce])
    match (settled) {
        case row: JsonObject => Some(nonEmptyText(jsonText(row, "parked")))
        case _ => None
    }
}

public func readChatRepairDiscount(db: Db, chatRowId: Int64): Float64 {
    let prompt = readRepairDiscountPrompt(db, chatRowId)
    if (prompt.status == "accepted") { prompt.percent } else { 0.0 }
}

public func readYesNoReply(text: String): ?String {
    var value = text.trimAscii().toLower()
    if (let Some(m) <- REPLY_LEAD.find(value)) {
        value = value[m.matchPosition().end..]
    }
    if (value == "") {
        None
    } else if (NO_REPLY.find(value).isSome()) {
        "declined"
    } else if (YES_REPLY.find(value).isSome()) {
        "accepted"
    } else {
        None
    }
}

public func looksLikeBotchedReply(text: String): Bool {
    let value = text.trimAscii()
    value == "" || (value.toRuneArray().size <= MAX_BOTCHED_REPLY_CHARS &&
        value.split(" ", removeEmpty: true).size <= MAX_BOTCHED_REPLY_WORDS)
}

public func parseRepairDiscountAnswer(optionId: String): ?String {
    match (optionId.trimAscii()) {
        case "repair_yes" => "accepted"
        case "repair_no" => "declined"
        case _ => None
    }
}

public func repairDiscountQuestion(partQuery: String): String {
    let part = partQuery.trimAscii()
    let subject = if (part == "") { "нужную деталь" } else { "«${part}»" }
    "Прежде чем искать ${subject} — ремонт будете делать у нас в сервисе? Он прямо через дорогу от магазина, и на детали, " +
        "купленные у нас, в этом случае действует скидка ${Int64(REPAIR_DISCOUNT_PERCENT)}%. " +
        "Ответьте «да» или «нет» — и я сразу подберу деталь."
}

public func repairDiscountPromptPayload(text: String, nonce: String): JsonObject {
    jsonOf([("kind", JsonString(PROMPT_REPAIR_DISCOUNT)), ("nonce", JsonString(nonce)), ("text", JsonString(text)),
        ("options", JsonArray([jsonOf([("id", JsonString(REPAIR_DISCOUNT_YES)), ("label", JsonString("Да, ремонт у вас"))]),
            jsonOf([("id", JsonString(REPAIR_DISCOUNT_NO)), ("label", JsonString("Нет, только запчасть"))])]))])
}

public func settleRepairDiscountReply(db: Db, chatRowId: Int64, reply: String,
    readWithJev!: (String, String) -> ?String = { question: String, said: String => jevYesNoReply(question, said) }): ?(String, ?String) {
    let outstanding = readRepairDiscountPrompt(db, chatRowId)
    if (outstanding.status != "asked") {
        return None
    }
    let typed = readYesNoReply(reply)
    let answer = if (let Some(found) <- typed) {
        found
    } else if (reply.trimAscii() == "") {
        return None
    } else {
        readWithJev(repairDiscountQuestion(outstanding.parkedQuery ?? ""), reply) ?? return None
    }
    let parked = answerRepairDiscountPrompt(db, chatRowId, answer, nonce: outstanding.nonce) ?? return None
    (answer, parked)
}
