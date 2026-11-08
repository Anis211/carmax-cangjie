package carmax_server.vendors

import std.collection.*
import std.env.*
import std.fs.*
import std.math.*
import std.process.*
import std.regex.*
import std.sync.*
import std.time.*
import stdx.encoding.json.*
import carmax_server.util.*

foreign func kill(pid: Int32, signal: Int32): Int32

public const MAX_STDOUT_BYTES = 8 * 1024 * 1024
public const MAX_STDERR_BYTES = 256 * 1024
public const MAX_STDIN_BYTES = 1024 * 1024
const DIAGNOSTIC_TAIL_BYTES = 512
const STDERR_REPORT_BYTES = 8 * 1024
const READ_CHUNK_BYTES = 64 * 1024
const MIN_REDACTED_SECRET = 6
const STDIN_VERSION: Int64 = 1
const SIGTERM: Int32 = 15
const SIGKILL: Int32 = 9
const RUNNING: Int64 = 0
const TIMED_OUT: Int64 = 1
const OVERFLOWED: Int64 = 2
const SCRAPERS_DIR = "../scrapers"
const STDIN_THEN_EOF = "head -c \"$0\" | exec \"$@\""
let KILL_ESCALATION = Duration.second * 2
public let DEFAULT_DEADLINE = Duration.second * 30
const LADDER_ATTEMPTS = 3
const LADDER_BACKOFF = 1.7
let LADDER_FIRST_DELAY = Duration.millisecond * 700
let SSD_PATTERN = Regex("\\$\\*[^$\\s]{16,}\\$")
let TOKEN_PATTERN = Regex("\\b[A-Za-z0-9_-]{40,}\\b")

public class VendorError <: Exception {
    public VendorError(public let code: String, public let retryable: Bool, public let payload!: JsonValue = JsonNull(),
        public let diagnostic!: String = "") {
        super(code)
    }
}

public func deadlineIn(budget: Duration): MonoTime {
    MonoTime.now() + budget
}

public func remaining(deadline: MonoTime): Duration {
    deadline - MonoTime.now()
}

public func scraper(name: String): String {
    "${SCRAPERS_DIR}/${name}"
}

public func pythonExecutable(): String {
    if (let Some(configured) <- getVariable("PYTHON_EXE")) {
        return configured
    }
    let venv = "${SCRAPERS_DIR}/.venv/bin/python"
    if (exists(venv)) { venv } else { "python3" }
}

public func redactDiagnostic(text: String, secrets!: Array<String> = []): String {
    if (text.isEmpty()) {
        return text
    }
    var out = text
    for (secret in secrets where secret.size >= MIN_REDACTED_SECRET) {
        out = out.replace(secret, "[redacted]")
    }
    out = SSD_PATTERN.replace(out, "[redacted-ssd]")
    out = TOKEN_PATTERN.replace(out, "[redacted-token]")
    let runes = out.toRuneArray()
    if (runes.size <= DIAGNOSTIC_TAIL_BYTES) { out } else { String(runes[..DIAGNOSTIC_TAIL_BYTES]) }
}

public func runPython(script: String, deadline!: MonoTime = deadlineIn(DEFAULT_DEADLINE), timeout!: ?Duration = None,
    stdin!: ?JsonObject = None, args!: Array<String> = [], env!: Array<(String, String)> = [],
    redact!: Array<String> = [], maxStdoutBytes!: Int64 = MAX_STDOUT_BYTES): String {
    let left = remaining(deadline)
    if (left <= Duration.Zero) {
        throw VendorError("deadline_exceeded", false)
    }
    let input = stdin.map { document =>
        document.put("v", JsonInt(STDIN_VERSION))
        "${document.toString()}\n".toArray()
    }
    if ((input?.size ?? 0) > MAX_STDIN_BYTES) {
        throw VendorError("stdin_too_large", false)
    }
    let child = try {
        let command = [pythonExecutable(), "-u", script].concat(args)
        match (input) {
            case Some(bytes) => launch("setsid", ["sh", "-c", STDIN_THEN_EOF, "${bytes.size}"].concat(command),
                environment: childEnvironment(env), stdIn: Pipe, stdOut: Pipe, stdErr: Pipe)
            case None => launch("setsid", command, environment: childEnvironment(env), stdIn: Discard, stdOut: Pipe,
                stdErr: Pipe)
        }
    } catch (e: Exception) {
        throw VendorError("spawn_error:${e.message}", false)
    }
    let outcome = AtomicInt64(RUNNING)
    let killer = Timer.once(min(timeout ?? left, left)) {
        => if (outcome.compareAndSwap(RUNNING, TIMED_OUT)) { killTree(child.pid) }
    }
    let stderrTail = spawn { drainStderr(child) }
    if (let Some(bytes) <- input) {
        spawn {
            try {
                child.stdInPipe.write(bytes)
                child.stdInPipe.flush()
            } catch (_: Exception) {}
        }
    }
    let stdout = ArrayList<Byte>()
    let chunk = Array<Byte>(READ_CHUNK_BYTES, repeat: 0)
    while (true) {
        let read = try { child.stdOutPipe.read(chunk) } catch (_: Exception) { 0 }
        if (read <= 0) {
            break
        }
        if (stdout.size + read > maxStdoutBytes) {
            stdout.clear()
            if (outcome.compareAndSwap(RUNNING, OVERFLOWED)) {
                killTree(child.pid)
            }
            break
        }
        stdout.add(all: chunk[..read])
    }
    let code = child.wait()
    killer.cancel()
    let stderr = stderrTail.get()
    let stderrRunes = stderr.toRuneArray()
    let diagnostic = redactDiagnostic(String(stderrRunes[max(0, stderrRunes.size - DIAGNOSTIC_TAIL_BYTES)..]),
        secrets: redact)
    let finished = outcome.load()
    if (finished == TIMED_OUT) {
        throw if (remaining(deadline) <= Duration.Zero) {
            VendorError("deadline_exceeded", false)
        } else {
            VendorError("network", true)
        }
    }
    if (finished == OVERFLOWED) {
        throw VendorError("output_too_large", false)
    }
    if (code != 0) {
        throw VendorError("nonzero_exit", false, payload: lastJsonLine(stderr), diagnostic: diagnostic)
    }
    try {
        String.fromUtf8(stdout.toArray()).trimAscii()
    } catch (_: Exception) {
        throw VendorError("contract_violation", false)
    }
}

public func withVendorRetries<T>(stopWhen: (VendorError) -> Bool, body: () -> T): T {
    var delay = LADDER_FIRST_DELAY
    var failure = VendorError("retries_exhausted", true)
    for (attempt in 1..=LADDER_ATTEMPTS) {
        try {
            return body()
        } catch (e: VendorError) {
            failure = e
            if (stopWhen(e)) {
                throw e
            }
        }
        if (attempt < LADDER_ATTEMPTS) {
            sleep(delay)
            delay = Duration.millisecond * Int64(ceil(Float64(delay.toMilliseconds()) * LADDER_BACKOFF))
        }
    }
    throw failure
}

public func callPython(script: String, deadline!: MonoTime = deadlineIn(DEFAULT_DEADLINE), timeout!: ?Duration = None,
    stdin!: ?JsonObject = None, args!: Array<String> = [], env!: Array<(String, String)> = [],
    redact!: Array<String> = []): JsonObject {
    parseContract(runPython(script, deadline: deadline, timeout: timeout, stdin: stdin, args: args, env: env,
        redact: redact))
}

public func parseContract(stdout: String): JsonObject {
    let parsed = try {
        JsonValue.fromStr(stdout).asObject()
    } catch (_: Exception) {
        throw VendorError("contract_violation", false)
    }
    if (let Some(failure) <- pythonFailure(parsed)) {
        throw failure
    }
    if (!(parsed.get("ok")?.asBool().getValue() ?? false)) {
        throw VendorError("contract_violation", false)
    }
    parsed
}

public func pythonFailure(payload: JsonObject): ?VendorError {
    let ok = try { payload.get("ok")?.asBool().getValue() } catch (_: Exception) { None<Bool> }
    let error = try { payload.get("error")?.asString().getValue() } catch (_: Exception) { payload.get("error")?.toString() }
    if (ok != Some(false) && (error ?? "") == "") {
        return None
    }
    let retryable = try { payload.get("retryable")?.asBool().getValue() } catch (_: Exception) { None<Bool> }
    VendorError(if ((error ?? "") == "") { "unknown_python_error" } else { error ?? "" }, retryable ?? true,
        payload: payload)
}

func childEnvironment(extra: Array<(String, String)>): HashMap<String, String> {
    let environment = HashMap<String, String>()
    for ((name, value) in getVariables()) {
        environment[name] = value
    }
    environment["PYTHONUNBUFFERED"] = "1"
    environment["PYTHONUTF8"] = "1"
    for ((name, value) in extra) {
        environment[name] = value
    }
    environment
}

func drainStderr(child: SubProcess): String {
    var tail = Array<Byte>()
    var total = 0
    let chunk = Array<Byte>(READ_CHUNK_BYTES, repeat: 0)
    while (true) {
        let read = try { child.stdErrPipe.read(chunk) } catch (_: Exception) { 0 }
        if (read <= 0) {
            break
        }
        total += read
        if (total <= MAX_STDERR_BYTES) {
            let combined = tail.concat(chunk[..read])
            tail = combined[max(0, combined.size - STDERR_REPORT_BYTES)..]
        }
    }
    var start = 0
    while (start < tail.size && (tail[start] & 0xC0) == 0x80) {
        start++
    }
    try { String.fromUtf8(tail[start..]) } catch (_: Exception) { "" }
}

func lastJsonLine(text: String): JsonValue {
    let lines = text.split("\n")
    for (i in lines.size - 1..=0 : -1) {
        let line = lines[i].trimAscii()
        if (line.startsWith("{")) {
            try {
                return JsonValue.fromStr(line).asObject()
            } catch (_: Exception) {}
        }
    }
    JsonNull()
}

func killTree(pid: Int64): Unit {
    unsafe { kill(Int32(-pid), SIGTERM) }
    Timer.once(KILL_ESCALATION) {
        => unsafe { kill(Int32(-pid), SIGKILL) }
    }
}
