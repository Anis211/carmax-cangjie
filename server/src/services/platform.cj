package carmax_server.services

import std.time.*
import stdx.encoding.json.*
import carmax_server.http.*
import carmax_server.storage.*

const CALENDAR_WINDOW_DAYS = 90
const CALENDAR_MANUAL_DAYS = 5
let DAY = Duration.hour * 24

public func topUpCalendar(db: Db, days: Int64): Unit {
    db.query("insert into calendar (date) select current_date + n from generate_series(0, $1::int - 1) n " +
        "on conflict (date) do nothing", [days.toString()])
}

public func startCalendarTopUp(db: Db): Unit {
    spawn {
        while (true) {
            try {
                topUpCalendar(db, CALENDAR_WINDOW_DAYS)
            } catch (e: Exception) {
                eprintln("calendar top-up failed: ${e.message}")
            }
            sleep(DAY)
        }
    }
}

public class Platform {
    let db: Db
    let auth: Auth

    public init(db: Db, auth: Auth) {
        this.db = db
        this.auth = auth
    }

    public func register(router: Router): Unit {
        router.post("/api/add", { request =>
            let session = auth.session(request) ?? throw ApiError(401, "Authentication required")
            if (!session.admin) {
                throw ApiError(403, "Admin key required")
            }
            topUpCalendar(db, CALENDAR_MANUAL_DAYS)
            ok()
        })
        router.get("/api/health/db", { _ =>
            let now = DateTime.now().toString()
            try {
                db.query("select 1::text", [])
                ok(jsonOf([("status", JsonString("ok")), ("database", JsonString("postgresql")),
                    ("health_check", JsonInt(1)), ("timestamp", JsonString(now))]))
            } catch (e: Exception) {
                fail(503, e.message, data: jsonOf([("status", JsonString("error")),
                    ("database", JsonString("postgresql")), ("timestamp", JsonString(now))]))
            }
        })
    }
}
