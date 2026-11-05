package carmax_server.models

import stdx.encoding.json.*

public class Worker <: Record & Entity<Worker> {
    public init(data: JsonObject) { super(data) }
    public init() { super() }
    public static func table(): String { "workers" }
    public static func fromJson(data: JsonObject): Worker { Worker(data) }

    public mut prop workerId: String { get() { string("worker_id") } set(v) { set("worker_id", v) } }
    public mut prop name: String { get() { string("name") } set(v) { set("name", v) } }
    public mut prop phone: String { get() { string("phone") } set(v) { set("phone", v) } }
    public mut prop speciality: String { get() { string("speciality") } set(v) { set("speciality", v) } }
    public mut prop totalEarned: Float64 { get() { number("total_earned") } set(v) { set("total_earned", v) } }
    public mut prop totalPaid: Float64 { get() { number("total_paid") } set(v) { set("total_paid", v) } }
    public prop createdAt: ?String { get() { optString("created_at") } }
    public prop updatedAt: ?String { get() { optString("updated_at") } }
}

public class WorkerPayment <: Record & Entity<WorkerPayment> {
    public init(data: JsonObject) { super(data) }
    public init() { super() }
    public static func table(): String { "worker_payments" }
    public static func fromJson(data: JsonObject): WorkerPayment { WorkerPayment(data) }

    public mut prop workerId: Int64 { get() { int("worker_id") } set(v) { set("worker_id", v) } }
    public mut prop paymentId: String { get() { string("payment_id") } set(v) { set("payment_id", v) } }
    public mut prop amount: Float64 { get() { number("amount") } set(v) { set("amount", v) } }
    public mut prop description: String { get() { string("description") } set(v) { set("description", v) } }
    public prop createdAt: ?String { get() { optString("created_at") } }
}
