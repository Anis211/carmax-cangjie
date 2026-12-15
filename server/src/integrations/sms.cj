package carmax_server.integrations

import std.env.*
import stdx.encoding.json.*
import stdx.encoding.url.*

const TWILIO_API = "https://api.twilio.com/2010-04-01/Accounts"
const ENGAGELAB_CODES = "https://otp.api.engagelab.cc/v1/codes"
const ENGAGELAB_MESSAGES = "https://otp.api.engagelab.cc/v1/custom-messages"

func env(name: String): String {
    (getVariable(name) ?? "").trimAscii()
}

public func isProduction(): Bool {
    env("NODE_ENV") == "production"
}

func twilioReady(): Bool {
    env("TWILIO_ACCOUNT_SID").startsWith("AC") && env("TWILIO_AUTH_TOKEN") != "" &&
        (env("TWILIO_MESSAGING_SERVICE_SID") != "" || twilioFrom() != "")
}

func twilioFrom(): String {
    if (env("SMS_FROM") != "") { env("SMS_FROM") } else { env("TWILIO_FROM") }
}

func engagelabReady(): Bool {
    env("ENGAGELAB_DEV_KEY") != "" && env("ENGAGELAB_DEV_SECRET") != "" && env("ENGAGELAB_OTP_TEMPLATE_ID") != ""
}

public func smsProvider(): String {
    let requested = env("SMS_PROVIDER").toAsciiLower()
    match (requested) {
        case "twilio" | "engagelab" => requested
        case "console" where isProduction() =>
            throw IllegalStateException("SMS_PROVIDER=console is not allowed in production")
        case "console" => requested
        case "" | "auto" where engagelabReady() => "engagelab"
        case "" | "auto" where twilioReady() => "twilio"
        case "" | "auto" where isProduction() => throw IllegalStateException("No SMS provider is configured")
        case "" | "auto" => "console"
        case _ => throw IllegalStateException("Unknown SMS_PROVIDER: ${requested}")
    }
}

public func sendVerificationSms(phone: String, code: String): Unit {
    let body = "Carmax: your verification code is ${code}. It expires in 5 minutes. Do not share it with anyone."
    match (smsProvider()) {
        case "twilio" => twilio(phone, body)
        case "engagelab" => engagelab(phone, code)
        case _ => println("verification code for ${phone}: ${code}\n    sms: ${body}")
    }
}

public func smsNotificationsSupported(): Bool {
    try {
        match (smsProvider()) {
            case "engagelab" => engagelabReady() && env("ENGAGELAB_NOTIFY_TEMPLATE_ID") != ""
            case "twilio" => twilioReady()
            case _ => false
        }
    } catch (_: Exception) {
        false
    }
}

public func sendNotificationSms(phone: String, body: String): Bool {
    match (smsProvider()) {
        case "twilio" => twilio(phone, body)
        case "engagelab" => engagelabNotification(phone, body)
        case _ =>
            println("notification NOT delivered: console transport only prints\n    to ${phone}: ${body}")
            return false
    }
    true
}

func engagelabNotification(to: String, body: String): Unit {
    if (!engagelabReady()) {
        throw IllegalStateException("EngageLab is not configured")
    }
    if (env("ENGAGELAB_NOTIFY_TEMPLATE_ID") == "") {
        throw IllegalStateException("EngageLab notifications need ENGAGELAB_NOTIFY_TEMPLATE_ID")
    }
    let text = body.trimAscii()
    if (text == "") {
        throw IllegalStateException("EngageLab notification requires a body")
    }
    let params = JsonObject()
    params.put("text", JsonString(text))
    let template = JsonObject()
    template.put("id", JsonString(env("ENGAGELAB_NOTIFY_TEMPLATE_ID")))
    template.put("params", params)
    let payload = JsonObject()
    payload.put("to", JsonString(to))
    payload.put("channel", JsonString("sms"))
    payload.put("template", template)
    let reply = post(ENGAGELAB_MESSAGES, "application/json", payload.toString(),
        authorization: basicAuth(env("ENGAGELAB_DEV_KEY"), env("ENGAGELAB_DEV_SECRET")))
    if (!reply.ok) {
        throw IllegalStateException("EngageLab notification failed (HTTP ${reply.status}): ${engagelabHint(reply.body)}")
    }
}

func twilio(to: String, body: String): Unit {
    if (!twilioReady()) {
        throw IllegalStateException("Twilio is not configured")
    }
    let form = Form()
    form.add("To", to)
    form.add("Body", body)
    if (env("TWILIO_MESSAGING_SERVICE_SID") != "") {
        form.add("MessagingServiceSid", env("TWILIO_MESSAGING_SERVICE_SID"))
    } else {
        form.add("From", twilioFrom())
    }
    let sid = env("TWILIO_ACCOUNT_SID")
    let reply = post("${TWILIO_API}/${sid}/Messages.json", "application/x-www-form-urlencoded", form.toEncodeString(),
        authorization: basicAuth(sid, env("TWILIO_AUTH_TOKEN")))
    if (!reply.ok) {
        throw IllegalStateException("Twilio send failed (HTTP ${reply.status})")
    }
}

func engagelab(to: String, code: String): Unit {
    if (!engagelabReady()) {
        throw IllegalStateException("EngageLab is not configured")
    }
    let language = if (env("ENGAGELAB_OTP_LANGUAGE") == "") { "default" } else { env("ENGAGELAB_OTP_LANGUAGE") }
    let template = JsonObject()
    template.put("id", JsonString(env("ENGAGELAB_OTP_TEMPLATE_ID")))
    template.put("language", JsonString(language))
    let payload = JsonObject()
    payload.put("to", JsonString(to))
    payload.put("code", JsonString(code))
    payload.put("channel", JsonString("sms"))
    payload.put("template", template)
    let reply = post(ENGAGELAB_CODES, "application/json", payload.toString(),
        authorization: basicAuth(env("ENGAGELAB_DEV_KEY"), env("ENGAGELAB_DEV_SECRET")))
    if (!reply.ok) {
        throw IllegalStateException("EngageLab send failed (HTTP ${reply.status}): ${engagelabHint(reply.body)}")
    }
}

func engagelabHint(body: String): String {
    let code = try {
        JsonValue.fromStr(body).asObject().get("code")?.toString() ?? "?"
    } catch (_: Exception) {
        "?"
    }
    match (code) {
        case "2001" => "authentication failed (check ENGAGELAB_DEV_KEY / ENGAGELAB_DEV_SECRET)"
        case "2002" => "API key expired or disabled"
        case "2004" => "API key has no permission for this endpoint"
        case "3002" => "invalid request parameters"
        case "3003" => "business verification failed"
        case "3004" => "a code to this number is still valid in EngageLab"
        case "3005" => "EngageLab account balance is empty"
        case "3013" => "template is not approved yet"
        case "4001" => "template not found (check ENGAGELAB_OTP_TEMPLATE_ID)"
        case "5011" => "invalid phone number format"
        case "5012" => "number unreachable"
        case "5013" => "number is blacklisted"
        case "5014" => "content rejected"
        case "5015" => "message intercepted or rejected by the carrier"
        case "5017" => "no permission to send to mainland China"
        case "5018" => "phone is off or out of service"
        case "5020" => "number is unregistered"
        case _ => "code ${code}"
    }
}
