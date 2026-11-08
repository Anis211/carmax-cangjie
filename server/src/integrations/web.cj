package carmax_server.integrations

import std.io.*
import stdx.encoding.base64.*
import stdx.net.http.*
import stdx.net.tls.*

let HTTP_TIMEOUT = Duration.second * 40

public struct WebReply {
    public WebReply(public let status: UInt16, public let body: String) {}

    public prop ok: Bool {
        get() { status >= 200 && status < 300 }
    }
}

public func basicAuth(user: String, secret: String): String {
    "Basic ${toBase64String("${user}:${secret}".toArray())}"
}

public func post(url: String, contentType: String, body: String, authorization!: String = "",
    headers!: Array<(String, String)> = [], timeout!: Duration = HTTP_TIMEOUT): WebReply {
    let client = ClientBuilder().tlsConfig(TlsClientConfig()).readTimeout(timeout).writeTimeout(timeout).build()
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
