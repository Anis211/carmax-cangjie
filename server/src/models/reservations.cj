package carmax_server.models

import stdx.encoding.json.*

public class Reservation <: Record & Entity<Reservation> {
    public init(data: JsonObject) { super(data) }
    public init() { super() }
    public static func table(): String { "reservations" }
    public static func fromJson(data: JsonObject): Reservation { Reservation(data) }

    public mut prop reservationId: String { get() { string("reservation_id") } set(v) { set("reservation_id", v) } }
    public mut prop date: String { get() { string("date") } set(v) { set("date", v) } }
    public mut prop startTime: String { get() { string("start_time") } set(v) { set("start_time", v) } }
    public mut prop endTime: ?String { get() { optString("end_time") } set(v) { set("end_time", v) } }
    public mut prop clientId: Int64 { get() { int("client_id") } set(v) { set("client_id", v) } }
    public mut prop clientPhone: String { get() { string("client_phone") } set(v) { set("client_phone", v) } }
    public mut prop clientName: String { get() { string("client_name") } set(v) { set("client_name", v) } }
    public mut prop clientEmail: ?String { get() { optString("client_email") } set(v) { set("client_email", v) } }
    public mut prop carVin: String { get() { string("client_car_vin") } set(v) { set("client_car_vin", v) } }
    public mut prop carMake: ?String { get() { optString("client_car_make") } set(v) { set("client_car_make", v) } }
    public mut prop carModel: ?String { get() { optString("client_car_model") } set(v) { set("client_car_model", v) } }
    public mut prop carYear: ?Int64 { get() { optInt("client_car_year") } set(v) { set("client_car_year", v) } }
    public mut prop carColor: ?String { get() { optString("client_car_color") } set(v) { set("client_car_color", v) } }
    public mut prop carLicensePlate: ?String { get() { optString("client_car_license_plate") } set(v) { set("client_car_license_plate", v) } }
    public mut prop status: String { get() { string("status") } set(v) { set("status", v) } }
    public mut prop amountPaid: Float64 { get() { number("amount_paid") } set(v) { set("amount_paid", v) } }
    public mut prop clientDiscountPercent: Float64 { get() { number("client_discount_percent") } set(v) { set("client_discount_percent", v) } }
    public mut prop notes: Array<String> { get() { strings("notes") } set(v) { set("notes", v) } }
    public prop createdAt: ?String { get() { optString("created_at") } }
    public prop updatedAt: ?String { get() { optString("updated_at") } }
}

public class ReservationRepairWork <: Record & Entity<ReservationRepairWork> {
    public init(data: JsonObject) { super(data) }
    public init() { super() }
    public static func table(): String { "reservation_repair_works" }
    public static func fromJson(data: JsonObject): ReservationRepairWork { ReservationRepairWork(data) }

    public mut prop reservationId: Int64 { get() { int("reservation_id") } set(v) { set("reservation_id", v) } }
    public mut prop workId: String { get() { string("work_id") } set(v) { set("work_id", v) } }
    public mut prop serviceType: String { get() { string("service_type") } set(v) { set("service_type", v) } }
    public mut prop description: String { get() { string("description") } set(v) { set("description", v) } }
    public mut prop status: String { get() { string("status") } set(v) { set("status", v) } }
    public mut prop cost: Float64 { get() { number("cost") } set(v) { set("cost", v) } }
    public mut prop costStatus: String { get() { string("cost_status") } set(v) { set("cost_status", v) } }
    public mut prop notificationStatus: String { get() { string("notification_status") } set(v) { set("notification_status", v) } }
    public mut prop paymentMethod: ?String { get() { optString("payment_method") } set(v) { set("payment_method", v) } }
    public mut prop assignedWorkerId: ?Int64 { get() { optInt("assigned_worker_id") } set(v) { set("assigned_worker_id", v) } }
    public mut prop notes: Array<String> { get() { strings("notes") } set(v) { set("notes", v) } }
}

public class ReservationRepairItem <: Record & Entity<ReservationRepairItem> {
    public init(data: JsonObject) { super(data) }
    public init() { super() }
    public static func table(): String { "reservation_repair_items" }
    public static func fromJson(data: JsonObject): ReservationRepairItem { ReservationRepairItem(data) }

    public mut prop workId: Int64 { get() { int("reservation_repair_work_id") } set(v) { set("reservation_repair_work_id", v) } }
    public mut prop itemId: String { get() { string("item_id") } set(v) { set("item_id", v) } }
    public mut prop name: String { get() { string("name") } set(v) { set("name", v) } }
    public mut prop partNumber: String { get() { string("part_number") } set(v) { set("part_number", v) } }
    public mut prop quantity: Int64 { get() { int("quantity") } set(v) { set("quantity", v) } }
    public mut prop unitPrice: Float64 { get() { number("unit_price") } set(v) { set("unit_price", v) } }
    public mut prop totalPrice: Float64 { get() { number("total_price") } set(v) { set("total_price", v) } }
    public mut prop priceStatus: String { get() { string("price_status") } set(v) { set("price_status", v) } }
    public mut prop purchaseDate: ?String { get() { optString("purchase_date") } set(v) { set("purchase_date", v) } }
    public mut prop arrivalDate: ?String { get() { optString("arrival_date") } set(v) { set("arrival_date", v) } }
    public mut prop status: String { get() { string("status") } set(v) { set("status", v) } }
}

public class CalendarSlot <: Record & Entity<CalendarSlot> {
    public init(data: JsonObject) { super(data) }
    public init() { super() }
    public static func table(): String { "calendar_slots" }
    public static func fromJson(data: JsonObject): CalendarSlot { CalendarSlot(data) }

    public mut prop date: String { get() { string("date") } set(v) { set("date", v) } }
    public mut prop workerId: Int64 { get() { int("worker_id") } set(v) { set("worker_id", v) } }
    public mut prop workerSpeciality: String { get() { string("worker_speciality") } set(v) { set("worker_speciality", v) } }
    public mut prop from: String { get() { string("time_period_from") } set(v) { set("time_period_from", v) } }
    public mut prop to: ?String { get() { optString("time_period_to") } set(v) { set("time_period_to", v) } }
    public mut prop reservationId: Int64 { get() { int("reservation_id") } set(v) { set("reservation_id", v) } }
}
