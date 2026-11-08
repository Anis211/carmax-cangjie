package carmax_server.vendors

import std.collection.*
import std.env.*
import std.fs.*
import std.process.*
import carmax_server.storage.*

const VENDOR_TEST_DATABASE_URL = "postgresql://carmax:carmax@localhost:5432/carmax_cj_test"
const FAKE_PYTHON_SOURCE = "#!/bin/sh\nname=$(basename \"$2\" .py)\ndir=\"$FAKE_PYTHON_DIR\"\necho \"$name $3 $ROSSKO_AUTH_SESSION\" >> \"$dir/calls\"\ncat > \"$dir/$name.stdin\"\ncat \"$dir/$name.stdout\" 2>/dev/null\ncat \"$dir/$name.stderr\" >&2 2>/dev/null\nexit \"$(cat \"$dir/$name.exit\" 2>/dev/null || echo 0)\"\n"

class FakePython {
    let dir = "${getTempDirectory()}/carmax-fake-python"

    init() {
        if (exists(dir)) {
            remove(dir, recursive: true)
        }
        Directory.create(dir)
        File.writeTo("${dir}/python", FAKE_PYTHON_SOURCE.toArray())
        execute("chmod", ["755", "${dir}/python"])
        setVariable("PYTHON_EXE", "${dir}/python")
        setVariable("FAKE_PYTHON_DIR", dir)
    }

    func reset(): Unit {
        for (entry in Directory.readFrom(dir) where entry.name != "python") {
            remove(entry.path)
        }
        File.writeTo("${dir}/calls", Array<Byte>())
    }

    func answer(script: String, stdout!: String = "", stderr!: String = "", exit!: Int64 = 0): Unit {
        File.writeTo("${dir}/${script}.stdout", stdout.toArray())
        File.writeTo("${dir}/${script}.stderr", stderr.toArray())
        File.writeTo("${dir}/${script}.exit", "${exit}".toArray())
    }

    func calls(): Array<String> {
        String.fromUtf8(File.readFrom("${dir}/calls")).split("\n", removeEmpty: true) |> map { line: String =>
            line.trimAscii()
        } |> collectArray
    }

    func stdinOf(script: String): String {
        String.fromUtf8(File.readFrom("${dir}/${script}.stdin"))
    }

    func close(): Unit {
        removeVariable("PYTHON_EXE")
    }
}

func vendorTestDb(): Db {
    let db = Db(getVariable("TEST_DATABASE_URL") ?? VENDOR_TEST_DATABASE_URL)
    db.exec("set client_min_messages = warning; create schema if not exists vendor_test; set search_path to vendor_test; ${String.fromUtf8(File.readFrom("db/schema.sql"))}")
    db.exec("truncate rossko_auth, shatem_auth, alatrade, autotrade_auth")
    db
}

func failureOf(body: () -> Unit): ?VendorError {
    try {
        body()
        None
    } catch (e: VendorError) {
        e
    }
}
