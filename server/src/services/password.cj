package carmax_server.services

import std.collection.*
import std.convert.*
import std.unicode.*
import stdx.crypto.crypto.*
import stdx.crypto.digest.*
import stdx.encoding.base64.*

public const PASSWORD_MIN_LENGTH = 8
public const PASSWORD_MAX_BYTES = 72
const PASSWORD_HASH_SCHEME = "pbkdf2_sha256"
const PASSWORD_ITERATIONS = 210_000
const PASSWORD_SALT_BYTES: Int32 = 16
const PASSWORD_KEY_BYTES = 32
const PHONE_DIGITS_COMPARED = 10

public let PASSWORD_TOO_SHORT = "Пароль должен быть не короче ${PASSWORD_MIN_LENGTH} символов."
public let PASSWORD_TOO_LONG = "Пароль слишком длинный."
public let PASSWORD_MISMATCH = "Пароли не совпадают."
public let PASSWORD_SAME_AS_CONTACT = "Пароль не должен совпадать с телефоном или почтой."

let passwordSalts = SecureRandom()
let DUMMY_PASSWORD_HASH = hashPassword("no-account-${passwordSalts.nextUInt64()}")

public func validatePassword(password: String, phone!: String = "", email!: String = ""): ?String {
    if (password.toRuneArray().size < PASSWORD_MIN_LENGTH) {
        return PASSWORD_TOO_SHORT
    }
    if (password.size > PASSWORD_MAX_BYTES) {
        return PASSWORD_TOO_LONG
    }
    let lowered = password.trimAscii().toLower()
    let phoneDigits = digitsOf(phone)
    let passwordDigits = digitsOf(password)
    var bare = lowered
    for (mark in [" ", "(", ")", "+", "-"]) {
        bare = bare.replace(mark, "")
    }
    if (phoneDigits != "" && passwordDigits.size >= PHONE_DIGITS_COMPARED && passwordDigits == bare &&
        phoneDigits.endsWith(passwordDigits[passwordDigits.size - PHONE_DIGITS_COMPARED..])) {
        return PASSWORD_SAME_AS_CONTACT
    }
    let localPart = (email.split("@") |> first).map { part: String => part.toLower() } ?? ""
    if (localPart != "" && (lowered == localPart || lowered == email.toLower())) {
        return PASSWORD_SAME_AS_CONTACT
    }
    None
}

func pbkdf2(password: String, salt: Array<Byte>, iterations: Int64): Array<Byte> {
    let mac = HMAC(password.toArray(), HashType.SHA256)
    mac.write(salt)
    mac.write([0u8, 0u8, 0u8, 1u8])
    var block = mac.finish()
    let key = block.clone()
    for (_ in 1..iterations) {
        mac.reset()
        mac.write(block)
        block = mac.finish()
        for (i in 0..PASSWORD_KEY_BYTES) {
            key[i] = key[i] ^ block[i]
        }
    }
    key
}

public func hashPassword(password: String): String {
    let salt = passwordSalts.nextBytes(PASSWORD_SALT_BYTES)
    let key = toBase64String(pbkdf2(password, salt, PASSWORD_ITERATIONS))
    "${PASSWORD_HASH_SCHEME}$${PASSWORD_ITERATIONS}$${toBase64String(salt)}$${key}"
}

func storedHashMatches(password: String, stored: String): Bool {
    let parts = stored.split("$")
    if (parts.size != 4 || parts[0] != PASSWORD_HASH_SCHEME) {
        return false
    }
    let iterations = Int64.tryParse(parts[1]) ?? return false
    let salt = fromBase64String(parts[2]) ?? return false
    let expected = fromBase64String(parts[3]) ?? return false
    iterations > 0 && expected.size == PASSWORD_KEY_BYTES && HMAC.equal(pbkdf2(password, salt, iterations), expected)
}

public func passwordMatches(password: String, stored: ?String): Bool {
    match (stored) {
        case Some(hash) where hash != "" => storedHashMatches(password, hash)
        case _ =>
            storedHashMatches(password, DUMMY_PASSWORD_HASH)
            false
    }
}
