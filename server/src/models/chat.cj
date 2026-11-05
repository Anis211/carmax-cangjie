package carmax_server.models

import stdx.encoding.json.*

public class Chat <: Record & Entity<Chat> {
    public init(data: JsonObject) { super(data) }
    public init() { super() }
    public static func table(): String { "chats" }
    public static func fromJson(data: JsonObject): Chat { Chat(data) }

    public mut prop source: String { get() { string("source") } set(v) { set("source", v) } }
    public mut prop externalId: String { get() { string("external_id") } set(v) { set("external_id", v) } }
    public mut prop repairDiscountStatus: String { get() { string("repair_discount_status") } set(v) { set("repair_discount_status", v) } }
    public mut prop repairDiscountPercent: Float64 { get() { number("repair_discount_percent") } set(v) { set("repair_discount_percent", v) } }
    public prop createdAt: ?String { get() { optString("created_at") } }
    public prop updatedAt: ?String { get() { optString("updated_at") } }
}

public class ChatMessage <: Record & Entity<ChatMessage> {
    public init(data: JsonObject) { super(data) }
    public init() { super() }
    public static func table(): String { "chat_messages" }
    public static func fromJson(data: JsonObject): ChatMessage { ChatMessage(data) }

    public mut prop chatId: Int64 { get() { int("chat_id") } set(v) { set("chat_id", v) } }
    public mut prop text: String { get() { string("text") } set(v) { set("text", v) } }
    public mut prop role: String { get() { string("role") } set(v) { set("role", v) } }
    public prop createdAt: ?String { get() { optString("created_at") } }
}

public class PartCartItem <: Record & Entity<PartCartItem> {
    public init(data: JsonObject) { super(data) }
    public init() { super() }
    public static func table(): String { "part_cart_items" }
    public static func fromJson(data: JsonObject): PartCartItem { PartCartItem(data) }

    public mut prop chatId: Int64 { get() { int("chat_id") } set(v) { set("chat_id", v) } }
    public mut prop partName: ?String { get() { optString("part_name") } set(v) { set("part_name", v) } }
    public mut prop brand: ?String { get() { optString("brand") } set(v) { set("brand", v) } }
    public mut prop article: ?String { get() { optString("article") } set(v) { set("article", v) } }
    public mut prop oemNumber: ?String { get() { optString("oem_number") } set(v) { set("oem_number", v) } }
    public mut prop orderQuantity: Int64 { get() { int("order_quantity") } set(v) { set("order_quantity", v) } }
    public mut prop partPrice: Float64 { get() { number("part_price") } set(v) { set("part_price", v) } }
    public mut prop vendorPrice: Float64 { get() { number("vendor_price") } set(v) { set("vendor_price", v) } }
    public mut prop listPrice: ?Float64 { get() { optNumber("list_price") } set(v) { set("list_price", v) } }
    public mut prop source: ?String { get() { optString("source") } set(v) { set("source", v) } }
    public mut prop deliveryLabel: ?String { get() { optString("delivery_label") } set(v) { set("delivery_label", v) } }
    public prop createdAt: ?String { get() { optString("created_at") } }
}
