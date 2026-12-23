package carmax_server.http

import std.collection.*
import std.convert.*
import stdx.encoding.json.*
import stdx.encoding.url.*

const BEARER_PREFIX = "Bearer "

public class ApiError <: Exception {
    public let status: UInt16
    public let data: JsonObject

    public init(status: UInt16, message: String, data!: JsonObject = JsonObject()) {
        super(message)
        this.status = status
        this.data = data
    }
}

public class Request {
    public let method: String
    public let path: String
    public let body: String
    let params: HashMap<String, String>
    let queryForm: Form
    let authorization: String
    public let ip: String
    public let baseUrl: String
    let headerValues: HashMap<String, String>

    public init(method: String, path: String, body: String, params: HashMap<String, String>, query: String,
        authorization: String, ip: String, baseUrl!: String = "", headers!: HashMap<String, String> = HashMap<String, String>()) {
        this.method = method
        this.path = path
        this.body = body
        this.params = params
        this.queryForm = Form(query)
        this.authorization = authorization
        this.ip = ip
        this.baseUrl = baseUrl
        this.headerValues = headers
    }

    public func header(name: String): ?String {
        headerValues.get(name)
    }

    public func param(name: String): String {
        params.get(name) ?? throw ApiError(500, "route has no :${name}")
    }

    public func intParam(name: String): Int64 {
        Int64.tryParse(param(name)) ?? throw ApiError(404, "not found")
    }

    public func query(name: String): ?String {
        queryForm.get(name)
    }

    public func bearerToken(): ?String {
        if (authorization.startsWith(BEARER_PREFIX)) {
            authorization[BEARER_PREFIX.size..].trimAscii()
        } else {
            None
        }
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
    public let bytes: ?Array<Byte>
    public let headers: Array<(String, String)>

    public init(status: UInt16, body: String, headers!: Array<(String, String)> = []) {
        this.status = status
        this.body = body
        this.bytes = None
        this.headers = headers
    }

    public init(status: UInt16, bytes: Array<Byte>, headers: Array<(String, String)>) {
        this.status = status
        this.body = ""
        this.bytes = bytes
        this.headers = headers
    }
}

public func jsonOf(fields: Array<(String, JsonValue)>): JsonObject {
    let result = JsonObject()
    for ((key, value) in fields) {
        result.put(key, value)
    }
    result
}

func merged(head: JsonObject, data: JsonObject): String {
    for ((key, value) in data.getFields()) {
        head.put(key, value)
    }
    head.toString()
}

public func ok(data: JsonObject, status!: UInt16 = 200): Response {
    Response(status, merged(jsonOf([("success", JsonBool(true))]), data))
}

public func ok(): Response {
    ok(JsonObject())
}

public func fail(status: UInt16, error: String, data!: JsonObject = JsonObject()): Response {
    let retry = data.get("retry_after_seconds")
    Response(status, merged(jsonOf([("success", JsonBool(false)), ("error", JsonString(error))]), data),
        headers: if (status == 429 && retry.isSome()) { [("Retry-After", retry.getOrThrow().toString())] } else { [] })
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
    public var finish: (Request, Response) -> Response = { _, response => response }

    public func get(pattern: String, handler: Handler): Unit {
        routes.add(Route("GET", splitPath(pattern), handler))
    }

    public func post(pattern: String, handler: Handler): Unit {
        routes.add(Route("POST", splitPath(pattern), handler))
    }

    public func patch(pattern: String, handler: Handler): Unit {
        routes.add(Route("PATCH", splitPath(pattern), handler))
    }

    public func delete(pattern: String, handler: Handler): Unit {
        routes.add(Route("DELETE", splitPath(pattern), handler))
    }

    public func handle(method: String, path: String, body: String, query!: String = "",
        authorization!: String = "", ip!: String = "", baseUrl!: String = "",
        headers!: HashMap<String, String> = HashMap<String, String>()): Response {
        let segments = splitPath(path)
        var pathExists = false
        for (route in routes) {
            if (let Some(params) <- route.matches(segments)) {
                if (route.method != method && !(method == "HEAD" && route.method == "GET")) {
                    pathExists = true
                    continue
                }
                return run(route.handler, Request(method, path, body, params, query, authorization, ip, baseUrl: baseUrl,
                    headers: headers))
            }
        }
        if (pathExists) {
            fail(405, "method not allowed")
        } else {
            fail(404, "not found")
        }
    }

    func run(handler: Handler, request: Request): Response {
        finish(request, try {
            handler(request)
        } catch (e: ApiError) {
            fail(e.status, e.message, data: e.data)
        } catch (e: Exception) {
            eprintln("${request.method} ${request.path} failed: ${e}")
            fail(500, "internal error")
        })
    }
}
