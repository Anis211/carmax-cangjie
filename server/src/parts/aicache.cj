package carmax_server.parts

import std.convert.*
import std.env.*
import std.unicode.*
import stdx.encoding.json.*
import carmax_server.storage.*

const DEFAULT_AI_CACHE_SECONDS = 30 * 24 * 60 * 60

public func readAiCache(db: Db, key: String): ?JsonObject {
    try {
        match (db.json("select value::text from ai_cache where key = $1 and expires_at > now()", [key])) {
            case found: JsonObject => found
            case _ => None
        }
    } catch (e: PgError) {
        println("[AiCache] read failed: ${e.message}")
        None
    }
}

public func writeAiCache(db: Db, key: String, value: JsonObject, ttlVariable!: String = "GEMINI_OEM_CACHE_TTL_SECONDS",
    defaultSeconds!: Int64 = DEFAULT_AI_CACHE_SECONDS): Unit {
    let seconds = match (Int64.tryParse(getVariable(ttlVariable) ?? "")) {
        case Some(configured) where configured > 0 => configured
        case _ => defaultSeconds
    }
    try {
        db.query("insert into ai_cache (key, value, expires_at) values ($1, $2::jsonb, now() + make_interval(secs => $3::int)) " +
            "on conflict (key) do update set value = excluded.value, expires_at = excluded.expires_at", [key, value.toString(), seconds.toString()])
        db.query("delete from ai_cache where expires_at < now()", [])
    } catch (e: PgError) {
        println("[AiCache] write failed: ${e.message}")
    }
}

public func freeText(value: String): String {
    cleanText(value).toLower()
}

public func dropAiCache(db: Db, key: String): Unit {
    try {
        db.query("delete from ai_cache where key = $1", [key])
    } catch (e: PgError) {
        println("[AiCache] drop failed: ${e.message}")
    }
}
