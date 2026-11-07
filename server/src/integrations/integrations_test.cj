package carmax_server.integrations

import std.collection.*
import std.env.*
import std.net.*
import std.unittest.*
import std.unittest.testmacro.*

@Test
class IntegrationsTest {
    @TestCase
    func talksSmtpToAPlainServer(): Unit {
        let server = TcpServerSocket(bindAt: 0)
        server.bind()
        let port = (server.localAddress as IPSocketAddress).getOrThrow().port
        let commands = ArrayList<String>()
        let done = spawn {
            let client = server.accept()
            let reply = { text: String => client.write("${text}\r\n".toArray()) }
            let buffer = Array<Byte>(65536, repeat: 0)
            reply("220 fake ESMTP")
            var data = false
            while (true) {
                let read = client.read(buffer)
                if (read <= 0) {
                    break
                }
                let text = String.fromUtf8(buffer[..read])
                commands.add(text)
                if (data) {
                    if (text.endsWith("\r\n.\r\n")) {
                        data = false
                        reply("250 queued")
                    }
                } else if (text.startsWith("EHLO")) {
                    reply("250-fake\r\n250 AUTH LOGIN")
                } else if (text.startsWith("AUTH") || commands.size == 3) {
                    reply("334 VXNlcm5hbWU6")
                } else if (commands.size == 4) {
                    reply("235 ok")
                } else if (text.startsWith("DATA")) {
                    data = true
                    reply("354 go")
                } else if (text.startsWith("QUIT")) {
                    reply("221 bye")
                    break
                } else {
                    reply("250 ok")
                }
            }
            client.close()
        }
        setVariable("SMTP_HOST", "127.0.0.1")
        setVariable("SMTP_PORT", port.toString())
        setVariable("SMTP_USER", "mailer")
        setVariable("SMTP_PASSWORD", "secret")
        setVariable("EMAIL_FROM", "Carmax <no-reply@carmax.kz>")
        sendSmtp(Mail("aigul@example.kz", "Код 123456", ".hidden line\nshown", "<p>hi</p>"))
        done.get()
        server.close()
        let session = String.join(commands.toArray(), delimiter: "")
        @Expect(session.contains("MAIL FROM:<no-reply@carmax.kz>"), true)
        @Expect(session.contains("RCPT TO:<aigul@example.kz>"), true)
        @Expect(session.contains("bWFpbGVy"), true)
        @Expect(session.contains("Subject: =?UTF-8?B?"), true)
        @Expect(session.contains("QUIT"), true)
        @Expect(emailProvider(), "smtp")
        removeVariable("SMTP_HOST")
        @Expect(emailProvider(), "console")
    }

    @TestCase
    func picksSmsProviderFromEnvironment(): Unit {
        @Expect(smsProvider(), "console")
        setVariable("SMS_PROVIDER", "pigeon")
        var refused = false
        try {
            smsProvider()
        } catch (_: IllegalStateException) {
            refused = true
        }
        @Expect(refused, true)
        setVariable("SMS_PROVIDER", "twilio")
        var unconfigured = false
        try {
            sendVerificationSms("+77011000001", "123456")
        } catch (_: IllegalStateException) {
            unconfigured = true
        }
        @Expect(unconfigured, true)
        removeVariable("SMS_PROVIDER")
    }
}
