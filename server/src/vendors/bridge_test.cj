package carmax_server.vendors

import std.env.*
import std.fs.*
import std.time.*
import std.unittest.*
import std.unittest.testmacro.*
import stdx.encoding.json.*

const ROSSKO_SSD = "$*KwFxdmFYcWJyYnV3cHp0aGNpcWJ4dHB3$"
const LONG_TOKEN = "abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGH"

func pythonScript(name: String, source: String): String {
    let path = "${getTempDirectory()}/carmax-bridge-${name}.py"
    File.writeTo(path, source.toArray())
    path
}

func processAlive(pid: String): Bool {
    exists("/proc/${pid}") && !String.fromUtf8(File.readFrom("/proc/${pid}/stat")).contains(") Z ")
}

@Test
class BridgeTest {
    @TestCase
    func passesTheStdinContractAndParsesOkResults(): Unit {
        let echo = pythonScript("echo", "import json, sys\nd = json.load(sys.stdin)\nprint(json.dumps({'ok': True, 'v': d['v'], 'vin': d['vin']}))\n")
        let stdin = JsonObject()
        stdin.put("vin", JsonString("JT2BF22K1W0123456"))
        let result = callPython(echo, stdin: stdin)
        @Expect(result.getFields()["v"].toString(), "1")
        @Expect(result.getFields()["vin"].asString().getValue(), "JT2BF22K1W0123456")
    }

    @TestCase
    func turnsStructuredPythonErrorsIntoVendorErrors(): Unit {
        let refused = pythonScript("refused", "print('{\"ok\": false, \"error\": \"auth_expired\", \"retryable\": false}')\n")
        let error = failureOf({ => callPython(refused) })
        @Expect(error?.code, Some("auth_expired"))
        @Expect(error?.retryable, Some(false))
        let silent = pythonScript("silent", "print('{\"ok\": false}')\n")
        @Expect(failureOf({ => callPython(silent) })?.code, Some("unknown_python_error"))
        @Expect(failureOf({ => callPython(silent) })?.retryable, Some(true))
        let shapeless = pythonScript("shapeless", "print('[1, 2]')\n")
        @Expect(failureOf({ => callPython(shapeless) })?.code, Some("contract_violation"))
    }

    @TestCase
    func rejectsNonzeroExitEvenWithSuccessShapedStdoutAndRedactsStderr(): Unit {
        let crash = pythonScript("crash",
            "import sys\nprint('{\"ok\": true}')\nsys.stderr.write('login hunter22 ssd ${ROSSKO_SSD} token ${LONG_TOKEN}')\nsys.exit(3)\n")
        let error = failureOf({ => runPython(crash, redact: ["hunter22"]) })
        @Expect(error?.code, Some("nonzero_exit"))
        let diagnostic = error?.diagnostic ?? ""
        @Expect(diagnostic.contains("hunter22"), false)
        @Expect(diagnostic.contains("[redacted]"), true)
        @Expect(diagnostic.contains("[redacted-ssd]"), true)
        @Expect(diagnostic.contains("[redacted-token]"), true)
    }

    @TestCase
    func killsTheWholeProcessTreeAtTheDeadline(): Unit {
        let pidFile = "${getTempDirectory()}/carmax-bridge-grandchild.pid"
        let hang = pythonScript("hang",
            "import subprocess, time\np = subprocess.Popen(['sleep', '30'])\nopen('${pidFile}', 'w').write(str(p.pid))\ntime.sleep(30)\n")
        let started = MonoTime.now()
        let error = failureOf({ => runPython(hang, deadline: deadlineIn(Duration.second * 2)) })
        @Expect(error?.code, Some("deadline_exceeded"))
        @Expect(MonoTime.now() - started < Duration.second * 6, true)
        sleep(Duration.second * 3)
        @Expect(processAlive(String.fromUtf8(File.readFrom(pidFile)).trimAscii()), false)
    }

    @TestCase
    func reportsAnAttemptTimeoutBeforeTheDeadlineAsRetryableNetwork(): Unit {
        let slow = pythonScript("slow", "import time\ntime.sleep(30)\n")
        let error = failureOf({ => runPython(slow, deadline: deadlineIn(Duration.second * 20), timeout: Duration.second) })
        @Expect(error?.code, Some("network"))
        @Expect(error?.retryable, Some(true))
    }

    @TestCase
    func boundsStdoutAndStdin(): Unit {
        let flood = pythonScript("flood", "import sys\nsys.stdout.write('x' * (2 * 1024 * 1024))\n")
        @Expect(failureOf({ => runPython(flood, maxStdoutBytes: 1024 * 1024) })?.code, Some("output_too_large"))
        let huge = JsonObject()
        huge.put("ssd", JsonString("s" * (MAX_STDIN_BYTES + 1)))
        @Expect(failureOf({ => runPython(flood, stdin: huge) })?.code, Some("stdin_too_large"))
        @Expect(failureOf({ => runPython(flood, deadline: deadlineIn(Duration.Zero)) })?.code, Some("deadline_exceeded"))
    }

    @TestCase
    func capsDiagnosticsAt512Characters(): Unit {
        @Expect(redactDiagnostic("e " * 1000).size, 512)
        @Expect(redactDiagnostic("e" * 2000), "[redacted-token]")
        @Expect(redactDiagnostic("secret hunter2", secrets: ["hunter2"]), "secret [redacted]")
        @Expect(redactDiagnostic("tiny abcde", secrets: ["abcde"]), "tiny abcde")
        @Expect(redactDiagnostic(""), "")
        @Expect(redactDiagnostic("a ${"x" * 40} b ${"y" * 40}"), "a [redacted-token] b [redacted-token]")
    }
}
