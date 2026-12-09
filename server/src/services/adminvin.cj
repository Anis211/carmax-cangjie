package carmax_server.services

import std.collection.*
import std.convert.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

const VIN_HISTORY_PAGE = 10
const MAX_VIN_HISTORY_PAGE = 100
const MAX_SAVED_TEXT = 200
const MAX_SAVED_ANALOGS = 200

let VIN_GROUPS = "select coalesce(jsonb_agg(g.json order by g.latest desc), '[]')::text from (select v.vin, max(v.created_at) as latest, " +
    "jsonb_build_object('vin', v.vin, 'phone', (array_agg(nullif(v.phone_number, '') order by v.created_at desc) " +
    "filter (where coalesce(v.phone_number, '') <> ''))[1], 'requests', jsonb_agg(jsonb_build_object('id', v.id, " +
    "'part', v.user_part, 'original', jsonb_build_object('name', v.original_name, 'brand', v.original_brand, " +
    "'article', v.original_article), 'analogs', v.analogs, 'createdAt', v.created_at) order by v.created_at desc, v.id desc)) as json " +
    "from vin_records v %WHERE% group by v.vin order by latest desc %PAGE%) g"

public func vinHistory(db: Db, offset: Int64, limit: Int64): JsonValue {
    db.json(VIN_GROUPS.replace("%WHERE%", "").replace("%PAGE%", "limit $2::int offset $1::int"),
        [offset.toString(), limit.toString()])
}

public func vinRecordsOf(db: Db, vin: String): ?JsonObject {
    let groups = db.json(VIN_GROUPS.replace("%WHERE%", "where v.vin = $1").replace("%PAGE%", ""), [vin])
    match (jsonObjects(groups) |> first) {
        case Some(group) => group
        case None => None
    }
}

func savedText(body: JsonObject, key: String): ?String {
    let text = normalizeName(jsonScalar(body.get(key)))
    let runes = text.toRuneArray()
    if (text == "") { None } else { String(runes[0..min(runes.size, MAX_SAVED_TEXT)]) }
}

public func saveVinRecord(db: Db, body: JsonObject): Int64 {
    let vin = normalizeVin(jsonText(body, "vin")) ?? throw workspaceError(400, "invalid_vin", "Укажите VIN из 17 символов")
    let original = objectAt(body.get("original"))
    let analogs = jsonArrayOf(body.get("analogs"))
    if (analogs.size > MAX_SAVED_ANALOGS) {
        throw workspaceError(400, "invalid_request", "Слишком много аналогов")
    }
    let analogJson = JsonArray()
    for (analog in analogs) {
        analogJson.add(analog)
    }
    Int64.parse(db.query("insert into vin_records (vin, phone_number, user_part, original_name, original_brand, original_article, " +
        "analogs) values ($1, coalesce((select phone_number from vin_records where vin = $1 and phone_number <> '' order by " +
        "created_at desc limit 1), ''), $2, $3, $4, $5, $6::jsonb) returning id::text", [vin, savedText(body, "part"),
        savedText(original, "name"), savedText(original, "brand"), savedText(original, "article"), analogJson.toString()])[0]
        .getOrThrow())
}

public class AdminVinRecords {
    public AdminVinRecords(let db: Db, let auth: Auth) {}

    public func register(router: Router): Unit {
        router.get("/api/admin/vin-records", list)
        router.post("/api/admin/vin-records", save)
        router.get("/api/admin/vin-records/:vin", byVin)
        router.patch("/api/admin/vin-records/:vin", changePhone)
        router.delete("/api/admin/vin-records/:vin/:id", remove)
    }

    func vinOf(request: Request): String {
        normalizeVin(request.param("vin")) ?? throw workspaceError(400, "invalid_vin", "Укажите VIN из 17 символов")
    }

    func list(request: Request): Response {
        auth.requireAdmin(request)
        let limit = match (Int64.tryParse(request.query("limit") ?? "")) {
            case Some(value) where value > 0 => min(value, MAX_VIN_HISTORY_PAGE)
            case _ => VIN_HISTORY_PAGE
        }
        ok(jsonOf([("vinData", vinHistory(db, pageOffset(request), limit))]))
    }

    func save(request: Request): Response {
        auth.requireAdmin(request)
        ok(jsonOf([("id", JsonInt(saveVinRecord(db, request.json())))]), status: 201)
    }

    func byVin(request: Request): Response {
        auth.requireAdmin(request)
        ok(jsonOf([("vinData", vinRecordsOf(db, vinOf(request)) ?? throw workspaceError(404, "not_found", "VIN data not found"))]))
    }

    func changePhone(request: Request): Response {
        auth.requireAdmin(request)
        let vin = vinOf(request)
        let phone = normalizePhone(jsonText(request.json(), "phone")) ??
            throw workspaceError(400, "invalid_phone", "Укажите корректный номер телефона")
        if (db.query("update vin_records set phone_number = $2 where vin = $1 returning id::text", [vin, phone]).isEmpty()) {
            throw workspaceError(404, "not_found", "VIN data not found")
        }
        ok(jsonOf([("vin", JsonString(vin)), ("phone", JsonString(phone))]))
    }

    func remove(request: Request): Response {
        auth.requireAdmin(request)
        let vin = vinOf(request)
        let id = positiveId(request.param("id")) ?? throw workspaceError(404, "not_found", "Result not found")
        if (db.query("delete from vin_records where id = $1::int and vin = $2 returning id::text", [id.toString(), vin]).isEmpty()) {
            throw workspaceError(404, "not_found", "Result not found")
        }
        ok(jsonOf([("deleted", JsonBool(true))]))
    }
}
