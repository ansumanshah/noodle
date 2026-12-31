import Foundation
import Logging
import NIOPosix
import NIOSSL
import NoodleCore
import PostgresNIO

/// One database, read and never written. One question at a time, each with a time limit.
public protocol DataReader: AnyObject, Sendable {
    nonisolated var address: DataAddress { get }
    /// Tables, columns, links and the few values each short column holds.
    func schema() async throws -> DataSchema
    /// Whether this login could change data if something else used it.
    /// nil when the database does not say.
    func canWrite() async throws -> Bool?
    /// What one SELECT finds, at most `limit` rows. With `named` the SQL is someone's own, and the names of its columns come too.
    func table(_ sql: String, limit: Int, seconds: Int, zone: String, named: Bool) async throws -> DataTable
    func close() async
}

/// Rows as JSON values, and what their columns are called.
public struct DataTable: Equatable, Sendable {
    public var columns: [String]
    public var rows: [[JSONValue]]
    public init(columns: [String] = [], rows: [[JSONValue]]) { self.columns = columns; self.rows = rows }
}

extension DataReader {
    /// The rows of Noodle's own SQL, whose columns are named c0, c1 and so on.
    public func rows(_ sql: String, limit: Int, seconds: Int, zone: String) async throws -> [[JSONValue]] {
        try await table(sql, limit: limit, seconds: seconds, zone: zone, named: false).rows
    }
    /// A query as someone wrote it: one statement, with or without the semicolon.
    public func run(_ sql: String, limit: Int, zone: String) async throws -> DataTable {
        var text = Substring(sql)
        while let last = text.last, last.isWhitespace || last == ";" { text.removeLast() }
        return try await table(String(text), limit: limit, seconds: 20, zone: zone, named: true)
    }
    public func rows(_ sql: String, limit: Int = dataRowLimit, seconds: Int = 20) async throws -> [[JSONValue]] { try await rows(sql, limit: limit, seconds: seconds, zone: "UTC") }
}
extension DataReader {
    /// Why a database without tables cannot be asked, with the server's other databases to choose from.
    func noTables(_ others: [[JSONValue]]) -> any Error {
        let names = others.compactMap { $0.first?.string }.filter { $0 != address.database }
        if !names.isEmpty { return DataPlaces(asked: address.database, names: names) }
        return DataRefusal(address.database.isEmpty ? String(localized: "This login can read no tables on \(address.host).") : String(localized: "This login can read no tables in \(address.database)."))
    }
}
/// A year of days split into a dozen groups fits.
public let dataRowLimit = 5_000

extension DataAddress {
    /// Without asking the company or leaving a record. Everything outside this module goes through `open(by:)`.
    func reader(onward: @escaping Onward = { _ in }) -> any DataReader {
        switch kind {
        case .postgres: PostgresReader(self)
        case .mysql: MySQLReader(self)
        case .sqlite: SQLiteReader(self)
        case .clickhouse: ClickHouseReader(self)
        case .sqlserver: SQLServerReader(self, onward: onward)
        case .mongodb: DocumentReader(MongoStore(self, onward: onward), self)
        case .dynamodb: DocumentReader(DynamoStore(self), self)
        case .elasticsearch: DocumentReader(ElasticStore(self), self)
        case .redis: DocumentReader(RedisStore(self), self)
        case .s3: DocumentReader(BucketStore(self), self)
        case .rabbitmq: DocumentReader(RabbitStore(self), self)
        }
    }
}

/// Every statement runs alone inside a read-only transaction with a time limit.
public actor PostgresReader: DataReader {
    private static let threads = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    private static let logger = Logger(label: "dev.getnoodle.data") { _ in SwiftLogNoOpLogHandler() }

    public nonisolated let address: DataAddress
    private var open: PostgresConnection?
    private var closing: Task<Void, Never>?
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    /// Questions are numbered, so a stop that comes late does not end the next one.
    private var asked = 0, current = 0
    /// The server process answering now, and the request that stops it.
    private var backend: Int32?
    private var stopping: Task<Void, Never>?

    init(_ address: DataAddress) { self.address = address }

    // MARK: Asking

    /// The rows of one SELECT as JSON values, at most `limit`.
    public func table(_ sql: String, limit: Int, seconds: Int, zone: String, named: Bool) async throws -> DataTable {
        asked += 1
        let mine = asked
        await turn()
        current = mine
        defer { next() }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await read(sql, limit: limit, seconds: seconds, zone: zone, named: named)
        } onCancel: { Task { await self.stopBackend(mine) } }
    }

    private func read(_ sql: String, limit: Int, seconds: Int, zone: String, named: Bool) async throws -> DataTable {
        do {
            let connection = try await connection(), mine = current
            // The server has its own limit. This one is for a network that went away.
            let deadline = Task { [weak self] in
                try await Task.sleep(for: .seconds(seconds + 10))
                await self?.giveUp(mine)
            }
            defer { deadline.cancel() }
            do {
                for setting in ["begin read only", "set local statement_timeout = '\(seconds)s'", "set local standard_conforming_strings = on",
                                "set local time zone \(DataEngine.postgres.text(zone))"] { try await run(setting, on: connection) }
                // Asked inside the transaction: a pooler may hand the next one to another process.
                for try await pid in try await connection.query("select pg_backend_pid()", logger: Self.logger).decode(Int32.self) { backend = pid }
                try Task.checkCancellation()
                // One prepared statement each, so text that slipped in could not start a second one.
                let names = named ? try await self.names(sql, connection) : []
                let aliases = named ? "(\(names.indices.map { "c\($0)" }.joined(separator: ", ")))" : ""
                let wrapped = "select row_to_json(noodle)::text from (\(sql)\n) noodle\(aliases) limit \(limit)"
                var rows: [[JSONValue]] = []
                for try await text in try await connection.query(PostgresQuery(unsafeSQL: wrapped), logger: Self.logger).decode(String.self) {
                    guard case .object(let row) = try JSONDecoder().decode(JSONValue.self, from: ExactNumber.quoted(Data(text.utf8))) else { continue }
                    // Every column is named c0, c1 and so on.
                    rows.append((0..<row.count).map { row["c\($0)"] ?? .null })
                }
                await finishStopping()
                try Task.checkCancellation()
                try await run("commit", on: connection)
                closeSoon()
                return DataTable(columns: names, rows: rows)
            } catch {
                await finishStopping()
                await close()
                throw Task.isCancelled ? CancellationError() : error
            }
        } catch { throw Self.explain(error, address) }
    }

    /// Joined on something never true, the query is planned and not run, and one empty row still tells what it would give back.
    private func names(_ sql: String, _ connection: PostgresConnection) async throws -> [String] {
        let empty = "select noodle.* from (select 1) one left join (\(sql)\n) noodle on false"
        for try await row in try await connection.query(PostgresQuery(unsafeSQL: empty), logger: Self.logger) { return row.map(\.columnName) }
        return []
    }

    /// Postgres stops a question only when asked on a second connection. Leaving it would keep the server busy for nobody.
    private func stopBackend(_ question: Int) async {
        guard question == current, stopping == nil else { return }
        guard let pid = backend else { await close(); return }
        stopping = Task { [configuration, weak self] in
            guard let configuration = try? configuration(), let second = try? await PostgresConnection.connect(on: Self.threads.next(), configuration: configuration, id: 2, logger: Self.logger)
            else {
                // The network is gone. Closing here frees whoever waits for an answer that will not come.
                await self?.close()
                return
            }
            _ = try? await second.query("select pg_cancel_backend(\(pid))", logger: Self.logger).collect()
            try? await second.close()
        }
    }
    private func giveUp(_ question: Int) async { if question == current { await close() } }
    /// The process may answer someone else after this, so a stop on its way has to land first.
    private func finishStopping() async {
        backend = nil
        await stopping?.value
        stopping = nil
    }

    /// A page that lets go of its database closes the connection too. It stays alive until that is done.
    deinit {
        guard let open else { return }
        open.close().whenComplete { _ in _ = open }
    }

    private func run(_ sql: String, on connection: PostgresConnection) async throws {
        for try await _ in try await connection.query(PostgresQuery(unsafeSQL: sql), logger: Self.logger) {}
    }

    /// One question at a time on the one connection.
    private func turn() async {
        if busy { await withCheckedContinuation { waiting.append($0) } } else { busy = true }
    }
    private func next() { if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() } }

    private func connection() async throws -> PostgresConnection {
        closing?.cancel()
        if let open, !open.isClosed { return open }
        open = nil
        let made = try await PostgresConnection.connect(on: Self.threads.next(), configuration: try configuration(), id: 1, logger: Self.logger)
        open = made
        return made
    }

    private nonisolated func configuration() throws -> PostgresConnection.Configuration {
        let tls: PostgresConnection.Configuration.TLS = switch address.encryption {
        case .off: .disable
        case .verified: try {
            var client = TLSConfiguration.makeClientConfiguration()
            if let file = address.certificateFile { client.trustRoots = .file(file) }
            return .require(try NIOSSLContext(configuration: client))
        }()
        case .unverified: try {
            var client = TLSConfiguration.makeClientConfiguration()
            client.certificateVerification = .none
            return .require(try NIOSSLContext(configuration: client))
        }()
        }
        var configuration = PostgresConnection.Configuration(host: address.host, port: address.port, username: address.user, password: address.password,
                                                             database: address.database, tls: tls)
        configuration.options.connectTimeout = .seconds(10)
        return configuration
    }

    /// The connection stays for the next click, then goes, so an open page holds nothing on the server.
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
        try? await old.close()
    }

    // MARK: Errors in plain words

    static func explain(_ error: any Error, _ address: DataAddress) -> any Error {
        if error is CancellationError || error is DataRefusal { return error }
        guard let postgres = error as? PSQLError else {
            let text = String(describing: error)
            return DataRefusal(text.localizedCaseInsensitiveContains("certificate") ? unverified : String(localized: "Could not reach \(address.host): \(error.localizedDescription)"))
        }
        if let state = postgres.serverInfo?[.sqlState] {
            let said = postgres.serverInfo?[.message] ?? ""
            switch state {
            case "28P01", "28000": return DataRefusal(String(localized: "The database refused this user name or password."))
            case "3D000": return DataRefusal(String(localized: "There is no database named \(address.database) on \(address.host)."))
            case "57014": return DataRefusal(String(localized: "This took longer than 20 seconds, so it was stopped. A shorter period may help."))
            case "42501": return DataRefusal(String(localized: "This login may not read that table: \(said)"))
            default: return DataRefusal(String(localized: "The database answered: \(said)"))
            }
        }
        let cause = postgres.underlying.map { String(describing: $0) } ?? ""
        if cause.localizedCaseInsensitiveContains("certificate") { return DataRefusal(unverified) }
        switch postgres.code {
        case .sslUnsupported: return DataRefusal(String(localized: "\(address.host) does not offer an encrypted connection, so Noodle did not send the password."))
        case .queryCancelled: return CancellationError()
        case .authMechanismRequiresPassword: return DataRefusal(String(localized: "The database asks for a password, and the address has none."))
        case .serverClosedConnection, .clientClosedConnection: return DataRefusal(String(localized: "The connection to \(address.host) was closed. Try again."))
        default: return DataRefusal(String(localized: "Could not connect to \(address.host) on port \(String(address.port)). Check the address and that the database is running."))
        }
    }

    static let unverified = String(localized: "The server's certificate could not be verified. If your provider has its own certificate, download it and add ?sslrootcert=/path/to/file.pem to the address. ?sslmode=require also connects, encrypted but without this check.")
}
