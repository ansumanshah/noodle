import Foundation
import NoodleCore

/// Asks a database of documents. MongoDB groups in its own language, Elasticsearch cannot join and DynamoDB can do neither, so what a question
/// needs is copied into SQLite in memory and asked there, with the same words as a SQLite file. Only the fields a question uses are read,
/// nothing is written to disk, and the copy is used for a few minutes so that a changed choice does not read the database again.
public actor DocumentReader: DataReader {
    /// More than this is a job for a warehouse, not for a page that answers in seconds.
    static let mostRows = 1_000_000
    /// A collection this small is copied whole, so the next question finds everything there.
    static let copiedWhole = 20_000
    static let sampled = 10_000
    static let keptFor = Duration.seconds(300)

    private struct Shape {
        var collection: DocumentCollection, fields: [DocumentField], fits: [String: DocumentFit], links: [DataSchema.Parent], time: String?
        /// Few and small enough to copy with every field.
        var isWhole = false
        /// Its key is a field of the app's own, which nothing keeps from being there twice.
        var isOwnKey = false
    }
    private struct Copy { var fields: Set<String>; var at: ContinuousClock.Instant; var left: [String: Int]; var isUnique: Bool }
    /// Tables of one answer are copied within this of each other: an order must not come without the person who made it.
    private static let together = Duration.seconds(30)
    static let mostBytes = 512 << 20

    private let store: any DocumentStore
    public nonisolated let address: DataAddress
    private var memory: SQLiteReader
    private var shapes: [String: Shape] = [:]
    private var copies: [String: Copy] = [:]
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var letting: Task<Void, Never>?

    init(_ store: any DocumentStore, _ address: DataAddress) {
        (self.store, self.address) = (store, address)
        memory = SQLiteReader(memoryFor: address)
    }

    // MARK: Asking

    public func table(_ sql: String, limit: Int, seconds: Int, zone: String, named: Bool) async throws -> DataTable {
        await turn()
        defer { next(); letGoSoon() }
        try Task.checkCancellation()
        if shapes.isEmpty { _ = try await look() }
        let end = ContinuousClock.now + .seconds(seconds)
        let needed = try await memory.uses(sql).filter { shapes[$0.key] != nil }
        try await within(seconds) { reader in
            let stale = needed.contains { !reader.isFresh($0.key, $0.value) }
            try await withThrowingTaskGroup(of: Void.self) { group in
                for (table, columns) in needed where stale && !(reader.isFresh(table, columns) && reader.age(table) < Self.together) { group.addTask { try await reader.copy(table, columns) } }
                try await group.waitForAll()
            }
        }
        for (table, copy) in needed.keys.compactMap({ name in copies[name].map { (name, $0) } }) where !copy.isUnique {
            guard !needed.keys.contains(where: { shapes[$0]?.links.contains { $0.table == table } == true }) else {
                throw DataRefusal(String(localized: "Several documents in \(table) have the same id, so Noodle cannot tell which one the others belong to."))
            }
        }
        tell(needed)
        let left = (end - .now).components.seconds
        return try await memory.table(sql, limit: limit, seconds: max(1, Int(left)), zone: zone, named: named)
    }

    private func age(_ table: String) -> Duration { copies[table].map { ContinuousClock.now - $0.at } ?? .seconds(Int64.max / 2) }
    private func isFresh(_ table: String, _ columns: Set<String>) -> Bool { age(table) < store.keptFor && columns.subtracting([""]).isSubset(of: copies[table]?.fields ?? []) }

    /// What the numbers leave out, and how old they are.
    private func tell(_ needed: [String: Set<String>]) {
        guard let notes = DataNotes.current else { return }
        for (table, columns) in needed.sorted(by: { $0.key < $1.key }) {
            for (column, count) in (copies[table]?.left ?? [:]).sorted(by: { $0.key < $1.key }) where columns.contains(column) {
                if let fit = shapes[table]?.fits[column] { notes.add(fit.note(count, "\(table).\(column)")) }
            }
        }
        if let oldest = needed.keys.map({ age($0) }).max(), oldest > .seconds(60), oldest < .seconds(3600) {
            notes.add(String(localized: "Counted in a copy from \(Date(timeIntervalSinceNow: -Double(oldest.components.seconds)).formatted(date: .omitted, time: .shortened))."))
        }
    }

    private func copy(_ table: String, _ columns: Set<String>) async throws {
        guard let shape = shapes[table] else { return }
        let old = copies[table]
        guard shape.collection.rows <= Self.mostRows else { throw Self.tooMany(table) }
        // What earlier questions used is read along, so going back and forth between two choices settles.
        let wanted = columns.union(old?.fields ?? [])
        let fields = shape.isWhole ? shape.fields : shape.fields.enumerated().filter { $0.offset == 0 || wanted.contains($0.element.name) }.map(\.element)
        copies[table] = nil
        // Every column exists, and those not read are empty: the names in a question must be known before anything is read.
        let filling = "noodle filling \(table)", began = ContinuousClock.now
        try await memory.make(filling, fields)
        let count = Counter(), fits = fields.map { shape.fits[$0.name] }
        do {
            try await store.read(shape.collection, fields) { [memory] rows in
                var left = [Int](repeating: 0, count: fits.count), size = 0, fitted: [[DocumentValue]] = []
                fitted.reserveCapacity(rows.count)
                for row in rows {
                    fitted.append(zip(row, fits).enumerated().map { i, pair in
                        guard let fit = pair.1 else { return pair.0 }
                        guard let value = fit.value(pair.0) else { left[i] += 1; return .null }
                        size += value.size
                        return value
                    })
                }
                let so = count.add(rows.count, size, left)
                guard so.rows <= Self.mostRows else { throw Self.tooMany(table) }
                guard so.bytes <= Self.mostBytes else { throw DataRefusal(String(localized: "What this question needs from \(table) is too big to copy into memory.")) }
                try await memory.add(fitted, to: filling)
            }
        } catch {
            try? await memory.change("drop table if exists \(DataEngine.sqlite.name(filling))")
            throw error
        }
        try Task.checkCancellation()
        try await memory.make(table, shape.fields)
        let (into, from, names) = (DataEngine.sqlite.name(table), DataEngine.sqlite.name(filling), fields.map { DataEngine.sqlite.name($0.name) }.joined(separator: ", "))
        let time = shape.time.flatMap { time in fields.contains { $0.name == time } ? ", " + DataEngine.sqlite.name(time) : nil } ?? ""
        // The columns questions join by. Without them a funnel over a hundred thousand events takes minutes.
        let keys = Set(shape.links.map(\.column) + (fields.first.map { [$0.name] } ?? [])).filter { key in fields.contains { $0.name == key } }.sorted()
        let indexes = keys.enumerated().map { "create index \(DataEngine.sqlite.name("noodle \($0.offset) \(table)")) on \(into) (\(DataEngine.sqlite.name($0.element))\($0.element == shape.time ? "" : time))" }
        try await memory.change("insert into \(into) (\(names)) select * from \(from); drop table \(from); \(indexes.map { $0 + ";" }.joined(separator: " ")) analyze \(into)")
        var isUnique = true
        if shape.isOwnKey, let key = fields.first.map({ DataEngine.sqlite.name($0.name) }) {
            isUnique = try await memory.rows("select count(\(key)) = count(distinct \(key)) from \(into)", limit: 1, seconds: 20).first?.first?.int == 1
        }
        let left = zip(fields, count.left).filter { $0.1 > 0 }.map { ($0.0.name, $0.1) }
        copies[table] = Copy(fields: Set(fields.map(\.name)), at: began, left: Dictionary(uniqueKeysWithValues: left), isUnique: isUnique)
    }

    /// What the copy holds now, for tests.
    func copied(_ table: String) async throws -> Int64? { try await memory.rows("select count(*) from \(DataEngine.sqlite.name(table))", limit: 1, seconds: 5).first?.first?.int }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var (rows, bytes, missed) = (0, 0, [Int]())
        var left: [Int] { lock.withLock { missed } }
        func add(_ more: Int, _ size: Int, _ left: [Int]) -> (rows: Int, bytes: Int) {
            lock.withLock {
                rows += more; bytes += size
                missed = missed.isEmpty ? left : zip(missed, left).map(+)
                return (rows, bytes)
            }
        }
    }

    static func tooMany(_ table: String) -> DataRefusal {
        DataRefusal(String(localized: "\(table) holds more than \(mostRows.formatted()) documents. Noodle copies what a question needs into memory, and that is too much for it."))
    }

    /// Reading stops when the time is up, whatever the network does.
    private func within<T: Sendable>(_ seconds: Int, _ work: @escaping @Sendable (isolated DocumentReader) async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask { try await work(self) }
            group.addTask { try await Task.sleep(for: .seconds(seconds)); return nil }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let done = first else { throw DataRefusal(String(localized: "Reading the documents took longer than 20 seconds, so it was stopped.")) }
            return done
        }
    }

    /// One question at a time: two that need the same documents read them once.
    private func turn() async { if busy { await withCheckedContinuation { waiting.append($0) } } else { busy = true } }
    private func next() { if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() } }

    /// The copy goes when nobody asks for a while, so an open page holds no memory.
    private func letGoSoon() {
        letting?.cancel()
        letting = Task { [weak self] in
            do { try await Task.sleep(for: Self.keptFor, tolerance: .seconds(20)) } catch { return }
            await self?.letGo()
        }
    }
    private func letGo() async {
        guard !busy else { return }
        // A question that comes meanwhile waits: it must not find the tables half made.
        busy = true
        defer { next() }
        copies = [:]
        await memory.close()
        try? await prepare()
        await store.close()
    }
    public func close() async {
        letting?.cancel()
        (copies, shapes) = ([:], [:])
        await memory.close()
        await store.close()
    }
    public func canWrite() async throws -> Bool? { try await store.canWrite() }

    // MARK: Tables

    public func schema() async throws -> DataSchema {
        await turn()
        defer { next(); letGoSoon() }
        return try await look()
    }

    /// Empty tables with every column, for `uses` to look at.
    private func prepare() async throws { for (name, shape) in shapes { try await memory.make(name, shape.fields) } }

    private struct Sampled: Sendable { var collection: DocumentCollection; var fields: [DocumentField]; var documents: [[DocumentValue]]; var size: Int }

    /// A link is only a guess from names. When none of its values is found on the other side, it points at something else.
    private static func leadsNowhere(_ link: DataSchema.Parent, from table: String, to parent: Sampled, in described: SQLiteReader) async -> Bool {
        func name(_ text: String) -> String { DataEngine.sqlite.name(text) }
        let sql = "select count(*), coalesce(sum(x in (select \(name(link.key)) from \(name(link.table)))), 0) from (select distinct \(name(link.column)) x from \(name(table)) where \(name(link.column)) is not null limit 5000)"
        guard let found = try? await described.rows(sql, limit: 1, seconds: 3).first, let asked = found[0].int, let hits = found[1].int, hits == 0, asked >= 5 else { return false }
        // From a sample of a big table, finding none can be chance.
        return Double(asked) * Double(parent.documents.count) / Double(max(1, parent.collection.rows)) >= 20 || parent.documents.count >= parent.collection.rows
    }

    private func look() async throws -> DataSchema {
        let listed = try await store.collections().filter { !DataSchema.isTool($0.name) }.sorted { ($1.rows, $0.name) < ($0.rows, $1.name) }
        // SQLite does not tell `Users` from `users`. The bigger one stays.
        var names = Set<String>()
        let distinct = listed.filter { names.insert($0.name.lowercased()).inserted }
        guard !listed.isEmpty else { throw DataRefusal(String(localized: "There is nothing to read in \(address.description), or this login may not see it.")) }
        let chosen = distinct.prefix(DataSchema.maxTables), (found, failure) = await sample(Array(chosen))
        guard !found.isEmpty else { throw failure ?? DataRefusal(String(localized: "Every collection in \(address.description) is empty.")) }
        // The sample stands in for the documents while the tables are described: which columns are times, and which few values are common.
        let described = SQLiteReader(memoryFor: address)
        var ownKeys = Set<String>(), shared = Set<String>()
        for sampled in found {
            // Documents with an `id` of their own are known by it, also to the documents that point at them.
            // Unless two have the same one: joined by it, an order would be counted for both.
            let place = sampled.fields.firstIndex { $0.path == ["id"] && $0.isAlwaysThere }, unique = sampled.fields.firstIndex { $0.path == ["_id"] }
            let ids = place.map { place in Set(sampled.documents.map { $0[place] }).count }, all = unique.map { unique in Set(sampled.documents.map { $0[unique] }).count } ?? sampled.documents.count
            let own = ids == all, given = sampled.collection.key.flatMap { key in sampled.fields.first { $0.path == key }?.name }
            if own { ownKeys.insert(sampled.collection.name) }
            if !own, ids != nil, given == nil || given == "id" { shared.insert(sampled.collection.name) }
            // An `id` that only some have, in a table known by two keys together, tells nothing apart.
            if ids == nil, given == nil, sampled.fields.contains(where: { $0.path == ["id"] }) { shared.insert(sampled.collection.name) }
            let key = own ? nil : given == "id" && ids != nil ? nil : given
            try await described.make(sampled.collection.name, sampled.fields, key: key)
            try await described.add(sampled.documents, to: sampled.collection.name)
        }
        var schema = try await described.schema()
        for i in schema.tables.indices {
            var kept: [DataSchema.Parent] = []
            for link in schema.tables[i].parents where !schema.tables.contains(where: { $0.name == link.table && shared.contains($0.relation) }) {
                if let parent = found.first(where: { $0.collection.name == link.table }), await Self.leadsNowhere(link, from: schema.tables[i].relation, to: parent, in: described) { continue }
                kept.append(link)
            }
            schema.tables[i].parents = kept
            schema.tables[i].keyRepeats = shared.contains(schema.tables[i].relation)
        }
        await described.close()
        for i in schema.tables.indices {
            guard let sampled = found.first(where: { $0.collection.name == schema.tables[i].relation }) else { continue }
            schema.tables[i].rows = sampled.collection.rows
            if sampled.documents.count < sampled.collection.rows {
                // Something rare may be missing from a sample.
                for j in schema.tables[i].columns.indices { schema.tables[i].columns[j].valuesAreComplete = false }
            }
        }
        schema.leftOut = listed.count - found.count
        (shapes, copies) = ([:], [:])
        for sampled in found {
            let table = schema.table(sampled.collection.name)
            var fields = sampled.fields
            // The key comes first: it is always read.
            if let key = fields.firstIndex(where: { $0.name == table?.key }) { fields.insert(fields.remove(at: key), at: 0) }
            let fits = Dictionary(uniqueKeysWithValues: (table?.columns ?? []).map { ($0.name, DocumentFit(kind: $0.kind, clock: $0.clock)) })
            let size = sampled.size / max(1, sampled.documents.count) * sampled.collection.rows
            shapes[sampled.collection.name] = Shape(collection: sampled.collection, fields: fields, fits: fits, links: table?.parents ?? [], time: table?.time,
                                                    isWhole: sampled.collection.rows <= Self.copiedWhole && size <= Self.mostBytes / 8, isOwnKey: ownKeys.contains(sampled.collection.name))
        }
        await memory.close()
        try await prepare()
        return schema
    }

    /// A few at a time, and what is not there after 20 seconds is left out.
    private func sample(_ collections: [DocumentCollection]) async -> ([Sampled], (any Error)?) {
        let enough = ContinuousClock.now + .seconds(20)
        return await withTaskGroup(of: Result<Sampled?, any Error>.self) { [store] group in
            var (made, failure, rest): ([Sampled], (any Error)?, ArraySlice<DocumentCollection>) = ([], nil, collections[...])
            func start() {
                guard ContinuousClock.now < enough, let collection = rest.popFirst() else { return }
                group.addTask {
                    do {
                        let (documents, rows) = try await store.sample(collection, Self.sampled), fields = DocumentField.found(in: documents)
                        guard !fields.isEmpty else { return .success(nil) }
                        var known = collection
                        known.rows = max(rows, documents.count)
                        return .success(Sampled(collection: known, fields: fields, documents: documents.map { document in fields.map { document[$0.path[...]] } }, size: documents.reduce(0) { $0 + $1.size }))
                    } catch { return .failure(error) }
                }
            }
            for _ in 0..<4 { start() }
            for await result in group {
                switch result {
                case .success(let sampled): if let sampled { made.append(sampled) }
                case .failure(let error): failure = failure ?? error
                }
                start()
            }
            return (made, failure)
        }
    }
}
