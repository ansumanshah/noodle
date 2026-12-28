import Foundation
import Logging
import MySQLNIO
import NIOCore
import NIOPosix
import NIOSSL
import NoodleCore

/// MySQL 8 and MariaDB. Every statement runs inside a read-only transaction with a time limit, over the protocol that takes one statement.
public actor MySQLReader: DataReader {
    private static let logger = Logger(label: "dev.getnoodle.data") { _ in SwiftLogNoOpLogHandler() }

    public nonisolated let address: DataAddress
    private var open: Session?
    private var closing: Task<Void, Never>?
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var isAnswering = false
    private var stopping: Task<Void, Never>?

    /// A connection on a thread of its own. Ending the thread ends the connection in every state, also one still being made.
    private struct Line {
        let connection: MySQLConnection, thread: MultiThreadedEventLoopGroup
        func close() async {
            try? await connection.close().get()
            try? await thread.shutdownGracefully()
        }
    }
    private struct Session { let line: Line, id: Int64, isMaria: Bool }
    /// Questions are numbered, so a stop that comes late does not end the next one.
    private var asked = 0, current = 0

    init(_ address: DataAddress) { self.address = address }

    // MARK: Asking

    public func table(_ sql: String, limit: Int, seconds: Int, zone: String, named: Bool) async throws -> DataTable {
        asked += 1
        let mine = asked
        if busy { await withCheckedContinuation { waiting.append($0) } } else { busy = true }
        current = mine
        defer { if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() } }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await read(sql, limit: limit, seconds: seconds, named: named)
        } onCancel: { Task { await self.stopAnswer(mine) } }
    }

    private func read(_ sql: String, limit: Int, seconds: Int, named: Bool) async throws -> DataTable {
        do {
            let session = try await session(), connection = session.line.connection, mine = current
            // The server has its own limit. This one is for a network that went away.
            let deadline = Task { [weak self] in
                try await Task.sleep(for: .seconds(seconds + 10))
                await self?.giveUp(mine)
            }
            defer { deadline.cancel() }
            do {
                // Times are read as UTC; the question itself turns them into the person's own days.
                let limits = session.isMaria ? "max_statement_time = \(seconds)" : "max_execution_time = \(seconds * 1000)"
                try await run("set session time_zone = '+00:00', sql_mode = 'NO_ENGINE_SUBSTITUTION,NO_UNSIGNED_SUBTRACTION', sql_select_limit = \(limit), \(limits)", on: connection)
                // Twice, so that a statement that ends the transaction still finds the next one closed to writing.
                try await run("set session transaction read only", on: connection)
                try await run("start transaction read only", on: connection)
                if named { try await onlyReads(sql, connection) }
                isAnswering = true
                try Task.checkCancellation()
                let found = try await connection.query(sql).get()
                await finishStopping()
                try Task.checkCancellation()
                try await run("commit", on: connection)
                closeSoon()
                return DataTable(columns: found.first?.columnDefinitions.map(\.name) ?? [], rows: found.prefix(limit).map(Self.values))
            } catch {
                await finishStopping()
                await close()
                throw Task.isCancelled ? CancellationError() : error
            }
        } catch { throw Self.explain(error, address) }
    }

    /// A read-only transaction still lets a statement write a file on the server, change its settings or stop it. None of those can stand
    /// where a table can, so the server is asked to read the statement there, without running it.
    private func onlyReads(_ sql: String, _ connection: MySQLConnection) async throws {
        if Self.isListing(sql) { return }
        try await run("set @noodle = convert(x'\(Data("select 1 from (\(sql)\n) noodle".utf8).map { String(format: "%02x", $0) }.joined())' using utf8mb4)", on: connection)
        do { try await run("prepare noodle from @noodle", on: connection) } catch MySQLError.server(let packet) {
            // Two columns of the same name are fine in an answer.
            if packet.errorCode.rawValue == 1060 { return }
            throw MySQLError.server(packet)
        } catch MySQLError.invalidSyntax(let said) {
            throw Self.isQuestion(sql) && sql.range(of: #"\binto\b"#, options: [.regularExpression, .caseInsensitive]) == nil ? MySQLError.invalidSyntax(said.replacingOccurrences(of: ") noodle", with: ""))
                : DataRefusal(String(localized: "Noodle only reads this database."))
        }
        try await run("deallocate prepare noodle", on: connection)
    }
    private static func firstWord(_ sql: String) -> String { String(sql.drop { $0.isWhitespace || $0 == "(" }.prefix { $0.isLetter }).lowercased() }
    /// These only tell what is there.
    static func isListing(_ sql: String) -> Bool { ["show", "describe", "desc", "explain"].contains(firstWord(sql)) }
    static func isQuestion(_ sql: String) -> Bool { ["select", "with", "values", "table"].contains(firstWord(sql)) }

    private static func values(_ row: MySQLRow) -> [JSONValue] {
        zip(row.columnDefinitions, row.values).map { column, buffer in
            guard buffer != nil else { return .null }
            let data = MySQLData(type: column.columnType, format: row.format, buffer: buffer, isUnsigned: column.flags.contains(.COLUMN_UNSIGNED))
            switch column.columnType {
            case .tiny, .short, .int24, .long, .longlong, .year: return data.int64.map(JSONValue.int) ?? data.uint64.map { .double(Double($0)) } ?? .null
            case .float, .double: return data.double.map(JSONValue.double) ?? .null
            case .newdecimal, .decimal:
                guard let text = buffer.map({ String(buffer: $0) }) else { return .null }
                return Int64(text).map(JSONValue.int) ?? Double(text).map(JSONValue.double) ?? .string(text)
            default: return data.string.map(JSONValue.string) ?? .null
            }
        }
    }

    /// MySQL stops a question only when asked on a second connection.
    private func stopAnswer(_ question: Int) async {
        guard question == current, stopping == nil else { return }
        guard isAnswering, let id = open?.id else { await close(); return }
        stopping = Task { [address, weak self] in
            guard let second = try? await Self.connect(address) else {
                await self?.close()
                return
            }
            _ = try? await second.connection.simpleQuery("kill query \(id)").get()
            await second.close()
        }
    }
    private func giveUp(_ question: Int) async { if question == current { await close() } }
    private func finishStopping() async {
        isAnswering = false
        await stopping?.value
        stopping = nil
    }

    deinit {
        guard let line = open?.line else { return }
        Task { await line.close() }
    }

    private func run(_ fixed: String, on connection: MySQLConnection) async throws { _ = try await connection.simpleQuery(fixed).get() }

    // MARK: Connecting

    private func session() async throws -> Session {
        closing?.cancel()
        if let open, !open.line.connection.isClosed { return open }
        await close()
        let line = try await Self.connect(address), connection = line.connection
        do {
            guard let row = try await connection.query("select version(), connection_id()").get().first.map(Self.values), let version = row[0].string, let id = row[1].int else { throw MySQLError.protocolError }
            let isMaria = version.localizedCaseInsensitiveContains("mariadb")
            guard Self.isNewEnough(version, isMaria) else { throw DataRefusal(String(localized: "This server runs version \(version). Noodle needs MySQL 8 or MariaDB 10.5, or newer.")) }
            let made = Session(line: line, id: id, isMaria: isMaria)
            open = made
            return made
        } catch {
            await line.close()
            throw error
        }
    }

    static func isNewEnough(_ version: String, _ isMaria: Bool) -> Bool {
        // Older MariaDB servers put "5.5.5-" in front for old clients.
        let own = isMaria && version.hasPrefix("5.5.5-") ? String(version.dropFirst(6)) : version
        let parts = own.split { !$0.isNumber }.prefix(2).compactMap { Int($0) }
        guard parts.count == 2 else { return false }
        return isMaria ? (parts[0], parts[1]) >= (10, 5) : parts[0] >= 8
    }

    private static func connect(_ address: DataAddress) async throws -> Line {
        var tls = TLSConfiguration.makeClientConfiguration()
        if let file = address.certificateFile { tls.trustRoots = .file(file) }
        // A server on this Mac has a certificate nobody signed. Encrypting still keeps the sign-in simple.
        if address.encryption != .verified { tls.certificateVerification = .none }
        let hosts = address.host == "localhost" ? ["127.0.0.1", "::1"] : [address.host]
        var last: any Error = MySQLError.closed
        for host in hosts {
            let thread = MultiThreadedEventLoopGroup(numberOfThreads: 1), loop = thread.next()
            do {
                let place = try await NIOThreadPool.singleton.runIfActive { try SocketAddress.makeAddressResolvingHost(host, port: address.port) }
                let promise = loop.makePromise(of: MySQLConnection.self)
                let late = loop.scheduleTask(in: .seconds(12)) { promise.fail(ChannelError.connectTimeout(.seconds(12))) }
                MySQLConnection.connect(to: place, username: address.user, database: address.database, password: address.password, tlsConfiguration: tls,
                                        enforceTLS: address.encryption != .off, serverHostname: serverName(address.host), logger: logger, on: loop).whenComplete { result in
                    late.cancel()
                    promise.completeWith(result)
                }
                return Line(connection: try await promise.futureResult.get(), thread: thread)
            } catch {
                // One that was only slow, or that never said a word, goes with its thread.
                try? await thread.shutdownGracefully()
                last = error
                guard error is IOError || error is NIOConnectionError else { throw error }
            }
        }
        throw last
    }

    /// A certificate names a host, never a bare address.
    private static func serverName(_ host: String) -> String? { (try? SocketAddress(ipAddress: host, port: 0)) == nil ? host : nil }

    private func closeSoon() {
        closing?.cancel()
        closing = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30), tolerance: .seconds(5)) } catch { return }
            await self?.closeIfIdle()
        }
    }
    private func closeIfIdle() async { if !busy { await close() } }
    public func close() async {
        guard let old = open else { return }
        open = nil
        await old.line.close()
    }

    // MARK: Tables

    public func canWrite() async throws -> Bool? {
        let grants = try await rows("show grants").compactMap { $0.first?.string?.uppercased() }
        let writes = grants.contains { grant in
            guard let on = grant.range(of: " ON ") else { return false }
            return ["ALL PRIVILEGES", "INSERT", "UPDATE", "DELETE", "DROP", "ALTER"].contains(where: grant[..<on.lowerBound].contains)
        }
        // A role brings rights that are not listed here.
        return writes ? true : grants.contains { $0.hasPrefix("GRANT ") && !$0.contains(" ON ") } ? nil : false
    }

    public func schema() async throws -> DataSchema {
        let listed = try await rows("""
            select table_schema c0, table_name c1, coalesce(table_rows, 0) c2 from information_schema.tables
            where table_schema = database() and table_type in ('BASE TABLE', 'VIEW') order by 3 desc, 2
            """, limit: 2000).filter { !DataSchema.isTool($0[1].string ?? "") }
        guard !listed.isEmpty else {
            throw noTables(try await rows("""
                select table_schema c0 from information_schema.tables where table_schema not in ('information_schema', 'mysql', 'performance_schema', 'sys')
                group by table_schema order by 1
                """, limit: 200))
        }
        let columns = Dictionary(grouping: try await rows("""
            select table_name c0, column_name c1, lower(data_type) c2, column_type c3, is_nullable c4, column_comment c5 from information_schema.columns
            where table_schema = database() order by table_name, ordinal_position
            """, limit: 20_000)) { $0[0].string ?? "" }
        var made = listed.prefix(DataSchema.maxTables).map { row in
            DataSchema.Table(schema: row[0].string ?? "", relation: row[1].string ?? "", columns: (columns[row[1].string ?? ""] ?? []).map(Self.column), rows: Int(row[2].int ?? 0), alone: true)
        }
        let keys = try await rows("""
            select k.table_name c0, k.column_name c1, k.referenced_table_name c2, k.referenced_column_name c3 from information_schema.key_column_usage k
            where k.table_schema = database() and (k.constraint_name = 'PRIMARY' or k.referenced_table_schema = database())
              and (select count(*) from information_schema.key_column_usage o where o.table_schema = k.table_schema and o.table_name = k.table_name and o.constraint_name = k.constraint_name) = 1
            order by 1, k.ordinal_position, 2
            """, limit: 20_000)
        // Tables told apart by several columns, whose `id` alone is not promised to be unique.
        let shared = try await rows("""
            select k.table_name c0 from information_schema.key_column_usage k where k.table_schema = database() and k.constraint_name = 'PRIMARY'
              and k.table_name not in (select s.table_name from information_schema.statistics s where s.table_schema = database() and s.non_unique = 0
                group by s.table_name, s.index_name having count(*) = 1 and max(lower(s.column_name)) = 'id')
            group by k.table_name having count(*) > 1
            """, limit: 20_000)
        for i in made.indices {
            made[i].keyRepeats = shared.contains { $0[0].string == made[i].relation }
            for key in keys where key[0].string == made[i].relation {
                guard let column = key[1].string else { continue }
                guard let parent = key[2].string, let target = key[3].string else { made[i].key = column; continue }
                if made.contains(where: { $0.relation == parent }) { made[i].link(.init(table: parent, column: column, key: target)) }
            }
        }
        // tinyint(1) is how MySQL writes yes and no, and also how people write stars out of five.
        for i in made.indices {
            for j in made[i].columns.indices where made[i].columns[j].kind == .bool {
                let name = DataEngine.mysql.name(made[i].columns[j].name)
                let other = try? await rows("select 1 from (select \(name) x from \(DataEngine.mysql.table(made[i])) limit \(DataValues.mostRead)) read_first where x not in (0, 1) limit 1", limit: 1, seconds: 3)
                if other?.isEmpty == false { (made[i].columns[j].kind, made[i].columns[j].type) = (.number, "tinyint") }
            }
        }
        return await finish(made, .mysql, leftOut: listed.count - made.count)
    }

    private static func column(_ row: [JSONValue]) -> DataSchema.Column {
        let type = row[2].string ?? "", full = row[3].string ?? ""
        let kind: DataSchema.Column.Kind = switch type {
        case "tinyint": full.lowercased().hasPrefix("tinyint(1)") ? .bool : .number
        case "smallint", "mediumint", "int", "bigint", "decimal", "float", "double", "year": .number
        case "datetime", "timestamp": .time
        case "date": .day
        case "char", "varchar", "tinytext", "text", "mediumtext", "longtext", "enum": .text
        default: .other
        }
        var column = DataSchema.Column(name: row[1].string ?? "", type: kind == .time ? "time" : kind == .text ? "text" : kind == .bool ? "boolean" : type, kind: kind)
        column.nullable = row[4].string == "YES"
        column.note = row[5].string.flatMap { $0.isEmpty ? nil : $0 }
        if type == "enum" { column.values = labels(full) }
        return column
    }

    /// The words of `enum('a','it''s')`.
    static func labels(_ type: String) -> [String] {
        type.matches(of: /'((?:[^']|'')*)'/).map { $0.output.1.replacingOccurrences(of: "''", with: "'") }
    }

    // MARK: Errors in plain words

    private static func explain(_ error: any Error, _ address: DataAddress) -> any Error {
        if error is CancellationError || error is DataRefusal { return error }
        switch error as? MySQLError {
        case .server(let packet)?:
            switch packet.errorCode.rawValue {
            case 1045, 1698: return DataRefusal(String(localized: "The database refused this user name or password."))
            case 1044: return DataRefusal(String(localized: "This login may not use the database \(address.database)."))
            case 1049: return DataRefusal(String(localized: "There is no database named \(address.database) on \(address.host)."))
            case 3024, 1969: return DataRefusal(String(localized: "This took longer than 20 seconds, so it was stopped. A shorter period may help."))
            case 1317: return CancellationError()
            case 1142, 1143: return DataRefusal(String(localized: "This login may not read that table: \(packet.errorMessage)"))
            default: return DataRefusal(String(localized: "The database answered: \(packet.errorMessage)"))
            }
        case .invalidSyntax(let said)?, .duplicateEntry(let said)?: return DataRefusal(String(localized: "The database answered: \(said)"))
        case .secureConnectionRequired?: return DataRefusal(String(localized: "\(address.host) does not offer an encrypted connection, so Noodle did not send the password."))
        case .closed?: return DataRefusal(String(localized: "The connection to \(address.host) was closed. Try again."))
        case .some(let other): return DataRefusal(String(localized: "The database answered: \(other.message)"))
        case nil: break
        }
        if String(describing: error).localizedCaseInsensitiveContains("certificate") { return DataRefusal(PostgresReader.unverified) }
        return DataRefusal(String(localized: "Could not connect to \(address.host) on port \(String(address.port)). Check the address and that the database is running."))
    }
}
