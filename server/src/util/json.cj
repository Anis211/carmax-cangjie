package carmax_server.util

import std.collection.*
import stdx.encoding.json.*

public func jsonText(object: JsonObject, key: String): String {
    match (object.get(key)) {
        case Some(value: JsonString) => value.getValue()
        case _ => ""
    }
}

public func jsonScalar(value: ?JsonValue): String {
    match (value) {
        case Some(found: JsonString) => found.getValue().trimAscii()
        case Some(found: JsonInt) => found.getValue().toString()
        case Some(found: JsonFloat) => found.toString()
        case _ => ""
    }
}

public func jsonObjects(value: ?JsonValue): ArrayList<JsonObject> {
    let found = ArrayList<JsonObject>()
    if (let Some(list: JsonArray) <- value) {
        for (item in list.getItems()) {
            if (let Some(entry) <- (item as JsonObject)) {
                found.add(entry)
            }
        }
    }
    found
}

public func jsonTruthy(value: ?JsonValue): Bool {
    match (value) {
        case Some(found: JsonString) => found.getValue() != ""
        case Some(found: JsonInt) => found.getValue() != 0
        case Some(found: JsonFloat) => found.getValue() != 0.0
        case Some(found: JsonBool) => found.getValue()
        case Some(_: JsonNull) | None => false
        case Some(_) => true
    }
}

public func jsonCopy(source: JsonObject): JsonObject {
    let out = JsonObject()
    for ((key, value) in source.getFields()) {
        out.put(key, value)
    }
    out
}

public func jsonObjectOf(fields: Array<(String, JsonValue)>): JsonObject {
    let object = JsonObject()
    for ((key, value) in fields) {
        object.put(key, value)
    }
    object
}
