package carmax_server.models

import stdx.encoding.json.*

public class PartOrder <: Record & Entity<PartOrder> {
    public init(data: JsonObject) { super(data) }
    public init() { super() }
    public static func table(): String { "part_orders" }
    public static func fromJson(data: JsonObject): PartOrder { PartOrder(data) }

    public mut prop userId: Int64 { get() { int("user_id") } set(v) { set("user_id", v) } }
    public mut prop reservationId: ?Int64 { get() { optInt("reservation_id") } set(v) { set("reservation_id", v) } }
    public mut prop orderId: String { get() { string("order_id") } set(v) { set("order_id", v) } }
    public mut prop purchaseDate: ?String { get() { optString("purchase_date") } set(v) { set("purchase_date", v) } }
    public mut prop repairDiscountPercent: Float64 { get() { number("repair_discount_percent") } set(v) { set("repair_discount_percent", v) } }
    public mut prop clientDiscountPercent: Float64 { get() { number("client_discount_percent") } set(v) { set("client_discount_percent", v) } }
}

public class PartOrderItem <: Record & Entity<PartOrderItem> {
    public init(data: JsonObject) { super(data) }
    public init() { super() }
    public static func table(): String { "part_order_items" }
    public static func fromJson(data: JsonObject): PartOrderItem { PartOrderItem(data) }

    public mut prop partOrderId: Int64 { get() { int("part_order_id") } set(v) { set("part_order_id", v) } }
    public mut prop partId: String { get() { string("part_id") } set(v) { set("part_id", v) } }
    public mut prop name: String { get() { string("name") } set(v) { set("name", v) } }
    public mut prop brand: String { get() { string("brand") } set(v) { set("brand", v) } }
    public mut prop article: String { get() { string("article") } set(v) { set("article", v) } }
    public mut prop quantity: Int64 { get() { int("quantity") } set(v) { set("quantity", v) } }
    public mut prop price: Float64 { get() { number("price") } set(v) { set("price", v) } }
    public mut prop vendorPrice: ?Float64 { get() { optNumber("vendor_price") } set(v) { set("vendor_price", v) } }
    public mut prop listPrice: ?Float64 { get() { optNumber("list_price") } set(v) { set("list_price", v) } }
    public mut prop source: String { get() { string("source") } set(v) { set("source", v) } }
    public mut prop arrivalDate: ?String { get() { optString("arrival_date") } set(v) { set("arrival_date", v) } }
    public mut prop status: String { get() { string("status") } set(v) { set("status", v) } }
    public mut prop paid: Bool { get() { bool("paid") } set(v) { set("paid", v) } }
    public mut prop paymentMethod: ?String { get() { optString("payment_method") } set(v) { set("payment_method", v) } }
    public mut prop oemNumber: ?String { get() { optString("oem_number") } set(v) { set("oem_number", v) } }
    public mut prop deliveryLabel: ?String { get() { optString("delivery_label") } set(v) { set("delivery_label", v) } }
    public mut prop deliveryDate: ?String { get() { optString("delivery_date") } set(v) { set("delivery_date", v) } }
    public mut prop vin: ?String { get() { optString("vin") } set(v) { set("vin", v) } }
}
