import Foundation

/// What is behind the keys.
extension RedisStore {
    /// Columns Noodle adds to what a key holds. A field of the app's own with one of these names wins.
    static let added: Set<String> = ["_id", "key", "type", "value", "items", "expires_in", "bytes"]

    func kinds(_ keys: [String]) async throws -> [Kind?] { try await ask(keys.map { ["TYPE", $0] }).map { $0.string.flatMap(Kind.init) } }

    static func count(_ kind: Kind, _ key: String) -> [String]? {
        switch kind {
        case .hash: ["HLEN", key]
        case .list: ["LLEN", key]
        case .set: ["SCARD", key]
        case .zset: ["ZCARD", key]
        case .stream: ["XLEN", key]
        case .string, .json: nil
        }
    }

    /// One document for each key that is still there. `wanted` is nil when everything is.
    func documents(_ keys: [String], _ wanted: Set<String>?, isMixed: Bool) async throws -> [DocumentValue] {
        var made: [DocumentValue] = []
        made.reserveCapacity(keys.count)
        for start in stride(from: 0, to: keys.count, by: Self.page) {
            try Task.checkCancellation()
            made += try await page(Array(keys[start..<min(start + Self.page, keys.count)]), wanted, isMixed)
        }
        return made
    }

    private func page(_ keys: [String], _ wanted: Set<String>?, _ isMixed: Bool) async throws -> [DocumentValue] {
        func wants(_ name: String) -> Bool { wanted?.contains(name) ?? true }
        let families = families, wantsContent = wanted.map { !$0.subtracting(["_id"]).isEmpty } ?? true
        let kinds = try await kinds(keys)
        // First how much there is, so that nothing big is asked for.
        var first: [[String]] = [], places: [Int?] = []
        for (key, kind) in zip(keys, kinds) {
            // Fields asked for by name are never too many.
            let isNamed = kind == .hash && wanted != nil && !wants("items")
            let count = isNamed ? nil : kind.flatMap { Self.count($0, key) }
            places.append(count == nil ? nil : first.count)
            if let count { first.append(count) }
        }
        let counts = try await ask(first)
        var second: [[String]] = []
        var asked: [(content: Int?, names: [String]?, expiry: Int?, bytes: Int?)] = []
        for (i, key) in keys.enumerated() {
            func add(_ command: [String]) -> Int { second.append(command); return second.count - 1 }
            var content: Int?, names: [String]?
            switch kinds[i] {
            case .string? where wantsContent: content = add(["GETRANGE", key, "0", "\(Self.mostBytes)"])
            case .json? where wantsContent: content = add(["JSON.GET", key])
            case .hash? where wantsContent:
                if let wanted { names = wanted.subtracting(["_id"]).sorted() }
                if let names { content = names.isEmpty ? nil : add(["HMGET", key] + names) } else if let at = places[i], counts[at].int ?? 0 <= Self.mostFields { content = add(["HGETALL", key]) }
            default: break
            }
            asked.append((content, names, wants("expires_in") ? add(["PTTL", key]) : nil, wants("bytes") ? add(["MEMORY", "USAGE", key]) : nil))
        }
        // Some hosts do not let anyone ask for sizes. The rest is worth having without them.
        let found: [RedisReply]
        do { found = try await ask(second) } catch let error as DataRefusal where second.contains(where: { $0[0] == "MEMORY" }) {
            let without = second.map { $0[0] == "MEMORY" ? ["TYPE", $0[2]] : $0 }
            guard let again = try? await ask(without) else { throw error }
            found = zip(second, again).map { $0[0] == "MEMORY" ? .missing : $1 }
        }
        return keys.indices.compactMap { i -> DocumentValue? in
            guard let kind = kinds[i] else { return nil }
            let ask = asked[i], id = families.place(keys[i]).id
            var own: [DocumentValue.Field] = []
            if let content = ask.content.map({ found[$0] }) {
                switch (kind, content) {
                case (.hash, .list(let items)):
                    if let names = ask.names { own = zip(names, items).map { .init(name: $0, value: Self.value($1, named: $0)) } } else { own = Self.pairs(items) }
                case (_, let content):
                    // Cut off, it says nothing.
                    let value = content.string.map { $0.utf8.count > Self.mostBytes && kind == .string ? .other : Self.value(content) } ?? .other
                    if case .fields(let inside) = value { own = inside } else { own = [.init(name: "value", value: value)] }
                }
            }
            own.removeAll { $0.value == .null }
            let taken = Set(own.map(\.name))
            var fields: [DocumentValue.Field] = [.init(name: "_id", value: Self.value(.text(id), named: "_id")), .init(name: "key", value: .text(keys[i]))] + own
            if isMixed { fields.append(.init(name: "type", value: .text(kind == .json ? "json" : kind.rawValue))) }
            if let at = places[i], let count = counts[at].int, kind != .hash || own.isEmpty { fields.append(.init(name: "items", value: .int(count))) }
            if let left = ask.expiry.flatMap({ found[$0].int }) { fields.append(.init(name: "expires_in", value: left < 0 ? .null : .int(left / 1000))) }
            if let size = ask.bytes.flatMap({ found[$0].int }) { fields.append(.init(name: "bytes", value: .int(size))) }
            return .fields(fields.enumerated().filter { !Self.added.contains($1.name) || !taken.contains($1.name) || (2..<2 + own.count).contains($0) }.map(\.element))
        }
    }

    // MARK: One key that holds many things

    func inside(_ key: String, _ kind: Kind, _ more: ([DocumentValue]) async throws -> Bool) async throws {
        func field(_ name: String, _ value: DocumentValue) -> DocumentValue.Field { .init(name: name, value: value) }
        func scan(_ command: String, _ made: ([RedisReply]) -> [DocumentValue]) async throws {
            var from = "0"
            repeat {
                try Task.checkCancellation()
                let page = try await ask([[command, key, from, "COUNT", "1000"]])[0].items
                guard page.count == 2, let next = page[0].string else { return }
                from = next
                if try await !more(made(page[1].items)) { return }
            } while from != "0"
        }
        switch kind {
        case .hash: try await scan("HSCAN") { Self.pairs($0).map { .fields([field("key", .text($0.name)), field("value", $0.value)]) } }
        case .set: try await scan("SSCAN") { $0.map { .fields([field("member", Self.value($0))]) } }
        case .list, .zset:
            var at = 0
            while true {
                try Task.checkCancellation()
                let range = [key, "\(at)", "\(at + 999)"]
                let page = try await ask([kind == .list ? ["LRANGE"] + range : ["ZRANGE"] + range + ["WITHSCORES"]])[0].items
                let made: [DocumentValue] = kind == .zset ? stride(from: 0, to: page.count - 1, by: 2).map { .fields([field("member", Self.value(page[$0])), field("score", Self.value(page[$0 + 1]))]) }
                    : page.enumerated().map { i, item in
                        let place = field("position", .int(Int64(at + i))), value = Self.value(item)
                        if case .fields(let own) = value { return .fields([place] + own.filter { $0.name != "position" }) }
                        return .fields([place, field("item", value)])
                    }
                guard !made.isEmpty, try await more(made), made.count == 1000 else { return }
                at += 1000
            }
        case .stream:
            var from = "-"
            while true {
                try Task.checkCancellation()
                let page = try await ask([["XRANGE", key, from, "+", "COUNT", "1000"]])[0].items
                guard let last = page.last?.items.first?.string else { return }
                let made: [DocumentValue] = page.compactMap { entry in
                    guard let id = entry.items.first?.string else { return nil }
                    let time = id.split(separator: "-").first.flatMap { Int64($0) }, own = Self.pairs(entry.items.last?.items ?? [])
                    return .fields([field("_id", .text(id)), field("added_at", time.map { .time($0) } ?? .null)] + own.filter { $0.name != "added_at" && $0.name != "_id" })
                }
                guard try await more(made), page.count == 1000 else { return }
                from = "(\(last)"
            }
        case .string, .json: return
        }
    }

    static func pairs(_ items: [RedisReply]) -> [DocumentValue.Field] {
        stride(from: 0, to: items.count - 1, by: 2).compactMap { i in items[i].string.map { .init(name: $0, value: value(items[i + 1], named: $0)) } }
    }

    /// Redis holds only text. A number written the usual way is a number; `007` and `+91 98…` are not, and version 3.10 is not 3.1.
    static func value(_ reply: RedisReply, named name: String = "") -> DocumentValue {
        switch reply {
        case .int(let number): return .int(number)
        case .missing: return .null
        case .text(let text):
            guard let first = text.utf8.first else { return .text("") }
            if first == UInt8(ascii: "{"), let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] { return DocumentValue(json: object) }
            if first == UInt8(ascii: "["), (try? JSONSerialization.jsonObject(with: Data(text.utf8))) is [Any] { return .other }
            guard first == UInt8(ascii: "-") || (48...57).contains(first), text.utf8.count < 25 else { return .text(text) }
            if text == "0" || text == "1", ["is_", "has_"].contains(where: name.hasPrefix) { return .bool(text == "1") }
            if let number = Int64(text), String(number) == text { return .int(number) }
            if name == "_id" || name.lowercased().contains("version") { return .text(text) }
            return text.wholeMatch(of: /-?(0|[1-9]\d*)\.\d+/) != nil ? Double(text).map { .double($0) } ?? .text(text) : .text(text)
        default: return .other
        }
    }
}
