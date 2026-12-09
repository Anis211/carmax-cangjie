package carmax_server.integrations

import std.collection.*
import std.net.*
import std.random.*
import std.convert.*
import stdx.encoding.base64.*
import stdx.net.tls.*

const DEFAULT_SMTP_PORT: UInt16 = 587
const IMPLICIT_TLS_PORT: UInt16 = 465
let SMTP_TIMEOUT = Duration.second * 30
const DEFAULT_FROM = "no-reply@carmax.local"
const REPLY_BUFFER = 4096
const CRLF = "\r\n"

public struct Mail {
    Mail(public let to: String, public let subject: String, public let text: String, public let html: String) {}
}

func smtpPort(): UInt16 {
    UInt16.tryParse(env("SMTP_PORT")) ?? DEFAULT_SMTP_PORT
}

func smtpReady(): Bool {
    env("SMTP_HOST") != "" && env("EMAIL_FROM") != ""
}

public func emailProvider(): String {
    let requested = env("EMAIL_PROVIDER").toAsciiLower()
    match (requested) {
        case "smtp" => requested
        case "console" where isProduction() =>
            throw IllegalStateException("EMAIL_PROVIDER=console is not allowed in production")
        case "console" => requested
        case "" | "auto" where smtpReady() => "smtp"
        case "" | "auto" where isProduction() => throw IllegalStateException("No email provider is configured")
        case "" | "auto" => "console"
        case _ => throw IllegalStateException("Unknown EMAIL_PROVIDER: ${requested}")
    }
}

public func sendNotificationEmail(email: String, subject: String, body: String): Unit {
    let mail = Mail(email, subject, body, "<!doctype html>\n<html><body><p>${body.replace("&", "&amp;").replace("<", "&lt;")}</p></body></html>")
    match (emailProvider()) {
        case "smtp" => sendSmtp(mail)
        case _ => println("notification for ${email}\n    email: ${subject}")
    }
}

public func sendVerificationEmail(email: String, code: String): Unit {
    let text = "Your verification code is:\n\n${code}\n\nThis code expires in 5 minutes.\n" +
        "If you did not request it, you can ignore this email."
    let html = "<!doctype html>\n<html><body style=\"margin:0;padding:24px;background:#f6f7f9;" +
        "font-family:-apple-system,Segoe UI,Roboto,Helvetica,Arial,sans-serif;color:#14161a\">\n" +
        "  <div style=\"max-width:440px;margin:0 auto;background:#ffffff;border:1px solid #e6e8ec;" +
        "border-radius:14px;padding:28px\">\n" +
        "    <p style=\"margin:0 0 18px;font-size:14px;color:#5b6270\">Your verification code is:</p>\n" +
        "    <p style=\"margin:0 0 18px;font-size:32px;font-weight:700;letter-spacing:8px;" +
        "font-family:ui-monospace,SFMono-Regular,Menlo,monospace\">${code}</p>\n" +
        "    <p style=\"margin:0 0 6px;font-size:13px;color:#5b6270\">This code expires in 5 minutes.</p>\n" +
        "    <p style=\"margin:0;font-size:13px;color:#5b6270\">If you did not request it, you can ignore this email.</p>\n" +
        "  </div>\n</body></html>"
    let mail = Mail(email, "${code} is your Carmax verification code", text, html)
    match (emailProvider()) {
        case "smtp" => sendSmtp(mail)
        case _ => println("verification code for ${email}: ${code}\n    email: ${mail.subject}")
    }
}

public func sendSmtp(mail: Mail): Unit {
    if (!smtpReady()) {
        throw IllegalStateException("SMTP is not configured")
    }
    let port = smtpPort()
    let host = env("SMTP_HOST")
    let tcp = TcpSocket(host, port)
    tcp.readTimeout = SMTP_TIMEOUT
    tcp.writeTimeout = SMTP_TIMEOUT
    tcp.connect(timeout: SMTP_TIMEOUT)
    let implicit = env("SMTP_SECURE") == "1" || port == IMPLICIT_TLS_PORT
    var line: StreamingSocket = if (implicit) { secure(tcp, host) } else { tcp }
    try {
        expect(line, 220)
        var features = command(line, "EHLO carmax", 250)
        if (!implicit && features.contains("STARTTLS")) {
            command(line, "STARTTLS", 220)
            line = secure(tcp, host)
            features = command(line, "EHLO carmax", 250)
        }
        if (env("SMTP_USER") != "") {
            command(line, "AUTH LOGIN", 334)
            command(line, toBase64String(env("SMTP_USER").toArray()), 334)
            command(line, toBase64String(env("SMTP_PASSWORD").toArray()), 235)
        }
        command(line, "MAIL FROM:<${address(fromHeader())}>", 250)
        command(line, "RCPT TO:<${mail.to}>", 250)
        command(line, "DATA", 354)
        command(line, "${message(mail).replace("\n.", "\n..")}${CRLF}.", 250)
        command(line, "QUIT", 221)
    } finally {
        line.close()
    }
}

func secure(tcp: TcpSocket, host: String): TlsSocket {
    var config = TlsClientConfig()
    config.domain = host
    let tls = TlsSocket.client(tcp, clientConfig: config)
    tls.handshake()
    tls
}

func fromHeader(): String {
    if (env("EMAIL_FROM") == "") { DEFAULT_FROM } else { env("EMAIL_FROM") }
}

func address(header: String): String {
    match ((header.indexOf("<"), header.indexOf(">"))) {
        case (Some(open), Some(close)) where open < close => header[open + 1..close]
        case _ => header
    }
}

public func message(mail: Mail): String {
    let boundary = "carmax-${Random().nextUInt64()}"
    let lines = ArrayList<String>([
        "From: ${fromHeader()}", "To: ${mail.to}", "Subject: =?UTF-8?B?${toBase64String(mail.subject.toArray())}?=",
        "MIME-Version: 1.0",
        "Content-Type: multipart/alternative; boundary=\"${boundary}\"", "",
        "--${boundary}", "Content-Type: text/plain; charset=UTF-8", "Content-Transfer-Encoding: base64", "",
        wrapped(toBase64String(mail.text.toArray())),
        "--${boundary}", "Content-Type: text/html; charset=UTF-8", "Content-Transfer-Encoding: base64", "",
        wrapped(toBase64String(mail.html.toArray())),
        "--${boundary}--"
    ])
    String.join(lines.toArray(), delimiter: CRLF)
}

func wrapped(base64: String): String {
    let lines = ArrayList<String>()
    var start = 0
    while (start < base64.size) {
        lines.add(base64[start..min(start + 76, base64.size)])
        start += 76
    }
    String.join(lines.toArray(), delimiter: CRLF)
}

func command(socket: StreamingSocket, text: String, code: Int64): String {
    socket.write("${text}${CRLF}".toArray())
    expect(socket, code)
}

public func expect(socket: StreamingSocket, code: Int64): String {
    let reply = StringBuilder()
    let buffer = Array<Byte>(REPLY_BUFFER, repeat: 0)
    while (!complete(reply.toString())) {
        let read = socket.read(buffer)
        if (read <= 0) {
            throw IllegalStateException("SMTP connection closed")
        }
        reply.append(String.fromUtf8(buffer[..read]))
    }
    let text = reply.toString()
    if (!text.startsWith(code.toString())) {
        throw IllegalStateException("SMTP expected ${code}, got: ${text.trimAscii().split(CRLF)[0]}")
    }
    text
}

func complete(reply: String): Bool {
    let lines = reply.split(CRLF, removeEmpty: true)
    reply.endsWith(CRLF) && !lines.isEmpty() && lines[lines.size - 1].size >= 4 && lines[lines.size - 1][3] == b' '
}
