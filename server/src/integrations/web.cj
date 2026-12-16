package carmax_server.integrations

import std.collection.*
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

func boundedClient(url: String, timeout: Duration): Client {
    var tls = TlsClientConfig()
    tls.domain = URL.parse(url).hostName
    ClientBuilder().tlsConfig(tls).readTimeout(timeout).writeTimeout(timeout).connector({ address: SocketAddress =>
        let socket = TcpSocket(address)
        socket.connect(timeout: timeout)
        socket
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
