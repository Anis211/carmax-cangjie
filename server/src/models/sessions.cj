package carmax_server.models

import stdx.encoding.json.*

public class LiveSession <: Record & Entity<LiveSession> {
    public init(data: JsonObject) { super(data) }
    public init() { super() }
    public static func table(): String { "live_sessions" }
    public static func fromJson(data: JsonObject): LiveSession { LiveSession(data) }

    public mut prop userId: Int64 { get() { int("user_id") } set(v) { set("user_id", v) } }
    public mut prop reservationId: ?Int64 { get() { optInt("reservation_id") } set(v) { set("reservation_id", v) } }
    public mut prop carId: ?Int64 { get() { optInt("car_id") } set(v) { set("car_id", v) } }
    public mut prop source: String { get() { string("source") } set(v) { set("source", v) } }
    public mut prop assignedWorkerId: ?Int64 { get() { optInt("assigned_worker_id") } set(v) { set("assigned_worker_id", v) } }
    public mut prop boxNumber: ?Int64 { get() { optInt("box_number") } set(v) { set("box_number", v) } }
    public mut prop status: String { get() { string("status") } set(v) { set("status", v) } }
    public mut prop lastAdminReadEventId: ?Int64 { get() { optInt("last_admin_read_event_id") } set(v) { set("last_admin_read_event_id", v) } }
    public mut prop endedAt: ?String { get() { optString("ended_at") } set(v) { set("ended_at", v) } }
    public prop createdAt: ?String { get() { optString("created_at") } }
    public prop updatedAt: ?String { get() { optString("updated_at") } }
}

public class SessionEvent <: Record & Entity<SessionEvent> {
    public init(data: JsonObject) { super(data) }
    public init() { super() }
    public static func table(): String { "session_events" }
    public static func fromJson(data: JsonObject): SessionEvent { SessionEvent(data) }

    public mut prop sessionId: Int64 { get() { int("session_id") } set(v) { set("session_id", v) } }
    public mut prop direction: String { get() { string("direction") } set(v) { set("direction", v) } }
    public mut prop eventType: String { get() { string("type") } set(v) { set("type", v) } }
    public mut prop payload: JsonValue { get() { json("payload") } set(v) { set("payload", v) } }
    public prop createdAt: ?String { get() { optString("created_at") } }
}

public class SessionPart <: Record & Entity<SessionPart> {
    public init(data: JsonObject) { super(data) }
    public init() { super() }
    public static func table(): String { "session_parts" }
    public static func fromJson(data: JsonObject): SessionPart { SessionPart(data) }

    public mut prop sessionId: Int64 { get() { int("session_id") } set(v) { set("session_id", v) } }
    public mut prop localItemId: String { get() { string("local_item_id") } set(v) { set("local_item_id", v) } }
    public mut prop partName: String { get() { string("part_name") } set(v) { set("part_name", v) } }
    public mut prop quantity: Int64 { get() { int("quantity") } set(v) { set("quantity", v) } }
    public mut prop status: String { get() { string("status") } set(v) { set("status", v) } }
    public mut prop offers: JsonValue { get() { json("offers") } set(v) { set("offers", v) } }
    public mut prop selectedOfferRank: ?Int64 { get() { optInt("selected_offer_rank") } set(v) { set("selected_offer_rank", v) } }
    public mut prop partOrderItemId: ?Int64 { get() { optInt("part_order_item_id") } set(v) { set("part_order_item_id", v) } }
    public prop createdAt: ?String { get() { optString("created_at") } }
    public prop updatedAt: ?String { get() { optString("updated_at") } }
}
