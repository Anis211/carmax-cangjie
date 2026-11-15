package carmax_server.models

import stdx.encoding.json.*

public class User <: Record & Entity<User> {
    public init(data: JsonObject) { super(data) }
    public init() { super() }
    public static func table(): String { "users" }
    public static func fromJson(data: JsonObject): User { User(data) }

    public mut prop phone: ?String { get() { optString("phone") } set(v) { set("phone", v) } }
    public mut prop name: String { get() { string("name") } set(v) { set("name", v) } }
    public mut prop email: ?String { get() { optString("email") } set(v) { set("email", v) } }
    public mut prop isVerified: Bool { get() { bool("is_verified") } set(v) { set("is_verified", v) } }
    public mut prop emailVerified: Bool { get() { bool("email_verified") } set(v) { set("email_verified", v) } }
    public mut prop city: ?String { get() { optString("city") } set(v) { set("city", v) } }
    public mut prop country: ?String { get() { optString("country") } set(v) { set("country", v) } }
    public prop pinnedCarId: ?Int64 { get() { optInt("pinned_car_id") } }
    public mut prop chatSource: String { get() { string("chat_source") } set(v) { set("chat_source", v) } }
    public mut prop chatExternalId: String { get() { string("chat_external_id") } set(v) { set("chat_external_id", v) } }
    public mut prop firstVisit: ?String { get() { optString("first_visit") } set(v) { set("first_visit", v) } }
    public mut prop lastVisit: ?String { get() { optString("last_visit") } set(v) { set("last_visit", v) } }
    public mut prop nextAppointment: ?String { get() { optString("next_appointment") } set(v) { set("next_appointment", v) } }
    public mut prop totalSpent: Float64 { get() { number("total_spent") } set(v) { set("total_spent", v) } }
    public mut prop totalVisits: Int64 { get() { int("total_visits") } set(v) { set("total_visits", v) } }
    public prop createdAt: ?String { get() { optString("created_at") } }
    public prop updatedAt: ?String { get() { optString("updated_at") } }
}

public class Car <: Record & Entity<Car> {
    public init(data: JsonObject) { super(data) }
    public init() { super() }
    public static func table(): String { "cars" }
    public static func fromJson(data: JsonObject): Car { Car(data) }

    public mut prop userId: Int64 { get() { int("user_id") } set(v) { set("user_id", v) } }
    public mut prop vin: String { get() { string("vin") } set(v) { set("vin", v) } }
    public mut prop make: ?String { get() { optString("make") } set(v) { set("make", v) } }
    public mut prop model: ?String { get() { optString("model") } set(v) { set("model", v) } }
    public mut prop color: ?String { get() { optString("color") } set(v) { set("color", v) } }
    public mut prop licensePlate: ?String { get() { optString("license_plate") } set(v) { set("license_plate", v) } }
    public mut prop engine: ?String { get() { optString("engine") } set(v) { set("engine", v) } }
    public mut prop transmission: ?String { get() { optString("transmission") } set(v) { set("transmission", v) } }
    public mut prop driveType: ?String { get() { optString("drive_type") } set(v) { set("drive_type", v) } }
    public mut prop fuelType: ?String { get() { optString("fuel_type") } set(v) { set("fuel_type", v) } }
    public mut prop year: ?Int64 { get() { optInt("year") } set(v) { set("year", v) } }
    public mut prop mileage: ?Int64 { get() { optInt("mileage") } set(v) { set("mileage", v) } }
    public mut prop unboundAt: ?String { get() { optString("unbound_at") } set(v) { set("unbound_at", v) } }
}
