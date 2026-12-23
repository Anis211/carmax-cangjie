package carmax_server

import std.env.*
import std.collection.*
import std.convert.*
import std.fs.*
import std.io.*
import stdx.encoding.json.*
import stdx.net.http.*
import carmax_server.http.*
import carmax_server.services.*
import carmax_server.storage.*
import carmax_server.util.*

const PORT: UInt16 = 8080
const DEFAULT_DATABASE_URL = "postgresql://carmax:carmax@localhost:5432/carmax_cj"

main(args: Array<String>): Unit {
    let db = Db(getVariable("DATABASE_URL") ?? DEFAULT_DATABASE_URL)
    if (args.contains("--reset")) {
        db.exec("set client_min_messages = warning; drop schema public cascade; create schema public;")
    }
    prepare(db)
    startCalendarTopUp(db)
    let auth = Auth(db, getVariable("ADMIN_PHONES") ?? "", getVariable("ADMIN_KEY"))
    let events = Events()
    let account = Account(db, auth, events)
    let maxibot = Maxibot(db, auth, events: events)
    let media = AdminMedia(db, auth, events)
    let telegram = TelegramBot(db, events, maxibot, TelegramApi(db))
    startStoryProcessor(db, events)
    startPartsSearchWorker(db, events)
    startTelegramTransport(telegram)
    let server = ServerBuilder().addr("0.0.0.0").port(PORT).distributor(Api(db, routes(db, auth, events, account, maxibot, media, telegram),
        auth, events, account, maxibot, media))
        .build()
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

func routes(db: Db, auth: Auth, events: Events, account: Account, maxibot: Maxibot, media: AdminMedia,
    telegram: TelegramBot): Router {
    let router = Router()
    router.finish = localizeResponse
    auth.register(router)
    account.register(router)
    Images(db).register(router)
    Platform(db, auth).register(router)
    Search(db, auth).register(router)
    CatalogService(db, auth, account).register(router)
    CartService(db, auth, account).register(router)
    Showcase(db, auth).register(router)
    maxibot.register(router)
    ProductDetails(db).register(router)
    MaxiChat(db, auth).register(router)
    AdminCustomers(db, auth, events).register(router)
    ShopSettingsService(db, auth).register(router)
    AdminOrders(db, auth, events).register(router)
    AdminBoard(db, auth, events).register(router)
    AdminWorkers(db, auth, events).register(router)
    AdminStock(db, auth).register(router)
    media.register(router)
    AdminReference(db, auth).register(router)
    AdminVinRecords(db, auth).register(router)
    LiveSessions(db, auth, events).register(router)
    SessionWorkRoutes(db, auth, events).register(router)
    SessionPartsRoutes(db, auth, events).register(router)
    PartsRequestRoutes(db, auth, events).register(router)
    OrderSelectionRoutes(db, auth, events).register(router)
    CommandCenterRoutes(db, auth, events).register(router)
    WorkerPortalRoutes(db, auth, events).register(router)
    AdminChatRoutes(db, auth).register(router)
    telegram.register(router)
    TelegramAccountRoutes(db, auth, telegram.api).register(router)
    router.get("/api/health", { _ =>
        let data = JsonObject()
        data.put("service", JsonString("carmax-server"))
        ok(data)
    })
    router
}

class Api <: HttpRequestDistributor {
    let handler: HttpRequestHandler

    init(db: Db, router: Router, auth: Auth, events: Events, account: Account, maxibot: Maxibot, media: AdminMedia) {
        handler = FuncHandler({ ctx =>
            let request = ctx.request
            let path = request.url.path
            let ip = clientIp(request)
            let authorization = request.headers.getFirst("authorization") ?? ""
            if (request.method == "GET" && (path == ACCOUNT_STREAM || path == ADMIN_STREAM || path == WORKER_STREAM)) {
                let stream = Request("GET", path, "", HashMap<String, String>(), request.url.rawQuery ?? "",
                    authorization, ip)
                if (let Some(refused) <- events.stream(ctx, stream, auth, db)) {
                    respond(ctx, refused)
                }
                return
            }
            if (request.method == "POST" && path == USER_QUESTION_PATH &&
                (request.headers.getFirst("accept") ?? "").contains("text/event-stream")) {
                let body = StringReader(request.body).readToEnd()
                let turn = Request("POST", path, body, HashMap<String, String>(), "", authorization, ip, baseUrl: baseUrl(request))
                if (let Some(refused) <- maxibot.streamUserQuestion(ctx, turn)) {
                    respond(ctx, refused)
                }
                return
            }
            if (request.method == "POST" && path == TRANSCRIBE_PATH) {
                respond(ctx, transcribeUpload(readUpTo(request.body, MAX_AUDIO_UPLOAD_BYTES + 1),
                    request.headers.getFirst("content-type") ?? "", ip))
                return
            }
            if (request.method == "POST" && path == VIN_LOOKUP_PATH &&
                (request.headers.getFirst("accept") ?? "").contains("text/event-stream")) {
                let body = StringReader(request.body).readToEnd()
                let lookup = Request("POST", path, body, HashMap<String, String>(), "", authorization, ip)
                if (let Some(refused) <- account.streamVinLookup(ctx, lookup)) {
                    respond(ctx, refused)
                }
                return
            }
            if (request.method == "PUT") {
                let upload = Request("PUT", path, "", HashMap<String, String>(), request.url.rawQuery ?? "", authorization, ip)
                respond(ctx, receiveUpload(media, upload, request.body, request.headers.getFirst("content-length").flatMap {
                    value: String => Int64.tryParse(value) }, request.headers.getFirst("content-type") ?? ""))
                return
            }
            let forwarded = HashMap<String, String>()
            for (name in ["range", "if-none-match", TELEGRAM_SECRET_HEADER]) {
                if (let Some(value) <- request.headers.getFirst(name)) {
                    forwarded[name] = value
                }
            }
            respond(ctx, router.handle(request.method, path, StringReader(request.body).readToEnd(),
                query: request.url.rawQuery ?? "", authorization: authorization, ip: ip, baseUrl: baseUrl(request),
                headers: forwarded))
        })
    }

    public func register(_: String, _: HttpRequestHandler): Unit {}

    public func distribute(_: String): HttpRequestHandler {
        handler
    }
}

func receiveUpload(media: AdminMedia, request: Request, body: InputStream, length: ?Int64, contentType: String): Response {
    try {
        media.upload(request, body, length, contentType) ?? fail(404, "not found")
    } catch (e: ApiError) {
        fail(e.status, e.message, data: e.data)
    } catch (e: Exception) {
        eprintln("PUT ${request.path} failed: ${e}")
        fail(500, "internal error")
    }
}

func respond(ctx: HttpContext, response: Response): Unit {
    ctx.responseBuilder.status(response.status)
    for ((name, value) in response.headers) {
        ctx.responseBuilder.header(name, value)
    }
    match (response.bytes) {
        case Some(bytes) => ctx.responseBuilder.body(bytes)
        case None => ctx.responseBuilder.header("Content-Type", "application/json").body(response.body)
    }
}

func readUpTo(stream: InputStream, limit: Int64): Array<Byte> {
    let bytes = ArrayList<Byte>()
    let chunk = Array<Byte>(65_536, repeat: 0)
    while (bytes.size < limit) {
        let read = stream.read(chunk)
        if (read <= 0) {
            break
        }
        bytes.add(all: chunk[..read])
    }
    bytes.toArray()
}

func baseUrl(request: HttpRequest): String {
    if (let Some(configured) <- getVariable("PUBLIC_BASE_URL")) {
        return configured
    }
    let proto = if (getVariable("AUTH_TRUST_PROXY") == "1") {
        request.headers.getFirst("x-forwarded-proto") ?? "http"
    } else {
        "http"
    }
    "${proto}://${request.headers.getFirst("host") ?? "localhost:${PORT}"}"
}

func clientIp(request: HttpRequest): String {
    if (getVariable("AUTH_TRUST_PROXY") == "1") {
        if (let Some(forwarded) <- request.headers.getFirst("x-forwarded-for")) {
            let first = forwarded.split(",")[0].trimAscii()
            if (first != "") {
                return normalizeIp(first)
            }
        }
    }
    normalizeIp(request.remoteAddr.toString())
}
