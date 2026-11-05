package carmax_server.models

import stdx.encoding.json.*

public interface Entity<T> {
    static func table(): String
    static func fromJson(data: JsonObject): T
    func toJson(): JsonObject
}

public open class Record {
    let data: JsonObject

    public init(data: JsonObject) {
        this.data = data
    }

    public init() {
        this(JsonObject())
    }

    public func toJson(): JsonObject {
        data
    }

    public mut prop id: Int64 {
        get() { int("id") }
        set(v) { set("id", v) }
    }

    protected func value(key: String): ?JsonValue {
        match (data.get(key)) {
            case Some(v) where !(v is JsonNull) => v
            case _ => None
        }
    }

    protected func optString(key: String): ?String {
        value(key).map { v => v.asString().getValue() }
    }

    protected func string(key: String): String {
        optString(key) ?? ""
    }

    protected func optInt(key: String): ?Int64 {
        value(key).map { v => v.asInt().getValue() }
    }

    protected func int(key: String): Int64 {
        optInt(key) ?? 0
    }

    protected func optNumber(key: String): ?Float64 {
        value(key).map { v =>
            match (v.kind()) {
                case JsonKind.JsInt => Float64(v.asInt().getValue())
                case _ => v.asFloat().getValue()
            }
        }
    }

    protected func number(key: String): Float64 {
        optNumber(key) ?? 0.0
    }

    protected func bool(key: String): Bool {
        value(key).map { v => v.asBool().getValue() } ?? false
    }

    protected func strings(key: String): Array<String> {
        value(key).map { v => v.asArray().getItems().toArray().map { item => item.asString().getValue() } } ?? []
    }

    protected func json(key: String): JsonValue {
        data.get(key) ?? JsonNull()
    }

    protected func set(key: String, v: JsonValue): Unit {
        data.put(key, v)
    }

    protected func set(key: String, v: String): Unit {
        set(key, JsonString(v))
    }

    protected func set(key: String, v: ?String): Unit {
        set(key, v.map { s => JsonString(s) } ?? JsonNull())
    }

    protected func set(key: String, v: Int64): Unit {
        set(key, JsonInt(v))
    }

    protected func set(key: String, v: ?Int64): Unit {
        set(key, v.map { n => JsonInt(n) } ?? JsonNull())
    }

    protected func set(key: String, v: Float64): Unit {
        set(key, JsonFloat(v))
    }

    protected func set(key: String, v: ?Float64): Unit {
        set(key, v.map { n => JsonFloat(n) } ?? JsonNull())
    }

    protected func set(key: String, v: Bool): Unit {
        set(key, JsonBool(v))
    }

    protected func set(key: String, v: Array<String>): Unit {
        let items = JsonArray()
        for (s in v) {
            items.add(JsonString(s))
        }
        set(key, items)
    }
}
