package carmax_server.util

import std.regex.*

const MAX_EMAIL_LENGTH = 254
const EMAIL_LOCAL = "[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+(?:\\.[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+)*"
const EMAIL_LABEL = "[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?"
let EMAIL_PATTERN = Regex("^${EMAIL_LOCAL}@${EMAIL_LABEL}(?:\\.${EMAIL_LABEL})+$")
const MAPPED_IPV4_PREFIX = "::ffff:"

public func normalizeEmail(input: String): ?String {
    var value = input.trimAscii().toAsciiLower()
    while (value.endsWith(".")) {
        value = value[..value.size - 1]
    }
    if (value == "" || value.size > MAX_EMAIL_LENGTH || EMAIL_PATTERN.find(value).isNone()) {
        None
    } else {
        value
    }
}

public func maskEmail(email: String): String {
    let at = email.indexOf("@") ?? 0
    if (at < 1) {
        return "*" * email.size
    }
    let head = email[..min(2, at)]
    "${head}${"*" * max(1, at - head.size)}${email[at..]}"
}

public func normalizeIp(raw: String): String {
    var value = raw.trimAscii()
    if (value.startsWith("[")) {
        value = value[1..(value.indexOf("]") ?? value.size)]
    } else if (value.count(":") == 1) {
        value = value[..(value.indexOf(":") ?? value.size)]
    }
    value = value.split("%")[0]
    if (value.startsWith(MAPPED_IPV4_PREFIX)) { value[MAPPED_IPV4_PREFIX.size..] } else { value }
}
