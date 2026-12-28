import Foundation
import NIOCore
import NIOSSL
import Synchronization

/// Redis and Valkey. Keys that look alike are the rows of one table; a list, a set or a leaderboard with a key of its own is a table of what is in it.
/// Keys are walked with SCAN, a few at a time, so the server keeps answering the app meanwhile.
struct RedisStore: DocumentStore {
    /// Looked at to find the tables. More keys than this are counted from their share.
    private static let looked = 200_000
    private static let sampled = 2_000
    static let page = 500
    /// A hash or a text bigger than this is not read.
    static let mostFields = 500, mostBytes = 1 << 16

    enum Kind: String { case string, hash, list, set, zset, stream, json = "ReJSON-RL" }
    private enum Source { case keys(prefix: String), inside(key: String, Kind) }
    private struct Known { var families = RedisFamilies([]); var sources: [String: Source] = [:]; var samples: [String: [String]] = [:]; var line: RedisLine? }

    let address: DataAddress
    private final class State: Sendable { let known = Mutex(Known()) }
    private let state = State()

    init(_ address: DataAddress) { self.address = address }
    var families: RedisFamilies { state.known.withLock { $0.families } }
    func close() async { state.known.withLock { let line = $0.line; $0.line = nil; return line }?.close() }

    // MARK: Tables

    func collections() async throws -> [DocumentCollection] {
        let total = Int(try await ask([["DBSIZE"]])[0].int ?? 0)
        guard total > 0 else { throw DataRefusal(String(localized: "Database \(address.database) of this server has no keys.")) }
        var keys = Set<String>(), isAll = true
        try await walk(nil) { found in
            keys.formUnion(found)
            isAll = keys.count < Self.looked
            return isAll
        }
        let families = RedisFamilies(keys)
        var tables: [String: [String]] = [:], alone: [String] = []
        for key in keys.sorted() {
            if key.contains(":") || RedisFamilies.isID(key) { tables[families.place(key).table, default: []].append(key) } else { alone.append(key) }
        }
        // `leaderboard` or `queue:mail`: one key that holds many things.
        var made: [DocumentCollection] = [], sources: [String: Source] = [:]
        let lone = Array(alone.prefix(200)) + tables.filter { $0.value.count == 1 && $0.key != RedisFamilies.rest }.flatMap(\.value)
        for (key, kind) in zip(lone, try await kinds(lone)) {
            let isAlone = !key.contains(":")
            guard let kind, let count = Self.count(kind, key), isAlone || kind != .hash else { continue }
            let name = isAlone ? key : families.place(key).table
            guard sources[name] == nil, !isAlone || tables[name] == nil, let size = try await ask([count])[0].int, size > 0 else { continue }
            sources[name] = .inside(key: key, kind)
            made.append(DocumentCollection(name: name, rows: Int(size), key: [kind == .stream ? "_id" : kind == .list ? "position" : kind == .hash ? "key" : "member"]))
            if isAlone { alone.removeAll { $0 == key } } else { tables[name] = nil }
        }
        if !alone.isEmpty { tables[RedisFamilies.rest, default: []] += alone }
        for (name, found) in tables {
            let rows = isAll ? found.count : Int(Double(found.count) / Double(keys.count) * Double(total))
            sources[name] = .keys(prefix: Self.prefix(found))
            made.append(DocumentCollection(name: name, rows: max(rows, found.count), isCounted: isAll, key: ["_id"]))
        }
        let samples = tables.mapValues { Array($0.shuffled().prefix(Self.sampled)) }
        state.known.withLock { ($0.families, $0.sources, $0.samples) = (families, sources, samples) }
        return made
    }

    /// What all these keys start with, up to a colon, so the server passes over the others.
    static func prefix(_ keys: [String]) -> String {
        guard var shared = keys.first.map({ Substring($0) }) else { return "" }
        for key in keys { while !key.hasPrefix(shared) { shared = shared.dropLast() } }
        return shared.lastIndex(of: ":").map { String(shared[...$0]) } ?? ""
    }

    func sample(_ collection: DocumentCollection, _ count: Int) async throws -> (documents: [DocumentValue], rows: Int) {
        let (source, keys) = state.known.withLock { ($0.sources[collection.name], $0.samples.removeValue(forKey: collection.name) ?? []) }
        guard case .inside(let key, let kind)? = source else {
            return (Self.withoutLists(try await documents(keys, nil, isMixed: collection.name == RedisFamilies.rest)), collection.rows)
        }
        let made = Mutex<[DocumentValue]>([])
        try await inside(key, kind) { found in made.withLock { $0 += found; return $0.count < Self.sampled } }
        return (made.withLock { $0 }, collection.rows)
    }

    /// `cart:7` with a field for every product is a list by name: its fields would be columns by the thousand, and each one is data.
    static func withoutLists(_ documents: [DocumentValue]) -> [DocumentValue] {
        var times: [String: Int] = [:], hashes = 0
        for case .fields(let fields) in documents {
            let own = fields.filter { !added.contains($0.name) }
            if !own.isEmpty { hashes += 1 }
            for field in own { times[field.name, default: 0] += 1 }
        }
        let isScattered = times.count >= 4 && Double(times.values.reduce(0, +)) < 0.3 * Double(times.count * hashes)
        let gone = Set(times.filter { isScattered || hashes >= 50 && $0.value < 5 }.keys)
        guard !gone.isEmpty else { return documents }
        return documents.map { document in
            guard case .fields(let fields) = document else { return document }
            let left = fields.filter { !gone.contains($0.name) }, own = fields.count { !added.contains($0.name) }
            return .fields(isScattered && own > 0 ? left + [.init(name: "items", value: .int(Int64(own)))] : left)
        }
    }

    func read(_ collection: DocumentCollection, _ fields: [DocumentField], _ batch: @escaping @Sendable ([[DocumentValue]]) async throws -> Void) async throws {
        let paths = fields.map { $0.path[...] }, (source, families) = state.known.withLock { ($0.sources[collection.name], $0.families) }
        func rows(_ documents: [DocumentValue]) -> [[DocumentValue]] { documents.map { document in paths.map { document[$0] } } }
        switch source {
        case nil: return
        case .inside(let key, let kind)?:
            try await inside(key, kind) { try await batch(rows($0)); return true }
        case .keys(let prefix)?:
            let wanted = Set(fields.compactMap(\.path.first)), others = state.known.withLock { known in Set(known.sources.compactMap { if case .inside(let key, _) = $0.value { key } else { nil } }) }
            // SCAN may give a key twice when the server grows or shrinks its table meanwhile.
            var seen = Set<String>()
            try await walk(prefix) { found in
                let mine = found.filter { key in
                    let table = key.contains(":") || RedisFamilies.isID(key) ? families.place(key).table : RedisFamilies.rest
                    return table == collection.name && !others.contains(key) && seen.insert(key).inserted
                }
                guard seen.count <= DocumentReader.mostRows else { throw DocumentReader.tooMany(collection.name) }
                try await batch(rows(try await documents(mine, wanted, isMixed: collection.name == RedisFamilies.rest)))
                return true
            }
        }
    }

    /// `more` says whether to go on.
    private func walk(_ prefix: String?, _ more: ([String]) async throws -> Bool) async throws {
        var from = "0"
        let match = (prefix ?? "").isEmpty ? [] : ["MATCH", (prefix ?? "").replacing(/[\\*?\[\]]/) { "\\\($0.output)" } + "*"]
        repeat {
            try Task.checkCancellation()
            let page = try await ask([["SCAN", from] + match + ["COUNT", "1000"]])[0].items
            guard page.count == 2, let next = page[0].string else { throw Self.odd(address) }
            from = next
            let found = page[1].items.compactMap(\.string)
            if !found.isEmpty, try await !more(found) { return }
        } while from != "0"
    }

    // MARK: Asking

    /// Questions share one connection, which is made when it is needed.
    func ask(_ commands: [[String]]) async throws -> [RedisReply] {
        do {
            let replies = try await line().ask(commands)
            for case .refused(let said) in replies where commands.count == 1 || !said.hasPrefix("WRONGTYPE") { throw refusal(said) }
            return replies
        } catch { throw explain(error) }
    }

    private func line() async throws -> RedisLine {
        if let open = state.known.withLock({ $0.line }), open.isOpen { return open }
        let made = try await RedisLine.connect(address)
        try await signIn(made)
        // Two questions may have connected at once. The first one stays.
        return state.known.withLock { known in
            if let first = known.line, first.isOpen { return first }
            known.line = made
            return made
        }
    }

    private func signIn(_ line: RedisLine) async throws {
        let login = address.password.map { [address.user.isEmpty ? "default" : address.user, $0] }
        var hello = try await line.ask([["HELLO", "2"] + (login.map { ["AUTH"] + $0 } ?? [])])[0]
        // Before version 6 there was no HELLO, and only one login.
        if case .refused(let said) = hello, said.lowercased().contains("unknown command") {
            if let password = address.password { if case .refused(let said) = try await line.ask([["AUTH", password]])[0] { throw refusal(said) } }
            let info = try await line.ask([["INFO", "cluster"]])[0].string ?? ""
            hello = .list([.text("mode"), .text(info.contains("cluster_enabled:1") ? "cluster" : "standalone")])
        }
        if case .refused(let said) = hello { throw refusal(said) }
        let said = hello.items.compactMap(\.string)
        // One server of a cluster has only its share of the keys. Numbers from it would be wrong without a word.
        if let mode = said.firstIndex(of: "mode"), said.dropFirst(mode + 1).first == "cluster" { throw DataRefusal(String(localized: "This is one server of a Redis cluster and holds only some of the keys. Noodle cannot read a cluster yet.")) }
        if address.database != "0", case .refused(let said) = try await line.ask([["SELECT", address.database]])[0] { throw refusal(said) }
    }

    /// The server only tells a login that may ask for its own rights.
    func canWrite() async throws -> Bool? {
        guard let name = try? await ask([["ACL", "WHOAMI"]])[0].string, let rights = try? await ask([["ACL", "GETUSER", name]])[0].items,
              let at = rights.firstIndex(of: .text("commands")), let commands = rights.dropFirst(at + 1).first?.string else { return nil }
        let words = commands.split(separator: " ")
        if words.contains(where: { ["+@all", "+@write", "+@dangerous", "allcommands"].contains($0) }) { return !words.contains("-@write") }
        return words.contains { $0.hasPrefix("+") && !["+@read", "+@connection", "+scan", "+type", "+dbsize", "+info", "+ping", "+hello", "+select", "+auth", "+@keyspace"].contains($0) } ? nil : false
    }

    private func refusal(_ said: String) -> DataRefusal {
        switch said.split(separator: " ").first.map(String.init) ?? "" {
        case "WRONGPASS": DataRefusal(String(localized: "The database refused this user name or password."))
        case "NOAUTH": DataRefusal(String(localized: "This server needs a password. Write it as redis://:password@host."))
        case "NOPERM": DataRefusal(String(localized: "This login may not read that: \(said)"))
        case "LOADING": DataRefusal(String(localized: "The server is still loading its data. Try again in a moment."))
        default: DataRefusal(String(localized: "The server answered: \(said)"))
        }
    }
    private static func odd(_ address: DataAddress) -> DataRefusal { DataRefusal(String(localized: "\(address.host) did not answer like Redis.")) }

    private func explain(_ error: any Error) -> any Error {
        if error is CancellationError || error is DataRefusal { return error }
        if Task.isCancelled { return CancellationError() }
        if error is RedisDecoder.Nonsense || (error as? ByteToMessageDecoderError) != nil { return Self.odd(address) }
        if String(describing: error).localizedCaseInsensitiveContains("certificate") { return DataRefusal(PostgresReader.unverified) }
        if error is NIOSSLError || error is BoringSSLError { return DataRefusal(String(localized: "\(address.host) does not offer an encrypted connection, so Noodle did not send the password.")) }
        if error is ChannelError || error is IOError, state.known.withLock({ $0.line != nil }) { return DataRefusal(String(localized: "The connection to \(address.host) was closed. Try again.")) }
        return DataRefusal(String(localized: "Could not connect to \(address.host) on port \(String(address.port)). Check the address and that the database is running."))
    }
}
