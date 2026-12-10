package carmax_server.services

import std.collection.*
import std.collection.concurrent.*
import std.convert.*
import std.sync.*
import std.time.*
import stdx.encoding.json.*
import stdx.net.http.*
import carmax_server.http.*
import carmax_server.storage.*

let HEARTBEAT = Duration.second * 15
const RETRY_MS = 15000
const LISTENER_BACKLOG = 256
public const ACCOUNT_STREAM = "/api/account/events/stream"
public const ADMIN_STREAM = "/api/admin/events/stream"

public let EVENT_TYPES: Array<String> = ["booking.created", "booking.updated", "intake.updated", "order.created",
    "order.updated", "session.updated", "notification.created", "customer.updated", "banner.updated", "story.updated",
    "parts_request.updated"]

public class Events {
    let lock = Mutex()
    let listeners = ArrayList<BlockingQueue<String>>()

    public func publish(kind: String, entityId: Int64, version!: Int64 = 1): Unit {
        if (!EVENT_TYPES.contains(kind)) {
            throw IllegalArgumentException("unknown event type ${kind}")
        }
        let frame = jsonOf([("schemaVersion", JsonInt(1)), ("type", JsonString(kind)), ("entityId", JsonInt(entityId)),
            ("version", JsonInt(version)), ("occurredAt", JsonString(DateTime.now().toString()))]).toString()
        synchronized(lock) {
            for (listener in listeners) {
                listener.tryEnqueue(frame)
            }
        }
    }

    func listen(): BlockingQueue<String> {
        let queue = BlockingQueue<String>(LISTENER_BACKLOG)
        synchronized(lock) { listeners.add(queue) }
        queue
    }

    func forget(queue: BlockingQueue<String>): Unit {
        synchronized(lock) { listeners.removeIf { listener => refEq(listener, queue) } }
    }

    public func stream(ctx: HttpContext, request: Request, auth: Auth, db: Db): ?Response {
        let session = auth.session(request) ?? return fail(401, UNAUTHENTICATED)
        let admin = request.path == ADMIN_STREAM
        if (admin && !session.admin) {
            return fail(403, "Forbidden")
        }
        let workerId = if (request.path == WORKER_STREAM) {
            match (activeWorkerFor(db, session.user.id)) {
                case Some(worker) => integer(worker, "id").getOrThrow()
                case None => return fail(403, "Доступ только для мастеров")
            }
        } else {
            0
        }
        let known = HashSet<Int64>()
        let focus = match (request.query("sessionId")) {
            case Some(raw) => match (Int64.tryParse(raw)) {
                case Some(id) where id > 0 && ownsSession(db, session.user.id, id) => id
                case Some(id) where id > 0 => return fail(404, "Live session not found")
                case _ => return fail(400, "Invalid live session")
            }
            case None => 0
        }
        ctx.responseBuilder.status(200).header("Content-Type", "text/event-stream; charset=utf-8")
            .header("Cache-Control", "private, no-store, no-transform").header("X-Accel-Buffering", "no")
            .header("Transfer-Encoding", "chunked")
        let writer = HttpResponseWriter(ctx)
        let queue = listen()
        try {
            writer.write("retry: ${RETRY_MS}\n\n".toArray())
            while (true) {
                let text = match (queue.dequeue(HEARTBEAT)) {
                    case Some(frame) where admin => "event: invalidate\ndata: ${frame}\n\n"
                    case Some(frame) where workerId > 0 => workerFrame(frame, workerId, known, db)
                    case Some(frame) => accountFrame(frame, session.user.id, focus, db)
                    case None where workerId > 0 && activeWorkerFor(db, session.user.id).isNone() =>
                        writer.write("event: revoked\ndata: {}\n\n".toArray())
                        break
                    case None => ": keepalive\n\n"
                }
                if (text != "") {
                    writer.write(text.toArray())
                }
            }
        } catch (_: Exception) {
        } finally {
            forget(queue)
        }
        None
    }
}

func accountFrame(frame: String, userId: Int64, focus: Int64, db: Db): String {
    let event = JsonValue.fromStr(frame).asObject()
    let kind = event.get("type").getOrThrow().asString().getValue()
    let entityId = event.get("entityId").getOrThrow().asInt().getValue()
    if (kind == "notification.created" && entityId == userId) {
        return "event: notification.created\ndata: {}\n\n"
    }
    let mine = kind == "session.updated" && if (focus > 0) { entityId == focus } else { ownsSession(db, userId, entityId) }
    if (mine) { "event: account.updated\ndata: {\"reason\":\"live_repair\"}\n\n" } else { "" }
}

func ownsSession(db: Db, userId: Int64, sessionId: Int64): Bool {
    !db.query("select 1::text from live_sessions where id = $1 and user_id = $2",
        [sessionId.toString(), userId.toString()]).isEmpty()
}
