package carmax_server.integrations

import std.collection.*
import std.convert.*
import std.env.*
import std.io.*
import std.net.*
import stdx.encoding.base64.*
import stdx.encoding.url.*
import stdx.net.http.*
import stdx.net.tls.*

let HTTP_TIMEOUT = Duration.second * 40
const READ_CHUNK_BYTES = 8192

public struct WebReply {
    public WebReply(public let status: UInt16, public let body: String) {}

    public prop ok: Bool {
        get() { status >= 200 && status < 300 }
    }
}

const HTTPS_PORT: UInt16 = 443
const HTTP_PORT: UInt16 = 80
const TUNNEL_HEADER_END = "\r\n\r\n"

func bypassesProxy(host: String): Bool {
    let entries = (getVariable("NO_PROXY") ?? getVariable("no_proxy") ?? "").split(",")
    entries |> map { entry: String => entry.trimAscii().trimStart(".") } |> filter { entry: String => entry != "" } |>
        any { entry: String => host == entry || host.endsWith(".${entry}") }
}

func outboundProxy(host: String): ?String {
    let proxy = (getVariable("HTTPS_PROXY") ?? getVariable("https_proxy") ?? "").trimAscii()
    if (proxy == "" || bypassesProxy(host)) { None } else { proxy }
}

func tunnel(proxy: String, host: String, port: UInt16, timeout: Duration): TcpSocket {
    let proxyUrl = URL.parse(proxy)
    let socket = TcpSocket(proxyUrl.hostName, UInt16.parse(proxyUrl.port))
    socket.connect(timeout: timeout)
    socket.write("CONNECT ${host}:${port} HTTP/1.1\r\nHost: ${host}:${port}${TUNNEL_HEADER_END}".toArray())
    let reply = ArrayList<Byte>()
    let next = Array<Byte>(1, repeat: 0)
    while (!String.fromUtf8(reply.toArray()).endsWith(TUNNEL_HEADER_END)) {
        if (socket.read(next) <= 0) {
            socket.close()
            throw IOException("proxy closed the tunnel to ${host}")
        }
        reply.add(next[0])
    }
    let status = String.fromUtf8(reply.toArray())
    if (!status.startsWith("HTTP/1.1 200") && !status.startsWith("HTTP/1.0 200")) {
        socket.close()
        throw IOException("proxy refused the tunnel to ${host}")
    }
    socket
}

func boundedClient(url: String, timeout: Duration): Client {
    let target = URL.parse(url)
    let host = target.hostName
    let port = if (target.port != "") {
        UInt16.parse(target.port)
    } else if (target.scheme == "https") {
        HTTPS_PORT
    } else {
        HTTP_PORT
    }
    var tls = TlsClientConfig()
    tls.domain = host
    let proxy = outboundProxy(host)
    ClientBuilder().noProxy().tlsConfig(tls).readTimeout(timeout).writeTimeout(timeout).connector({ address: SocketAddress =>
        match (proxy) {
            case Some(through) => tunnel(through, host, port, timeout)
            case None =>
                let socket = TcpSocket(address)
                socket.connect(timeout: timeout)
                socket
        }
    }).build()
}

public func basicAuth(user: String, secret: String): String {
    "Basic ${toBase64String("${user}:${secret}".toArray())}"
}

public func post(url: String, contentType: String, body: String, authorization!: String = "",
    headers!: Array<(String, String)> = [], timeout!: Duration = HTTP_TIMEOUT): WebReply {
    let client = boundedClient(url, timeout)
    try {
        let builder = HttpRequestBuilder().url(url).method("POST").header("Content-Type", contentType).body(body)
        if (authorization != "") {
            builder.header("Authorization", authorization)
        }
        for ((name, value) in headers) {
            builder.header(name, value)
        }
        let response = client.send(builder.build())
        WebReply(response.status, StringReader(response.body).readToEnd())
    } finally {
        client.close()
    }
}

public class WebBytes {
    public WebBytes(public let status: UInt16, public let contentType: String, public let bytes: Array<Byte>) {}
}

public func getBytes(url: String, headers: Array<(String, String)>, maxBytes: Int64, timeout: Duration): WebBytes {
    let client = boundedClient(url, timeout)
    try {
        let builder = HttpRequestBuilder().url(url).method("GET")
        for ((name, value) in headers) {
            builder.header(name, value)
        }
        let response = client.send(builder.build())
        let received = ArrayList<Byte>()
        let chunk = Array<Byte>(READ_CHUNK_BYTES, repeat: 0)
        while (received.size <= maxBytes) {
            let count = response.body.read(chunk)
            if (count <= 0) {
                break
            }
            received.add(all: chunk[..count])
        }
        WebBytes(response.status, response.headers.getFirst("content-type") ?? "", received.toArray())
    } finally {
        client.close()
    }
}
