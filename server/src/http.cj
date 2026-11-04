package carmax_server

public func handle(request: String): String {
    let requestLine = request.split("\r\n")[0]
    let parts = requestLine.split(" ")
    if (parts.size >= 2 && parts[0] == "GET" && parts[1] == "/api/health") {
        return response("200 OK", "{\"success\":true,\"service\":\"carmax-server\"}")
    }
    return response("404 Not Found", "{\"success\":false,\"error\":\"not found\"}")
}

func response(status: String, body: String): String {
    "HTTP/1.1 ${status}\r\nContent-Type: application/json\r\nContent-Length: ${body.toArray().size}\r\nConnection: close\r\n\r\n${body}"
}
