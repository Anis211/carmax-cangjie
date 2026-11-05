package carmax_server.http

import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*

@Test
class RouterTest {
    let router = Router()

    public init() {
        router.get("/api/health", { _ => ok() })
        router.post("/api/admin/sessions/:id/end", { request =>
            let data = JsonObject()
            data.put("id", JsonString(request.param("id")))
            data.put("reason", request.json().get("reason") ?? JsonNull())
            ok(data)
        })
        router.get("/api/boom", { _ => throw ApiError(409, "already ended") })
    }

    @TestCase
    func matchesPathParamsAndMergesData(): Unit {
        let response = router.handle("POST", "/api/admin/sessions/42/end", "{\"reason\":\"done\"}")
        @Expect(response.status, 200u16)
        @Expect(response.body, "{\"success\":true,\"id\":\"42\",\"reason\":\"done\"}")
    }

    @TestCase
    func reportsErrorsInTheContract(): Unit {
        @Expect(router.handle("GET", "/api/health", "").body, "{\"success\":true}")
        @Expect(router.handle("GET", "/api/nope", "").status, 404u16)
        @Expect(router.handle("GET", "/api/admin/sessions/42/end", "").status, 405u16)
        @Expect(router.handle("POST", "/api/admin/sessions/42/end", "not json").status, 400u16)
        let conflict = router.handle("GET", "/api/boom", "")
        @Expect(conflict.status, 409u16)
        @Expect(conflict.body, "{\"success\":false,\"error\":\"already ended\"}")
    }
}
