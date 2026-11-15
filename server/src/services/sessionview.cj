package carmax_server.services

import std.collection.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.util.*

let DELIVERED_PARTS = ["received", "installed"]

public func withSessionProgress(session: JsonObject): JsonObject {
    let ended = jsonText(session, "status") == "ended"
    let works = jsonObjects(session.get("works"))
    let current: ?String = if (ended) { None } else { firstWorkId(works, "in-progress", None) }
    let next: ?String = if (ended) { None } else { firstWorkId(works, "appointed", current) }
    let completed = works |> filter { work: JsonObject => jsonText(work, "status") == "completed" } |> count
    for (work in works) {
        work.put("stage", JsonString(workStage(work, current, next)))
    }
    session.put("process", jsonOf([("total", JsonInt(works.size)), ("completed", JsonInt(completed)),
        ("remaining", JsonInt(works.size - completed)), ("current_work_id", optionalText(current)),
        ("next_work_id", optionalText(next))]))
    session.put("next_step", JsonString(nextStep(ended, works, jsonObjects(session.get("unassigned_parts")))))
    session.put("totals", sessionTotals(works, jsonObjects(session.get("unassigned_parts"))))
    session
}

func firstWorkId(works: ArrayList<JsonObject>, status: String, skip: ?String): ?String {
    for (work in works) {
        if (jsonText(work, "status") == status && Some(jsonText(work, "id")) != skip) {
            return jsonText(work, "id")
        }
    }
    None
}

func workStage(work: JsonObject, current: ?String, next: ?String): String {
    let id = Some(jsonText(work, "id"))
    if (jsonText(work, "status") == "completed") {
        "done"
    } else if (id == current) {
        "current"
    } else if (id == next) {
        "next"
    } else {
        "queued"
    }
}

func nextStep(ended: Bool, works: ArrayList<JsonObject>, unassigned: ArrayList<JsonObject>): String {
    if (ended) {
        return "Выдача автомобиля или дальнейшие рекомендации"
    }
    for ((status, verb, fallback) in [("in-progress", "Завершить", "текущая работа"),
        ("appointed", "Начать", "следующая работа")]) {
        for (work in works) {
            if (jsonText(work, "status") == status) {
                return "${verb}: ${nonEmpty(jsonText(work, "name"), fallback)}"
            }
        }
    }
    let parts = ArrayList<JsonObject>(unassigned)
    for (work in works) {
        parts.add(all: jsonObjects(work.get("parts")))
    }
    for (part in parts) {
        if (!DELIVERED_PARTS.contains(jsonText(part, "status"))) {
            return "Получить: ${nonEmpty(jsonText(part, "name"), "необходимая запчасть")}"
        }
    }
    if (works.isEmpty()) { "Диагностика и план ремонта" } else { "Финальная проверка и сверка оплаты" }
}

func sessionTotals(works: ArrayList<JsonObject>, unassigned: ArrayList<JsonObject>): JsonObject {
    var repair = 0.0
    var parts = 0.0
    var pending = 0
    for (work in works) {
        if (jsonText(work, "cost_status") == "pending") {
            pending++
        } else {
            repair += number(work, "cost")
        }
        for (part in jsonObjects(work.get("parts"))) {
            if (jsonText(part, "price_status") == "pending") {
                pending++
            } else {
                parts += number(part, "price")
            }
        }
    }
    for (part in unassigned) {
        parts += number(part, "price")
    }
    jsonOf([("repair", JsonFloat(repair)), ("parts", JsonFloat(parts)), ("total", JsonFloat(repair + parts)),
        ("pending_lines", JsonInt(pending)), ("all_final", JsonBool(pending == 0))])
}

func optionalText(value: ?String): JsonValue {
    value.map { text => JsonString(text) } ?? JsonNull()
}

func nonEmpty(value: String, fallback: String): String {
    if (value == "") { fallback } else { value }
}
