package carmax_server.storage

import std.collection.*
import stdx.encoding.json.*
import carmax_server.models.*

public interface Repository<T> {
    func all(): Array<T>
    func find(id: Int64): ?T
    func findBy(column: String, value: String): Array<T>
    func insert(item: T): T
    func update(item: T): T
    func delete(id: Int64): Bool
}

public class PgRepository<T> <: Repository<T> where T <: Entity<T> {
    let db: Db

    public init(db: Db) {
        this.db = db
    }

    public func all(): Array<T> {
        rows("select row_to_json(t)::text from ${T.table()} t order by id", [])
    }

    public func find(id: Int64): ?T {
        let found = rows("select row_to_json(t)::text from ${T.table()} t where id = $1", [id.toString()])
        if (found.isEmpty()) {
            None
        } else {
            found[0]
        }
    }

    public func findBy(column: String, value: String): Array<T> {
        rows("select row_to_json(t)::text from ${T.table()} t where ${identifier(column)}::text = $1 order by id",
            [value])
    }

    public func insert(item: T): T {
        let fields = item.toJson()
        let list = columns(fields, skipNulls: true)
        single("insert into ${T.table()} as t (${list}) select ${list} from json_populate_record(null::${T.table()}, $1) " +
            "returning row_to_json(t)::text", [fields.toString()])
    }

    public func update(item: T): T {
        let fields = item.toJson()
        let list = columns(fields, skipNulls: false)
        single("update ${T.table()} as t set (${list}) = (select ${list} from json_populate_record(null::${T.table()}, $1)) " +
            "where id = $2 returning row_to_json(t)::text", [fields.toString(), fields.get("id")?.toString()])
    }

    public func delete(id: Int64): Bool {
        !db.query("delete from ${T.table()} where id = $1 returning id", [id.toString()]).isEmpty()
    }

    func rows(sql: String, params: Array<?String>): Array<T> {
        db.query(sql, params).map { row => T.fromJson(JsonValue.fromStr(row.getOrThrow()).asObject()) }
    }

    func single(sql: String, params: Array<?String>): T {
        let found = rows(sql, params)
        if (found.isEmpty()) {
            throw PgError("no row in ${T.table()} for ${sql}")
        }
        found[0]
    }
}

func columns(fields: JsonObject, skipNulls!: Bool): String {
    let names = ArrayList<String>()
    for ((key, value) in fields.getFields()) {
        if (key != "id" && !(skipNulls && value is JsonNull)) {
            names.add(identifier(key))
        }
    }
    String.join(names.toArray(), delimiter: ", ")
}

func identifier(name: String): String {
    for (b in name) {
        if (!(b.isAsciiLowerCase() || b.isAsciiNumber() || b == b'_')) {
            throw PgError("not a column name: ${name}")
        }
    }
    name
}
