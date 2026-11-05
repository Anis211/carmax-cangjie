package carmax_server.http

import std.collection.*
import stdx.encoding.json.*

public class ApiError <: Exception {
    public let status: UInt16

    public init(status: UInt16, message: String) {
        super(message)
        this.status = status
    }
}

public class Request {
    public let method: String
    public let path: String
    public let body: String
    let params: HashMap<String, String>

    public init(method: String, path: String, body: String, params: HashMap<String, String>) {
        this.method = method
        this.path = path
        this.body = body
        this.params = params
    }

    public func param(name: String): String {
        params.get(name) ?? throw ApiError(500, "route has no :${name}")
    }

    public func json(): JsonObject {
        try {
            JsonValue.fromStr(body).asObject()
        } catch (_: Exception) {
            throw ApiError(400, "body must be a JSON object")
        }
    }
}

public class Response {
    public let status: UInt16
    public let body: String

    public init(status: UInt16, body: String) {
        this.status = status
        this.body = body
    }
}

public func ok(data: JsonObject): Response {
    let body = JsonObject()
    body.put("success", JsonBool(true))
    for ((key, value) in data.getFields()) {
        body.put(key, value)
    }
    Response(200, body.toString())
}

public func ok(): Response {
    ok(JsonObject())
}

public func fail(status: UInt16, error: String): Response {
    let body = JsonObject()
    body.put("success", JsonBool(false))
    body.put("error", JsonString(error))
    Response(status, body.toString())
}

public type Handler = (Request) -> Response

class Route {
    Route(let method: String, let segments: Array<String>, let handler: Handler) {}

    func matches(path: Array<String>): ?HashMap<String, String> {
        if (path.size != segments.size) {
            return None
        }
        let params = HashMap<String, String>()
        for (i in 0..segments.size) {
            if (segments[i].startsWith(":")) {
                params.add(segments[i][1..], path[i])
            } else if (segments[i] != path[i]) {
                return None
            }
        }
        params
    }
}

func splitPath(path: String): Array<String> {
    path.split("/", removeEmpty: true)
}

public class Router {
    let routes = ArrayList<Route>()

    public func get(pattern: String, handler: Handler): Unit {
        routes.add(Route("GET", splitPath(pattern), handler))
    }

    public func post(pattern: String, handler: Handler): Unit {
        routes.add(Route("POST", splitPath(pattern), handler))
    }

    public func handle(method: String, path: String, body: String): Response {
        let segments = splitPath(path)
        var pathExists = false
        for (route in routes) {
            if (let Some(params) <- route.matches(segments)) {
                if (route.method != method) {
                    pathExists = true
                    continue
                }
                return run(route.handler, Request(method, path, body, params))
            }
        }
        if (pathExists) {
            fail(405, "method not allowed")
        } else {
            fail(404, "not found")
        }
    }

    func run(handler: Handler, request: Request): Response {
        try {
            handler(request)
        } catch (e: ApiError) {
            fail(e.status, e.message)
        } catch (e: Exception) {
            eprintln("${request.method} ${request.path} failed: ${e}")
            fail(500, "internal error")
        }
    }
}
