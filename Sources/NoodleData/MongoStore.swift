import BSON
import Foundation
import Logging
import MongoClient
import MongoCore
import NoodleCore
import Synchronization

/// MongoDB and what speaks its language. MongoKitten connects, signs in and finds the servers of a cluster.
actor MongoStore: DocumentStore {
    nonisolated let address: DataAddress
    private var open: (connection: MongoConnection, cluster: MongoCluster?)?
    private static let logger = Logger(label: "dev.getnoodle.data") { _ in SwiftLogNoOpLogHandler() }

    let onward: Onward
    /// The server of a cluster that answers, while the company has a list.
    private var member: String?

    init(_ address: DataAddress, onward: @escaping Onward = { _ in }) { self.address = address; self.onward = onward }

    /// What waits for the server. MongoKitten forgets who waits when a connection closes or a task is cancelled, and they would wait forever.
    private var waiting: [UUID: @Sendable (any Error) -> Void] = [:]

    /// Work that is left to end by itself, while whoever asked goes on at once when stopped or when the connection goes.
    func freely<T: Sendable>(_ work: @escaping @Sendable () async throws -> T, late: @escaping @Sendable (T) async -> Void = { _ in }) async throws -> T {
        let answer = Once<T>(), id = UUID()
        waiting[id] = { _ = answer.give(.failure($0)) }
        defer { waiting[id] = nil }
        Task.detached {
            do { let made = try await work(); if !answer.give(.success(made)) { await late(made) } } catch { _ = answer.give(.failure(error)) }
        }
        return try await withTaskCancellationHandler { try await withCheckedThrowingContinuation { answer.wait($0) } } onCancel: { _ = answer.give(.failure(CancellationError())) }
    }

    /// One answer, for one who waits, whichever comes first.
    private final class Once<T: Sendable>: Sendable {
        private struct State { var result: Result<T, any Error>?; var waiter: CheckedContinuation<T, any Error>? }
        private let state = Mutex(State())
        /// False when there was an answer already.
        func give(_ result: Result<T, any Error>) -> Bool {
            let (isFirst, waiter) = state.withLock { state -> (Bool, CheckedContinuation<T, any Error>?) in
                guard state.result == nil else { return (false, nil) }
                state.result = result
                defer { state.waiter = nil }
                return (true, state.waiter)
            }
            waiter?.resume(with: result)
            return isFirst
        }
        func wait(_ waiter: CheckedContinuation<T, any Error>) {
            let result = state.withLock { state in
                if state.result == nil { state.waiter = waiter }
                return state.result
            }
            if let result { waiter.resume(with: result) }
        }
    }

    private func connection() async throws -> MongoConnection {
        if let open {
            // The company's list may have come, or changed, since.
            if CompanySettings.current.allowedDatabases == nil { return open.connection }
            if open.cluster == nil { if let member { try onward(member) }; return open.connection }
            await close()
        }
        let login: ConnectionSettings.Authentication = address.password.map { password in
            switch address.options["authmechanism"]?.uppercased() {
            case "SCRAM-SHA-1": .scramSha1(username: address.user, password: password)
            case "SCRAM-SHA-256": .scramSha256(username: address.user, password: password)
            default: .auto(username: address.user, password: password)
            }
        } ?? .unauthenticated
        let source = address.loginDatabase
        var settings: ConnectionSettings
        if address.options["srv"] != nil {
            settings = ConnectionSettings(authentication: login, authenticationSource: source, srvHostname: address.host, targetDatabase: address.database, connectTimeout: 10, socketTimeout: 30, applicationName: "Noodle")
        } else {
            let hosts = address.hosts.compactMap { DataAddress.host($0) }.map { ConnectionSettings.Host(hostname: $0.name, port: $0.port ?? 27017) }
            settings = ConnectionSettings(authentication: login, authenticationSource: source, hosts: hosts, targetDatabase: address.database, useSSL: address.encryption != .off, connectTimeout: 10, socketTimeout: 30, applicationName: "Noodle")
        }
        settings.sslCaCertificatePath = address.certificateFile
        // A cluster names more servers as it goes, and MongoKitten follows them all. With a list from the company, only servers on it are asked, one directly.
        if CompanySettings.current.allowedDatabases != nil {
            let made = try await listed(settings)
            open = (made.connection, nil)
            member = made.host
            return made.connection
        }
        // One server is asked directly: a container in a replica set gives a name that only works inside its network.
        if settings.isSRV || settings.hosts.count > 1 {
            let found = try await freely { [settings] in
                let cluster = try await MongoCluster(connectingTo: settings, logger: Self.logger)
                cluster.slaveOk = true
                return (cluster, try await cluster.next(for: .basic))
            } late: { await $0.0.disconnect(); await $0.1.close() }
            open = (found.1, found.0)
            return found.1
        }
        let connection = try await direct(settings)
        open = (connection, nil)
        return connection
    }

    func direct(_ settings: ConnectionSettings) async throws -> MongoConnection {
        try await freely { try await MongoConnection.connect(settings: settings, logger: Self.logger) } late: { await $0.close() }
    }

    /// The database to ask. Addresses copied from a provider often leave it out, and then most servers hold only one that is not MongoDB's own.
    private var chosen: String?
    private func database() async throws -> String {
        if let known = chosen ?? (address.database.isEmpty ? nil : address.database) { return known }
        let reply = try await ask(["listDatabases": 1 as Int32, "nameOnly": true, "authorizedDatabases": true], "admin")
        let names = ((Document(bytes: reply)["databases"] as? Document)?.values ?? []).compactMap { ($0 as? Document)?["name"] as? String }.filter { !["admin", "local", "config"].contains($0) }.sorted()
        guard let only = names.first, names.count == 1 else {
            guard names.isEmpty else { throw DataPlaces(asked: "", names: names) }
            throw DataRefusal(String(localized: "This login may not see any database. Add its name after the host, as in mongodb://name:password@host/database."))
        }
        chosen = only
        return only
    }

    /// Runs one command and gives the bytes of the reply.
    private func ask(_ command: Document, _ database: String? = nil) async throws -> [UInt8] {
        do {
            let named = if let database { database } else { try await self.database() }
            let connection = try await connection()
            var command = command
            // The server that takes writes when there is one, so the newest documents are there.
            command["$readPreference"] = ["mode": "primaryPreferred"] as Document
            let bytes = try await freely { [command] in
                [UInt8](try await connection.execute(command, namespace: MongoNamespace(to: "$cmd", inDatabase: named)).getDocument().makeData())
            }
            let said = Document(bytes: bytes)
            guard (said["ok"] as? Double) == 1 || (said["ok"] as? Int32) == 1 else { throw refusal(code: (said["code"] as? Int32) ?? 0, text: said["errmsg"] as? String ?? "") }
            return bytes
        } catch {
            // The server stops working for a connection that is gone.
            if Task.isCancelled || error is CancellationError { await close() }
            throw await explain(error)
        }
    }

    func collections() async throws -> [DocumentCollection] {
        let command: Document = ["listCollections": 1 as Int32, "nameOnly": true, "authorizedCollections": true, "cursor": ["batchSize": 5000 as Int32] as Document]
        let named = try BSONReader.batch(try await ask(command)) { $0 }
        var made: [DocumentCollection] = []
        for found in named {
            guard case .text(let name) = found[["name"]], !name.hasPrefix("system.") else { continue }
            try Task.checkCancellation()
            // Counting a collection reads a number the server keeps. Counting a view runs it.
            let isView = found[["type"]] == .text("view")
            let counted = isView ? nil : try? BSONReader.document(try await ask(["count": name, "maxTimeMS": 5000 as Int32]))
            let rows: Int? = switch counted?[["n"]] { case .int(let n): Int(n); case .double(let n): Int(exactly: n.rounded()); default: nil }
            made.append(DocumentCollection(name: name, rows: rows ?? DocumentReader.copiedWhole + 1, isCounted: rows != nil, key: ["_id"]))
        }
        return made
    }

    func sample(_ collection: DocumentCollection, _ count: Int) async throws -> (documents: [DocumentValue], rows: Int) {
        // Everything when it fits. `$sample` may give a document twice, and above a twentieth of a collection it reads and sorts all of it.
        let isAll = !collection.isCounted || collection.rows <= DocumentReader.copiedWhole
        let size = isAll ? max(count, collection.isCounted ? DocumentReader.copiedWhole : 0) : min(count, collection.rows / 25)
        let first: Document = isAll ? ["$limit": Int32(size)] : ["$sample": ["size": Int32(size)] as Document]
        let documents = Box()
        do {
            try await all(["aggregate": collection.name, "pipeline": [first] as Document, "cursor": ["batchSize": 1000 as Int32] as Document, "maxTimeMS": 20_000 as Int32], collection.name) {
                if documents.add($0) > Self.enough { throw Full() }
            } make: { Self.plain($0) }
        } catch is Full {}
        let found = documents.all
        if !collection.isCounted { return (found, found.count < size ? found.count : DocumentReader.copiedWhole + 1) }
        return (found, collection.rows)
    }
    /// Documents of a sample are whole, and some are big.
    private static let enough = 64 << 20
    private struct Full: Error {}
    private final class Box: @unchecked Sendable {
        private(set) var all: [DocumentValue] = []
        private var size = 0
        func add(_ more: [DocumentValue]) -> Int { all += more; size += more.reduce(0) { $0 + $1.size }; return size }
    }
    /// A name with a dot in it cannot be asked for: MongoDB reads it as a field inside another.
    private static func plain(_ value: DocumentValue) -> DocumentValue {
        guard case .fields(let fields) = value else { return value }
        return .fields(fields.compactMap { $0.name.contains(".") || $0.name.hasPrefix("$") || $0.name.isEmpty ? nil : .init(name: $0.name, value: plain($0.value)) })
    }

    func read(_ collection: DocumentCollection, _ fields: [DocumentField], _ batch: @escaping @Sendable ([[DocumentValue]]) async throws -> Void) async throws {
        var shown: Document = [:]
        if !fields.contains(where: { $0.path.first == "_id" }) { shown["_id"] = 0 as Int32 }
        for path in fields.asked { shown[path.joined(separator: ".")] = 1 as Int32 }
        let paths = fields.map { $0.path[...] }
        try await all(["find": collection.name, "projection": shown, "batchSize": 20_000 as Int32, "maxTimeMS": 20_000 as Int32], collection.name, batch) { document in paths.map { document[$0] } }
    }

    private func all<T: Sendable>(_ command: Document, _ collection: String, _ batch: @Sendable ([T]) async throws -> Void, make: (DocumentValue) -> T) async throws {
        var reply = try await ask(command), id = Self.cursor(reply)
        while true {
            do {
                let made = try BSONReader.batch(reply, make)
                if !made.isEmpty { try await batch(made) }
                try Task.checkCancellation()
                guard id != 0 else { return }
                reply = try await ask(["getMore": Int(id), "collection": collection, "batchSize": 20_000 as Int32])
                id = Self.cursor(reply)
            } catch {
                // Else the server keeps it for ten minutes. Nobody waits for this.
                if id != 0 { Task { [id] in _ = try? await ask(["killCursors": collection, "cursors": [Int(id)] as Document]) } }
                throw error
            }
        }
    }

    private static func cursor(_ reply: [UInt8]) -> Int64 {
        let found = Document(bytes: reply)["cursor"]["id"]
        return (found as? Int).map(Int64.init) ?? (found as? Int32).map(Int64.init) ?? 0
    }

    func canWrite() async throws -> Bool? {
        guard address.password != nil else { return true }
        let said = try await ask(["connectionStatus": 1 as Int32, "showPrivileges": true], "admin")
        let database = try await database()
        guard let rights = Document(bytes: said)["authInfo"]["authenticatedUserPrivileges"] as? Document else { return true }
        return rights.values.contains { right in
            guard let right = right as? Document, let actions = right["actions"] as? Document else { return false }
            // Rights over this database, or over all of them.
            guard let place = right["resource"] as? Document, (place["anyResource"] as? Bool) == true || ["", database].contains(place["db"] as? String) else { return false }
            return actions.values.contains { ["insert", "update", "remove", "dropCollection"].contains($0 as? String) }
        }
    }

    func close() async {
        guard let old = open else { return }
        open = nil
        for stop in waiting.values { stop(Gone()) }
        await old.cluster?.disconnect()
        await old.connection.close()
    }

    private struct Gone: Error {}

    // MARK: Errors in plain words

    private func refusal(code: Int32, text said: String) -> DataRefusal {
        switch code {
        case 18: DataRefusal(String(localized: "The database refused this user name or password."))
        case 13: DataRefusal(address.password == nil ? String(localized: "The database asks for a password, and the address has none.") : String(localized: "This login may not read that table: \(said)"))
        case 50: DataRefusal(String(localized: "This took longer than 20 seconds, so it was stopped. A shorter period may help."))
        default: DataRefusal(String(localized: "The database answered: \(said)"))
        }
    }

    private func explain(_ error: any Error) async -> any Error {
        if Task.isCancelled || error is CancellationError { return CancellationError() }
        if error is DataRefusal || error is DataPlaces || error is CompanyRefusal { return error }
        await close()
        if let said = (error as? MongoServerError)?.document { return refusal(code: (said["code"] as? Int32) ?? 0, text: said["errmsg"] as? String ?? "") }
        if error is MongoAuthenticationError { return DataRefusal(String(localized: "The database refused this user name or password.")) }
        let text = String(reflecting: error)
        if text.localizedCaseInsensitiveContains("certificate") { return DataRefusal(String(localized: "The server's certificate could not be verified. If your provider has its own certificate, download it and add tlsCAFile=/path/to/file.pem to the address, after a ? or an &.")) }
        return DataRefusal(String(localized: "Could not connect to \(address.host) on port \(String(address.port)). Check the address and that the database is running."))
    }
}
