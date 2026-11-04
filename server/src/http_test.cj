package carmax_server

import std.unittest.*
import std.unittest.testmacro.*

@Test
func routesHealthAndNotFound(): Unit {
    let health = handle("GET /api/health HTTP/1.1\r\nHost: x\r\n\r\n")
    @Expect(health.startsWith("HTTP/1.1 200 OK"), true)
    @Expect(health.contains("Content-Length: 42\r\n"), true)
    @Expect(handle("GET /nope HTTP/1.1\r\n\r\n").startsWith("HTTP/1.1 404 Not Found"), true)
}
