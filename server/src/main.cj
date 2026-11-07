package carmax_server

import std.env.*
import std.fs.*
import std.io.*
import stdx.encoding.json.*
import stdx.net.http.*
import carmax_server.http.*
import carmax_server.services.*
import carmax_server.storage.*

const PORT: UInt16 = 8080
const DEFAULT_DATABASE_URL = "postgresql://carmax:carmax@localhost:5432/carmax_cj"

main(args: Array<String>): Unit {
    let db = Db(getVariable("DATABASE_URL") ?? DEFAULT_DATABASE_URL)
    if (args.contains("--reset")) {
        db.exec("set client_min_messages = warning; drop schema public cascade; create schema public;")
    }
    prepare(db)
    let server = ServerBuilder().addr("0.0.0.0").port(PORT).distributor(Api(routes(db))).build()
    println("carmax-server listening on 0.0.0.0:${PORT}")
    server.serve()
}

func prepare(db: Db): Unit {
    db.exec(String.fromUtf8(File.readFrom("db/schema.sql")))
    if (db.query("select count(*)::text from users", [])[0] == "0") {
        db.exec("begin; ${String.fromUtf8(File.readFrom("db/seed.sql"))} commit;")
        println("seeded demo data")
    }
}

func routes(db: Db): Router {
    let router = Router()
    let auth = Auth(db, getVariable("ADMIN_PHONES") ?? "", getVariable("ADMIN_KEY"))
    auth.register(router)
    Account(db, auth).register(router)
    router.get("/api/catalog", { _ => catalogTree(db) })
    router.get("/api/health", { _ =>
        let data = JsonObject()
        data.put("service", JsonString("carmax-server"))
        ok(data)
    })
    router
}

class Api <: HttpRequestDistributor {
    let handler: HttpRequestHandler

    init(router: Router) {
        handler = FuncHandler({ ctx =>
            let request = ctx.request
            let response = router.handle(request.method, request.url.path, StringReader(request.body).readToEnd(),
                query: request.url.rawQuery ?? "", authorization: request.headers.getFirst("authorization") ?? "")
            ctx.responseBuilder.status(response.status).header("Content-Type", "application/json").body(response.body)
        })
    }

    public func register(_: String, _: HttpRequestHandler): Unit {}

    public func distribute(_: String): HttpRequestHandler {
        handler
    }
}
