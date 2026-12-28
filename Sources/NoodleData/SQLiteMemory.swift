import Foundation
import SQLite3

/// What a copy of documents needs beyond reading a file: tables made, filled, and a question looked through for what it uses.
extension SQLiteReader {
    /// The columns of a table, and whether its rows are told apart by the first.
    func make(_ table: String, _ fields: [DocumentField], key: String? = nil) throws {
        let name = DataEngine.sqlite.name(table)
        let columns = fields.map { "\(DataEngine.sqlite.name($0.name)) \($0.type)\($0.name == key ? " primary key" : "")\(key != nil && $0.isAlwaysThere ? " not null" : "")" }
        try change("drop table if exists \(name); create table \(name) (\(columns.joined(separator: ", ")))")
    }

    func change(_ sql: String) throws {
        allow(seconds: 30)
        let database = try opened()
        sqlite3_exec(database, "pragma query_only = 0", nil, nil, nil)
        defer { sqlite3_exec(database, "pragma query_only = 1", nil, nil, nil) }
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else { throw DataRefusal(String(cString: sqlite3_errmsg(database))) }
    }

    func add(_ rows: [[DocumentValue]], to table: String) throws {
        guard let width = rows.first?.count else { return }
        allow(seconds: 30)
        let database = try opened()
        sqlite3_exec(database, "pragma query_only = 0; begin", nil, nil, nil)
        defer { sqlite3_exec(database, "commit; pragma query_only = 1", nil, nil, nil) }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let sql = "insert or ignore into \(DataEngine.sqlite.name(table)) values (\(Array(repeating: "?", count: width).joined(separator: ", ")))"
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { throw DataRefusal(String(cString: sqlite3_errmsg(database))) }
        let copied = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for row in rows {
            for (i, value) in zip(Int32(1)..., row) {
                switch value {
                case .null, .fields, .other: sqlite3_bind_null(statement, i)
                case .bool(let value): sqlite3_bind_int(statement, i, value ? 1 : 0)
                case .int(let value): sqlite3_bind_int64(statement, i, value)
                case .double(let value): sqlite3_bind_double(statement, i, value)
                case .text(let value): sqlite3_bind_text(statement, i, value, -1, copied)
                case .time(let value): sqlite3_bind_text(statement, i, DocumentValue.stamp(value), -1, copied)
                }
            }
            guard sqlite3_step(statement) == SQLITE_DONE else { throw DataRefusal(String(cString: sqlite3_errmsg(database))) }
            sqlite3_reset(statement)
        }
    }

    private final class Used { var columns: [String: Set<String>] = [:] }

    /// The tables and columns a question reads, as SQLite itself sees them. A statement that would change something is refused.
    func uses(_ sql: String) throws -> [String: Set<String>] {
        allow(seconds: 30)
        let database = try opened(), used = Used()
        sqlite3_set_authorizer(database, { context, action, table, column, _, _ in
            guard action == SQLITE_READ, let context, let table, let column else { return SQLITE_OK }
            Unmanaged<Used>.fromOpaque(context).takeUnretainedValue().columns[String(cString: table), default: []].insert(String(cString: column))
            return SQLITE_OK
        }, Unmanaged.passUnretained(used).toOpaque())
        defer { sqlite3_set_authorizer(database, nil, nil) }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw DataRefusal(String(localized: "The database answered: \(String(cString: sqlite3_errmsg(database)))")) }
        guard sqlite3_stmt_readonly(statement) != 0 else { throw DataRefusal(String(localized: "Noodle only reads this database.")) }
        return withExtendedLifetime(used) { used.columns }
    }
}
