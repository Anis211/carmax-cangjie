package carmax_server.services

import std.collection.*
import std.convert.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*
import carmax_server.util.*

const MIN_SUBMISSION_KEY = 8
const MAX_SUBMISSION_KEY = 128
const MAX_ID_DIGITS = 10
const MAX_PAGE_SIZE = 100

public func workspaceError(status: UInt16, code: String, message: String, details!: ?JsonValue = None): ApiError {
    let data = jsonOf([("code", JsonString(code))])
    if (let Some(value) <- details) {
        data.put("details", value)
    }
    ApiError(status, message, data: data)
}

func isSubmissionRune(c: Rune): Bool {
    c.isAsciiLetter() || c.isAsciiNumber() || c == r'_' || c == r'-'
}

public func isSubmissionKey(value: String): Bool {
    value.size >= MIN_SUBMISSION_KEY && value.size <= MAX_SUBMISSION_KEY && (value.toRuneArray() |> all(isSubmissionRune))
}

public func positiveId(text: String): ?Int64 {
    if (text.size == 0 || text.size > MAX_ID_DIGITS || text.startsWith("0") ||
        !(text.toRuneArray() |> all { c: Rune => c.isAsciiNumber() })) {
        return None
    }
    Int64.tryParse(text)
}

public func pageLimit(request: Request, fallback: Int64): Int64 {
    match (Int64.tryParse(request.query("limit") ?? "")) {
        case Some(value) where value > 0 => min(value, MAX_PAGE_SIZE)
        case _ => fallback
    }
}

public func pageOffset(request: Request): Int64 {
    max(Int64.tryParse(request.query("offset") ?? "") ?? 0, 0)
}

public func adminActor(session: Session): String {
    session.user.phone ?? session.user.email ?? "admin:${session.user.id}"
}

public class SqlParams {
    public let values = ArrayList<?String>()

    public init(first: Array<?String>) {
        values.add(all: first)
    }

    public func bind(value: String): String {
        values.add(value)
        "$${values.size}"
    }

    public func array(): Array<?String> {
        values.toArray()
    }
}

public struct AuditedMutation {
    public AuditedMutation(public let actor: String, public let action: String, public let entityType: String,
        public let submissionKey: String, public let request: JsonObject) {}
}

public func runAudited(db: Db, meta: AuditedMutation, mutate: () -> (String, JsonValue)): (Bool, JsonValue) {
    if (!isSubmissionKey(meta.submissionKey)) {
        throw workspaceError(400, "invalid_submission_key", "Invalid submission key")
    }
    db.transaction<(Bool, JsonValue)> {
        let inserted = db.query("insert into admin_audit_log (actor_phone, action, entity_type, submission_key, request) " +
            "values ($1, $2, $3, $4, $5::jsonb) on conflict (action, submission_key) do nothing returning id::text",
            [meta.actor, meta.action, meta.entityType, meta.submissionKey, meta.request.toString()])
        if (inserted.isEmpty()) {
            (true, db.json("select coalesce(result, 'null'::jsonb)::text from admin_audit_log where action = $1 " +
                "and submission_key = $2", [meta.action, meta.submissionKey]))
        } else {
            let (entityId, result) = mutate()
            db.query("update admin_audit_log set entity_id = $2, result = $3::jsonb where id = $1::int",
                [inserted[0], entityId, result.toString()])
            (false, result)
        }
    }
}
