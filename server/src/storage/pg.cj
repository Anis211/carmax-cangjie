package carmax_server.storage

import std.sync.*
import stdx.encoding.json.*

foreign func PQconnectdb(conninfo: CString): CPointer<Unit>
foreign func PQstatus(conn: CPointer<Unit>): Int32
foreign func PQerrorMessage(conn: CPointer<Unit>): CString
foreign func PQfinish(conn: CPointer<Unit>): Unit
foreign func PQexec(conn: CPointer<Unit>, command: CString): CPointer<Unit>
foreign func PQexecParams(conn: CPointer<Unit>, command: CString, nParams: Int32, paramTypes: CPointer<UInt32>,
    paramValues: CPointer<CString>, paramLengths: CPointer<Int32>, paramFormats: CPointer<Int32>,
    resultFormat: Int32): CPointer<Unit>
foreign func PQresultStatus(res: CPointer<Unit>): Int32
foreign func PQresultErrorMessage(res: CPointer<Unit>): CString
foreign func PQntuples(res: CPointer<Unit>): Int32
foreign func PQgetvalue(res: CPointer<Unit>, row: Int32, column: Int32): CString
foreign func PQgetisnull(res: CPointer<Unit>, row: Int32, column: Int32): Int32
foreign func PQclear(res: CPointer<Unit>): Unit

const CONNECTION_OK: Int32 = 0
const PGRES_COMMAND_OK: Int32 = 1
const PGRES_TUPLES_OK: Int32 = 2

public class PgError <: Exception {
    public init(message: String) {
        super(message)
    }
}

public class Db {
    let conn: CPointer<Unit>
    let lock = Mutex()

    public init(conninfo: String) {
        conn = unsafe {
            let info = LibC.mallocCString(conninfo)
            let handle = PQconnectdb(info)
            LibC.free(info)
            handle
        }
        if (unsafe { PQstatus(conn) } != CONNECTION_OK) {
            let message = unsafe { PQerrorMessage(conn).toString() }
            unsafe { PQfinish(conn) }
            throw PgError("cannot connect to Postgres: ${message.trimAscii()}")
        }
    }

    public func close(): Unit {
        unsafe { PQfinish(conn) }
    }

    public func transaction<T>(body: () -> T): T {
        synchronized(lock) {
            exec("begin")
            try {
                let result = body()
                exec("commit")
                result
            } catch (e: Exception) {
                exec("rollback")
                throw e
            }
        }
    }

    public func exec(script: String): Unit {
        synchronized(lock) {
            unsafe {
                let command = LibC.mallocCString(script)
                let result = PQexec(conn, command)
                LibC.free(command)
                try {
                    check(result)
                } finally {
                    PQclear(result)
                }
            }
        }
    }

    public func query(sql: String, params: Array<?String>): Array<?String> {
        synchronized(lock) {
            unsafe {
                let command = LibC.mallocCString(sql)
                let values = LibC.malloc<CString>(count: max(params.size, 1))
                for (i in 0..params.size) {
                    values.write(i, match (params[i]) {
                        case Some(text) => LibC.mallocCString(text)
                        case None => CString(CPointer<UInt8>())
                    })
                }
                let result = PQexecParams(conn, command, Int32(params.size), CPointer<UInt32>(), values,
                    CPointer<Int32>(), CPointer<Int32>(), 0)
                for (i in 0..params.size) {
                    LibC.free(values.read(i))
                }
                LibC.free(values)
                LibC.free(command)
                try {
                    check(result)
                    firstColumn(result)
                } finally {
                    PQclear(result)
                }
            }
        }
    }

    public func json(sql: String, params: Array<?String>): JsonValue {
        let found = query(sql, params)
        if (found.isEmpty()) {
            return JsonNull()
        }
        match (found[0]) {
            case Some(text) => JsonValue.fromStr(text)
            case None => JsonNull()
        }
    }

    unsafe func check(result: CPointer<Unit>): Unit {
        let status = PQresultStatus(result)
        if (status != PGRES_COMMAND_OK && status != PGRES_TUPLES_OK) {
            let message = PQresultErrorMessage(result).toString()
            throw PgError(message.trimAscii())
        }
    }

    unsafe func firstColumn(result: CPointer<Unit>): Array<?String> {
        Array<?String>(Int64(PQntuples(result))) { row =>
            if (PQgetisnull(result, Int32(row), 0) == 1) {
                None
            } else {
                PQgetvalue(result, Int32(row), 0).toString()
            }
        }
    }
}
