import Foundation
import NoodleCore
import SQLite3
import Synchronization

/// A SQLite file, opened for reading only. The work happens on a queue of its own, because SQLite answers on the thread that asks.
public actor SQLiteReader: DataReader {
    private let queue = DispatchSerialQueue(label: "dev.getnoodle.data.sqlite")
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    public nonisolated let address: DataAddress
    private let file = File()

    /// The open file. SQLite allows `interrupt` from any thread while it is open, and the lock keeps it open meanwhile.
    private final class File: Sendable {
        private struct Handle: @unchecked Sendable { var pointer: OpaquePointer? }
        private let handle = Mutex(Handle())
        let deadline = Mutex(ContinuousClock.now)
        var pointer: OpaquePointer? { handle.withLock { $0.pointer } }
        func keep(_ pointer: OpaquePointer?) { let made = Handle(pointer: pointer); handle.withLock { $0 = made } }
        func interrupt() { handle.withLock { if let open = $0.pointer { sqlite3_interrupt(open) } } }
        func close() { handle.withLock { sqlite3_close_v2($0.pointer); $0.pointer = nil } }
        deinit { close() }
    }

    /// Kept open and empty at first, for documents copied from elsewhere.
    private let isMemory: Bool

    init(_ address: DataAddress) { self.address = address; isMemory = false }
    init(memoryFor address: DataAddress) { self.address = address; isMemory = true }

    public func table(_ sql: String, limit: Int, seconds: Int, zone: String, named: Bool) async throws -> DataTable {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try found(sql, limit: limit, seconds: seconds)
        } onCancel: { [file] in file.interrupt() }
    }

    /// Opened for each question: the file may be replaced in between, and nothing of it is held.
    func opened() throws -> OpaquePointer {
        if isMemory { return try file.pointer ?? opened(":memory:") }
        let made = try opened(address.database)
        // An app that keeps a log beside its database takes it away when it quits, and then a reader may not make a new one.
        // Without a log nobody is writing, so the file can be read as it is.
        guard sqlite3_exec(made, "select 1 from sqlite_schema limit 1", nil, nil, nil) == SQLITE_CANTOPEN, !FileManager.default.fileExists(atPath: address.database + "-wal"),
              let path = address.database.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "?#%;"))) else { return made }
        return try opened("file:\(path)?immutable=1")
    }

    private func opened(_ name: String) throws -> OpaquePointer {
        file.close()
        var made: OpaquePointer?
        guard sqlite3_open_v2(name, &made, (isMemory ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY) | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_URI, nil) == SQLITE_OK, let made else {
            defer { sqlite3_close_v2(made) }
            throw DataRefusal(String(localized: "Could not open \(address.description): \(made.map { String(cString: sqlite3_errmsg($0)) } ?? "")"))
        }
        // The app that owns the file may be writing. Functions and views inside the file are not trusted.
        sqlite3_busy_timeout(made, 3000)
        // `attach` counts as reading, and would open any other file on the Mac.
        sqlite3_limit(made, SQLITE_LIMIT_ATTACHED, 0)
        sqlite3_exec(made, "pragma query_only = 1; pragma trusted_schema = 0; pragma temp_store = memory;", nil, nil, nil)
        let context = Unmanaged.passUnretained(file).toOpaque()
        sqlite3_progress_handler(made, 10_000, { context in
            guard let context else { return 0 }
            return ContinuousClock.now > Unmanaged<File>.fromOpaque(context).takeUnretainedValue().deadline.withLock { $0 } ? 1 : 0
        }, context)
        file.keep(made)
        return made
    }

    /// Work of the copy's own, which no question waits for longer than its limit.
    func allow(seconds: Int) { let end = ContinuousClock.now + .seconds(seconds); file.deadline.withLock { $0 = end } }

    private func read(_ sql: String, limit: Int, seconds: Int) throws -> [[JSONValue]] { try found(sql, limit: limit, seconds: seconds).rows }

    private func found(_ sql: String, limit: Int, seconds: Int) throws -> DataTable {
        let end = ContinuousClock.now + .seconds(seconds)
        file.deadline.withLock { $0 = end }
        let database = try opened()
        defer { if !isMemory { file.close() } }
        if Task.isCancelled { throw CancellationError() }
        func refusal() -> any Error {
            if Task.isCancelled { return CancellationError() }
            let code = sqlite3_errcode(database)
            if code == SQLITE_INTERRUPT { return DataRefusal(String(localized: "This took longer than 20 seconds, so it was stopped. A shorter period may help.")) }
            if code == SQLITE_NOTADB { return DataRefusal(String(localized: "\(address.description) is not a SQLite database, or it is encrypted.")) }
            return DataRefusal(String(localized: "The database answered: \(String(cString: sqlite3_errmsg(database)))"))
        }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        // Only the first statement of a text is ever prepared, and this file cannot be written.
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw refusal() }
        guard sqlite3_stmt_readonly(statement) != 0 else { throw DataRefusal(String(localized: "Noodle only reads this database.")) }
        let names = (0..<sqlite3_column_count(statement)).map { sqlite3_column_name(statement, $0).map { String(cString: $0) } ?? "" }
        var rows: [[JSONValue]] = []
        while rows.count < limit {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: rows.append((0..<sqlite3_column_count(statement)).map { Self.value(statement, $0) })
            case SQLITE_DONE: return DataTable(columns: names, rows: rows)
            default: throw refusal()
            }
        }
        return DataTable(columns: names, rows: rows)
    }

    private static func value(_ statement: OpaquePointer, _ i: Int32) -> JSONValue {
        switch sqlite3_column_type(statement, i) {
        case SQLITE_INTEGER: .int(sqlite3_column_int64(statement, i))
        case SQLITE_FLOAT: .double(sqlite3_column_double(statement, i))
        case SQLITE_TEXT: .string(sqlite3_column_text(statement, i).map { String(cString: $0) } ?? "")
        default: .null
        }
    }

    public func close() { file.close() }
    /// Nothing else reaches the file through Noodle, and Noodle opened it for reading.
    public func canWrite() -> Bool? { false }

    // MARK: Tables

    public func schema() async throws -> DataSchema {
        let listed = try read("select name from sqlite_schema where type in ('table', 'view') order by type, name", limit: 2000, seconds: 20).compactMap(\.first?.string).filter { !DataSchema.isTool($0) }
        guard !listed.isEmpty else { throw DataRefusal(String(localized: "\(address.description) has no tables.")) }
        var made: [DataSchema.Table] = []
        for name in listed.prefix(DataSchema.maxTables) {
            // A view that no longer works is left out, not the whole file.
            guard let columns = try? read("select name, type, \"notnull\", pk from pragma_table_info(\(DataEngine.sqlite.text(name)))", limit: 2000, seconds: 5), !columns.isEmpty else { continue }
            var table = DataSchema.Table(schema: "main", relation: name, columns: columns.map { column($0, in: name) }, rows: 0, alone: true)
            let keys = columns.filter { ($0[3].int ?? 0) > 0 }
            if keys.count == 1, let key = keys[0][0].string { table.key = key }
            // Told apart by several columns: `id` alone is only safe where it is unique by itself.
            if keys.count > 1 {
                let alone = try? read("select 1 from pragma_index_list(\(DataEngine.sqlite.text(name))) l where l.\"unique\" = 1 and l.partial = 0 and (select group_concat(name) from pragma_index_info(l.name)) = 'id'", limit: 1, seconds: 5)
                table.keyRepeats = alone?.isEmpty != false
            }
            for link in (try? read("select \"table\", \"from\", \"to\", id, count(*) over (partition by id) from pragma_foreign_key_list(\(DataEngine.sqlite.text(name))) order by id", limit: 200, seconds: 5)) ?? []
            where link[4].int == 1 {
                guard let parent = link[0].string, let column = link[1].string, let known = listed.first(where: { $0.lowercased() == parent.lowercased() }) else { continue }
                table.link(.init(table: known, column: column, key: link[2].string ?? ""))
            }
            made.append(table)
        }
        // A link that names no column means the other table's key.
        for i in made.indices {
            made[i].parents = made[i].parents.compactMap { link in
                guard let parent = made.first(where: { $0.relation == link.table }) else { return nil }
                var link = link
                if link.key.isEmpty { link.key = parent.key }
                return link
            }
        }
        return await finish(made, .sqlite, leftOut: max(0, listed.count - DataSchema.maxTables))
    }

    /// SQLite has no type for a time, and a column may hold anything. The values say what it is.
    private func column(_ row: [JSONValue], in table: String) -> DataSchema.Column {
        let name = row[0].string ?? "", type = (row[1].string ?? "").uppercased()
        func made(_ kind: DataSchema.Column.Kind, _ clock: DataSchema.Column.Clock = .text) -> DataSchema.Column {
            let shown = switch kind { case .time: "time"; case .day: "date"; case .text: "text"; case .bool: "boolean"; default: type.isEmpty ? "any" : type.lowercased() }
            var column = DataSchema.Column(name: name, type: shown, kind: kind)
            (column.nullable, column.clock) = (row[2].int == 0, clock)
            return column
        }
        let isDate = type.contains("DATE") || type.contains("TIME")
        let isText = type.contains("CHAR") || type.contains("TEXT") || type.contains("CLOB")
        let isNumber = type.contains("INT") || type.contains("REAL") || type.contains("NUM") || type.contains("DEC") || type.contains("DOUB") || type.contains("FLOA")
        if type.contains("BOOL") {
            // Some apps keep yes and no as words. Then they are words.
            let odd = try? read("select 1 from main.\(DataEngine.sqlite.name(table)) where \(DataEngine.sqlite.name(name)) not in (0, 1) limit 1", limit: 1, seconds: 3)
            return made(odd?.isEmpty == true ? .bool : .text)
        }
        if isDate || name.lowercased().contains(/(_at|_on|_ts|at|date|time|timestamp|created|updated|deleted)$/), let (kind, clock) = time(name, in: table) { return made(kind, clock) }
        return made(isDate ? .other : isText ? .text : isNumber ? .number : .other)
    }

    private func time(_ column: String, in table: String) -> (DataSchema.Column.Kind, DataSchema.Column.Clock)? {
        let quoted = DataEngine.sqlite.name(column)
        // Core Data counts from 2001, so its numbers would come out 31 years early.
        if table.hasPrefix("Z"), column.hasPrefix("Z") { return nil }
        let from = "main.\(DataEngine.sqlite.name(table)) where \(quoted) is not null"
        // The oldest rows and the newest: apps change how they write a time. A table or view without row numbers gives what comes first.
        func looked(_ newest: String) -> [JSONValue]? {
            try? read("""
                select count(*), sum(k = 'day'), sum(k = 'text'), sum(k = 'seconds'), sum(k = 'milliseconds') from (
                  select case when typeof(x) = 'text' and x glob '[0-9][0-9][0-9][0-9]-[0-9][0-9]*' and strftime('%s', x) is not null then case when length(x) = 10 then 'day' else 'text' end
                    when typeof(x) in ('integer', 'real') and x > 315e6 and x < 4.1e9 then 'seconds' when typeof(x) in ('integer', 'real') and x > 315e9 and x < 4.1e12 then 'milliseconds' end k
                  from (select * from (select \(quoted) x from \(from) limit 50000)\(newest)) where x <> '')
                """, limit: 1, seconds: 3).first
        }
        guard let found = looked(" union all select * from (select \(quoted) x from \(from) order by rowid desc limit 5000)") ?? looked(""), let count = found[0].int, count > 0 else { return nil }
        let kinds = found.dropFirst().map { $0.int ?? 0 }
        guard kinds.reduce(0, +) == count else { return nil }
        // 1980 to 2100 counts as a time. More than one way of writing it is told apart row by row.
        return switch kinds.firstIndex(of: count) {
        case 0: (.day, .text)
        case 1: (.time, .text)
        case 2: (.time, .seconds)
        case 3: (.time, .milliseconds)
        default: (.time, .mixed)
        }
    }
}
