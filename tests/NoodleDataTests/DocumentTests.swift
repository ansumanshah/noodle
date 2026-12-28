import Foundation
import NoodleCore
import Synchronization
import Testing
@testable import NoodleData

/// Databases of documents, answered from a copy in memory. The documents here come from a list, so no server is needed.
@Suite struct DocumentTests {
    /// Remembers what was read, and can grow or fail.
    private final class Store: DocumentStore {
        struct State { var documents: [String: [DocumentValue]]; var read: [String] = []; var fails = false; var key: [String]? = ["_id"] }
        let state: Mutex<State>
        init(_ documents: [String: [DocumentValue]]) { state = Mutex(State(documents: documents)) }
        func collections() async throws -> [DocumentCollection] { state.withLock { state in state.documents.map { DocumentCollection(name: $0.key, rows: $0.value.count, key: state.key) } } }
        func sample(_ collection: DocumentCollection, _ count: Int) async throws -> (documents: [DocumentValue], rows: Int) { state.withLock { let all = $0.documents[collection.name] ?? []; return (Array(all.prefix(count)), all.count) } }
        func read(_ collection: DocumentCollection, _ fields: [DocumentField], _ batch: @escaping @Sendable ([[DocumentValue]]) async throws -> Void) async throws {
            let (found, fails) = state.withLock { state in
                state.read.append("\(collection.name): \(fields.map(\.name).joined(separator: " "))")
                return (state.documents[collection.name] ?? [], state.fails)
            }
            try await batch(found.prefix(fails ? 1 : .max).map { document in fields.map { document[$0.path[...]] } })
            if fails { throw DataRefusal("gone") }
        }
        func canWrite() async throws -> Bool? { false }
        func close() async {}
        var read: [String] { state.withLock { $0.read } }
    }

    private static func document(_ fields: KeyValuePairs<String, DocumentValue>) -> DocumentValue { .fields(fields.map { .init(name: $0.key, value: $0.value) }) }
    /// 2026-11-01 12:00 UTC, and days after it.
    private static func day(_ days: Double) -> DocumentValue { .time(1_793_534_400_000 + Int64(days * 86_400_000)) }

    private static func shop(_ people: Int = 4) -> [String: [DocumentValue]] {
        let users = (1...people).map { i in
            document(["_id": .int(Int64(i)), "address": document(["city": .text(i % 2 == 0 ? "Pune" : "Oslo"), "geo": document(["lat": .double(1.5)])]), "tags": .other, "isStaff": .bool(i == 4), "createdAt": day(Double(i % 30))])
        }
        let orders: [DocumentValue] = [
            document(["_id": .text("a"), "userId": .int(1), "total": .double(12.5), "paid_at": .text("2026-11-03T10:00:00Z")]),
            document(["_id": .text("b"), "userId": .int(1), "total": .int(3), "paid_at": .text("2026-11-04T23:30:00+05:30")]),
            document(["_id": .text("c"), "userId": .int(2), "total": .null, "paid_at": .text("2026-12-20T00:00:00Z")]),
        ]
        return ["users": users, "orders": orders]
    }

    private func reader(_ store: Store) throws -> DocumentReader { DocumentReader(store, try DataAddress("mongodb://127.0.0.1/shop")) }
    private func answer(_ reader: DocumentReader, _ json: String) async throws -> [[JSONValue]] {
        try await AskData(schema: reader.schema(), clock: Shop.clock, model: DataModel { _, _ in "" }, reader: reader).run(Shop.plan(json)).rows
    }
    private static func counting(_ source: String, _ more: String = "") -> String { #"{"kind": "numbers", "title": "t", "measures": [{"name": "n", "source": ""# + source + #"", "count": "rows"}]"# + more + "}" }

    @Test func fieldsBecomeColumns() async throws {
        let schema = try await reader(Store(Self.shop())).schema(), users = try #require(schema.table("users"))
        #expect(users.columns.map(\.name) == ["id", "address_city", "address_geo_lat", "isStaff", "createdAt"] && users.key == "id" && users.time == "createdAt" && schema.people == "users")
        #expect(users.columns.map(\.kind) == [.number, .text, .number, .bool, .time])
        #expect(schema.table("orders")?.parents == [.init(table: "users", column: "userId", key: "id")])
        #expect(schema.column("orders.total")?.nullable == true && schema.column("orders.paid_at")?.kind == .time && schema.column("users.address_city")?.nullable == false)
    }

    @Test func documentsAreCountedJoinedAndAddedUp() async throws {
        let reader = try reader(Store(Self.shop()))
        let sums = try await answer(reader, #"{"kind": "numbers", "title": "t", "measures": [{"name": "n", "source": "orders", "count": "sum", "field": "orders.total"}], "by": ["users.address_city"]}"#)
        #expect(sums == [[.string("Oslo"), .double(15.5)], [.string("Pune"), .int(0)]], "\(sums)")
        // Half past eleven in the evening in India is six in the evening in UTC, the same day.
        #expect(try await answer(reader, Self.counting("orders", #", "per": "day", "period": {"from": "2026-11-01", "to": "2026-11-30"}"#)) == [[.string("2026-11-03"), .int(1)], [.string("2026-11-04"), .int(1)]])
    }

    @Test func onlyWhatAQuestionUsesIsReadAndOnlyOnce() async throws {
        let store = Store(Self.shop(DocumentReader.copiedWhole + 5)), reader = try reader(store)
        let schema = try await reader.schema(), asking = AskData(schema: schema, clock: Shop.clock, model: DataModel { _, _ in "" }, reader: reader)
        let staff = try Shop.plan(Self.counting("users", #", "by": ["users.isStaff"]"#))
        #expect(try await asking.run(staff).rows.count == 2)
        #expect(store.read == ["users: id isStaff"])
        _ = try await asking.run(staff)
        #expect(store.read.count == 1)
        // Another choice needs another field; the first ones come along, so going back reads nothing.
        _ = try await asking.run(Shop.plan(Self.counting("users", #", "by": ["users.address_city"]"#)))
        _ = try await asking.run(staff)
        #expect(store.read == ["users: id isStaff", "users: id address_city isStaff"])
    }

    @Test func halfACopyIsNeverCounted() async throws {
        let store = Store(Self.shop()), reader = try reader(store)
        _ = try await reader.schema()
        store.state.withLock { $0.fails = true }
        await #expect(throws: DataRefusal("gone")) { try await reader.rows("select count(*) from users") }
        #expect(try await reader.copied("users") == 0)
        store.state.withLock { $0.fails = false }
        #expect(try await reader.rows("select count(*) from users") == [[.int(4)]])
        await #expect(throws: DataRefusal("Noodle only reads this database.")) { try await reader.rows("delete from users") }
        await reader.close()
        #expect(try await reader.rows("select count(*) from users") == [[.int(4)]])
    }

    @Test func sameNamesInOtherCaseDoNotMix() async throws {
        var documents = Self.shop()
        documents["Users"] = [Self.document(["_id": .int(9)])]
        let reader = try reader(Store(documents)), schema = try await reader.schema()
        #expect(schema.tables.map(\.name) == ["orders", "users"] && schema.leftOut == 1)
        #expect(try await reader.rows("select count(*) from users") == [[.int(4)]])
    }

    @Test func fieldsAreTypedByEveryValue() {
        func type(_ values: DocumentValue...) -> String? { DocumentField.found(in: values.map { Self.document(["x": $0]) }).first?.type }
        #expect(type(.int(1), .double(2)) == "REAL" && type(.int(1), .null) == "INTEGER" && type(.bool(true)) == "BOOLEAN" && type(.int(1), .text("a")) == "")
        #expect(type(.text("2026-12-01"), .text("")) == "DATETIME" && type(.text("2026-12-01"), .text("soon")) == "TEXT" && type(.text("")) == "TEXT" && type(.text("2026-12-01"), .time(0)) == "DATETIME")
        #expect(type(.null) == nil && type(.other) == nil)
        let both = DocumentField.found(in: [Self.document(["_id": .text("x"), "id": .int(1), "a.b": .int(1), "a": Self.document(["b": .int(2)])])])
        #expect(both.map(\.name) == ["_id", "id", "a_b", "a_b_2"])
        let many = DocumentField.found(in: [Self.document(["_id": .int(1)]), .fields([.init(name: "_id", value: .int(2))] + (0..<5000).map { .init(name: "u\($0)", value: .int(1)) })])
        #expect(many.count == 150 && many.first?.name == "id")
    }

    @Test func momentsAreWrittenForAnyYear() {
        #expect(DocumentValue.stamp(0) == "1970-01-01 00:00:00.000" && DocumentValue.stamp(-1) == "1969-12-31 23:59:59.999" && DocumentValue.stamp(1_793_534_400_250) == "2026-11-01 12:00:00.250")
        #expect(DocumentValue.stamp(951_782_400_000) == "2000-02-29 00:00:00.000" && DocumentValue.stamp(-62_135_596_800_000) == "0001-01-01 00:00:00.000" && DocumentValue.stamp(.max) == "")
    }

    // MARK: What a sample cannot know

    @Test func idsThatAreThereTwiceAreNotJoined() async throws {
        // Every tenant numbers its own people. Joined by `id`, each order would be counted once for each of them.
        let users = (0..<20).map { i in Self.document(["_id": .text("x\(i)"), "id": .int(Int64(i % 10)), "tenant": .text(i < 10 ? "a" : "b")]) }
        let orders = (0..<10).map { i in Self.document(["_id": .text("o\(i)"), "userId": .int(Int64(i)), "total": .int(5)]) }
        let schema = try await reader(Store(["users": users, "orders": orders])).schema()
        #expect(schema.table("orders")?.parents == [] && schema.table("users")?.key == "_id")
    }

    @Test func anIdOnlySomeHaveIsNotJoined() async throws {
        // One table for everything: a customer's profile and address both say whose they are, and the settings have no id.
        let items = [Self.document(["PK": .text("c7"), "SK": .text("profile"), "id": .int(7)]), Self.document(["PK": .text("c7"), "SK": .text("address"), "id": .int(7)]), Self.document(["PK": .text("app"), "SK": .text("settings")])]
        let orders = (0..<3).map { Self.document(["PK": .text("o\($0)"), "id": .int(Int64($0)), "customer_id": .int(7)]) }
        let store = Store(["customers": items, "orders": orders])
        store.state.withLock { $0.key = nil }
        let schema = try await reader(store).schema()
        #expect(schema.table("customers")?.keyRepeats == true && schema.table("orders")?.parents == [])
    }

    @Test func idsThatTurnOutToBeThereTwiceStopTheJoin() async throws {
        let store = Store(Self.shop()), reader = try reader(store)
        store.state.withLock { state in
            state.documents["users"] = (1...4).map { Self.document(["_id": .text("x\($0)"), "id": .int(Int64($0)), "name": .text("n")]) }
        }
        let schema = try await reader.schema()
        #expect(schema.table("orders")?.parents == [.init(table: "users", column: "userId", key: "id")])
        store.state.withLock { $0.documents["users"]?.append(Self.document(["_id": .text("x5"), "id": .int(1), "name": .text("m")])) }
        #expect(try await reader.rows("select count(*) from users") == [[.int(5)]])
        await #expect(throws: DataRefusal.self) { try await reader.rows("select count(*) from orders join users on users.id = orders.userId") }
    }

    @Test func linksWithNothingOnTheOtherSideAreDropped() async throws {
        let users = (0..<8).map { Self.document(["_id": .int(Int64($0)), "name": .text("n")]) }
        let orders = (0..<8).map { Self.document(["_id": .int(Int64($0)), "userId": .int(Int64(1000 + $0))]) }
        #expect(try await reader(Store(["users": users, "orders": orders])).schema().table("orders")?.parents == [])
    }

    @Test func valuesOfAnotherKindAreLeftOutAndSaid() async throws {
        let store = Store(Self.shop()), reader = try reader(store)
        let asking = AskData(schema: try await reader.schema(), clock: Shop.clock, model: DataModel { _, _ in "" }, reader: reader)
        store.state.withLock { state in
            for (i, value) in [DocumentValue.text("12,50"), .text("$8"), .other, .text("4.5"), .text("")].enumerated() {
                state.documents["orders"]?.append(Self.document(["_id": .text("n\(i)"), "userId": .int(1), "total": value, "paid_at": .time(1_793_700_000_000)]))
            }
        }
        let answer = try await asking.run(Shop.plan(#"{"kind": "numbers", "title": "t", "measures": [{"name": "n", "source": "orders", "count": "sum", "field": "orders.total"}]}"#))
        #expect(answer.rows == [[.double(20)]] && answer.notes.contains { $0.contains("3") && $0.contains("orders.total") }, "\(answer)")
        // A question that does not use the field is not bothered with it.
        #expect(try await asking.run(Shop.plan(Self.counting("orders"))).notes.isEmpty)
    }

    @Test func valuesFitOrAreLeftOut() {
        func fit(_ kind: DataSchema.Column.Kind, _ clock: DataSchema.Column.Clock, _ value: DocumentValue) -> DocumentValue? { DocumentFit(kind: kind, clock: clock).value(value) }
        func fit(_ kind: DataSchema.Column.Kind, _ value: DocumentValue) -> DocumentValue? { fit(kind, .text, value) }
        #expect(fit(.number, .text("12.5")) == .double(12.5) && fit(.number, .text("nan")) == nil && fit(.number, .text("")) == .null && fit(.number, .bool(true)) == nil)
        #expect(fit(.time, .int(1_793_534_400)) == .time(1_793_534_400_000) && fit(.time, .int(1_793_534_400_250)) == .time(1_793_534_400_250) && fit(.time, .int(7)) == nil)
        #expect(fit(.time, .milliseconds, .text("2026-12-01")) == nil && fit(.time, .milliseconds, .time(5)) == .int(5) && fit(.time, .text("Dec 1 2026")) == nil)
        #expect(fit(.day, .text("2026-12-01")) == .text("2026-12-01") && fit(.day, .text("2026-12-01T10:00:00Z")) == nil && fit(.day, .text("2026-13-01")) == nil)
        #expect(fit(.bool, .int(1)) == .int(1) && fit(.bool, .int(2)) == nil && fit(.text, .int(2)) == .int(2) && fit(.text, .other) == nil)
    }

    @Test func namesThatAreDataAreNotShown() {
        func names(_ documents: [DocumentValue]) -> [String] { DocumentField.found(in: documents).map(\.name) }
        #expect(names([Self.document(["members": Self.document(["ann@example.com": .bool(true), "+919812345678": .bool(true), "5f1c0a9be1382300aa11bb22": .int(1), "count": .int(2)])])]) == ["members_count"])
        // Everyone has other names in it, so it is a list.
        let friends = (0..<20).map { i in Self.document(["_id": .int(Int64(i)), "friends": Self.document(["ann\(i)": .int(1)])]) }
        #expect(names(friends) == ["id"])
        // A rare name inside an object most documents have.
        let plans = (0..<60).map { i in Self.document(["_id": .int(Int64(i)), "plan": i == 7 ? Self.document(["name": .text("pro"), "ann": .int(1)]) : Self.document(["name": .text("pro")])]) }
        #expect(names(plans) == ["id", "plan_name"])
        // The same people every week.
        #expect(names([Self.document(["week": .int(1), "Order Total": .int(9), "hours": Self.document(["Priya Shah": .int(38), "Tom Reed": .int(40)])])]).sorted() == ["Order Total", "week"])
    }

    @Test func theSpellingMostDocumentsUseKeepsTheName() {
        let fields = DocumentField.found(in: [Self.document(["Total": .int(5)])] + (0..<9).map { _ in Self.document(["total": .int(1)]) })
        #expect(fields.map(\.name) == ["Total_2", "total"] && fields.map(\.path) == [["Total"], ["total"]])
    }

    @Test func aFieldThatIsAWordAndAnObjectIsAskedForOnce() {
        let fields = DocumentField.found(in: [Self.document(["address": .text("12 Main St")]), Self.document(["address": Self.document(["city": .text("Pune")])])])
        #expect(fields.map(\.name) == ["address", "address_city"] && fields.asked == [["address"]])
    }

    /// A server that takes the connection and then says nothing. The question ends, and so does the next one.
    @Test(arguments: ["mongodb://127.0.0.1:%d/shop", "elasticsearch://127.0.0.1:%d", "dynamodb://a:b@127.0.0.1:%d", "redis://127.0.0.1:%d"]) func aSilentServerDoesNotHoldAQuestion(_ address: String) async throws {
        let silent = socket(AF_INET, SOCK_STREAM, 0)
        defer { Darwin.close(silent) }
        var place = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        (place.sin_family, place.sin_addr.s_addr) = (sa_family_t(AF_INET), inet_addr("127.0.0.1"))
        let isOpen = withUnsafeMutablePointer(to: &place) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(silent, $0, size) == 0 && listen(silent, 8) == 0 && getsockname(silent, $0, &size) == 0 } }
        try #require(isOpen)
        let reader = try DataAddress(address.replacing("%d", with: String(UInt16(bigEndian: place.sin_port)))).reader()
        for _ in 0..<2 {
            let asking = Task { try await reader.schema() }, start = ContinuousClock.now
            try await Task.sleep(for: .milliseconds(300))
            asking.cancel()
            await #expect(throws: CancellationError.self) { try await asking.value }
            #expect(ContinuousClock.now - start < .seconds(5))
        }
        await reader.close()
    }

    @Test func aTableWithALimitIsReadSlowly() {
        let left = DynamoStore.Allowance(), start = ContinuousClock.now
        #expect(!left.isLimited("a") && left.wait("a") == .zero)
        left.set("a", 10)
        left.take("a", 1400)
        #expect(left.wait("a", now: start) == .zero)
        left.take("a", 200)
        // A hundred too many, and five come back each second.
        let wait = left.wait("a", now: start + .seconds(1))
        #expect(wait > .seconds(17) && wait <= .seconds(20), "\(wait)")
        #expect(left.wait("a", now: start + .seconds(30)) == .zero)
    }

    // MARK: What each database sends

    @Test func bytesOfMongoAreRead() throws {
        // {a: 1.5, s: "é", n: null, l: [1], t: Date(5), i: 7, b: true, big: 2^40}
        var bytes: [UInt8] = [0, 0, 0, 0]
        func put(_ type: UInt8, _ name: String, _ value: [UInt8]) { bytes += [type] + Array(name.utf8) + [0] + value }
        func little(_ value: some FixedWidthInteger) -> [UInt8] { withUnsafeBytes(of: value.littleEndian) { Array($0) } }
        put(1, "a", little(1.5.bitPattern)); put(2, "s", little(Int32(3)) + Array("é".utf8) + [0]); put(10, "n", [])
        put(4, "l", little(Int32(12)) + [0x10, 0x30, 0] + little(Int32(1)) + [0]); put(9, "t", little(Int64(5))); put(0x10, "i", little(Int32(7))); put(8, "b", [1]); put(0x12, "big", little(Int64(1) << 40))
        put(0x13, "price", little(UInt64(1250)) + little(UInt64(6174) << 49)); put(7, "ref", Array(0..<12))
        bytes.append(0)
        bytes.replaceSubrange(0..<4, with: little(Int32(bytes.count)))
        #expect(try BSONReader.document(bytes) == Self.document(["a": .double(1.5), "s": .text("é"), "n": .null, "l": .other, "t": .time(5), "i": .int(7), "b": .bool(true), "big": .int(1 << 40), "price": .double(12.5), "ref": .text("000102030405060708090a0b")]))
        for cut in stride(from: 1, to: bytes.count, by: 3) { #expect(throws: (any Error).self) { try BSONReader.document(Array(bytes.prefix(cut))) } }
        #expect(BSONReader.decimal(99, 6176 << 49 | 1 << 63) == -99 && BSONReader.decimal(0, 0x7800_0000_0000_0000) == nil)
    }

    @Test func itemsOfDynamoAreRead() {
        let item: [String: Any] = ["n": ["N": "499"], "d": ["N": "12.50"], "s": ["S": "x"], "b": ["BOOL": true], "z": ["NULL": true], "m": ["M": ["in": ["N": "1"]]], "l": ["L": []]]
        #expect(DynamoStore.fields(item) == Self.document(["b": .bool(true), "d": .double(12.5), "l": .other, "m": Self.document(["in": .int(1)]), "n": .int(499), "s": .text("x"), "z": .null]))
    }

    /// Checked against what AWS's own Python library makes of the same request.
    @Test(arguments: [("", "d60f9e92d03dee0ddb6fbc2eadb5d86f587d5f422da41bff8e07a8c32509f1a6"), ("?session_token=a/token+==", "502f2eccc3be106c4787c7dfff56449c38f9d128acedc888999aeb52bc5f09e0")])
    func requestsToAWSAreSigned(_ more: String, _ signature: String) throws {
        let address = try DataAddress("dynamodb://AKIDEXAMPLE:wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY@eu-west-1\(more)")
        let when = try Date("2026-12-27T09:30:15Z", strategy: .iso8601), headers = DynamoStore(address).signed(Data(#"{"Limit":5}"#.utf8), target: "DynamoDB_20120810.ListTables", at: when)
        #expect(headers["authorization"]?.hasSuffix("Signature=\(signature)") == true)
    }

    @Test func documentsOfElasticAreRead() {
        let hit: [String: Any] = ["_id": "7", "_source": ["user.name": "a", "user": ["age": 3], "@timestamp": "2026-12-01T00:00:00Z", "ok": true, "price": 1.5]]
        #expect(ElasticStore.document(hit) == Self.document(["@timestamp": .text("2026-12-01T00:00:00Z"), "_id": .text("7"), "ok": .bool(true), "price": .double(1.5), "user": Self.document(["age": .int(3), "name": .text("a")])]))
    }

    // MARK: Addresses

    @Test func addressesOfDocumentsAreRead() throws {
        let cluster = try DataAddress("mongodb+srv://ann:p%40ss@shop.abc.mongodb.net/?retryWrites=true&w=majority")
        #expect(cluster.kind == .mongodb && cluster.user == "ann" && cluster.password == "p@ss" && cluster.encryption == .verified && cluster.loginDatabase == "admin" && cluster.database.isEmpty && "\(cluster)" == "MongoDB on shop.abc.mongodb.net")
        let several = try DataAddress("mongodb://ann:x@one.example.com:27018,two.example.com/shop")
        #expect(several.hosts == ["one.example.com:27018", "two.example.com:27017"] && several.encryption == .verified && several.loginDatabase == "shop" && !"\(several)".contains("x@"))
        #expect(try DataAddress("mongodb://localhost/shop").encryption == .off)
        #expect(throws: DataRefusal.self) { try DataAddress("mongodb://h.example.com/shop?tlsInsecure=true") }
        #expect(throws: DataRefusal.self) { try DataAddress("mongodb://ann:x@one.example.com/shop?tls=false") }
        #expect(throws: DataRefusal.self) { try DataAddress("mongodb:///shop") }

        let dynamo = try DataAddress("dynamodb://AKID:se/cr+et@ap-south-1")
        #expect(dynamo.password == "se/cr+et" && dynamo.host == "dynamodb.ap-south-1.amazonaws.com" && dynamo.port == 443 && dynamo.encryption == .verified && !"\(dynamo)".contains("cr+et"))
        #expect(try DataAddress("dynamodb://a:b@localhost:8000").encryption == .off)
        // Signed requests go to AWS or to this Mac, nowhere else.
        for bad in ["dynamodb://a:b@evil.example.com", "dynamodb://a:b@eu-west-1.evil.com", "dynamodb://a@eu-west-1", "dynamodb://eu-west-1", "dynamodb://a:b@eu-west-1:9000"] { #expect(throws: DataRefusal.self) { try DataAddress(bad) } }

        let elastic = try DataAddress("elasticsearch://elastic:x@127.0.0.1:9200?sslmode=require")
        #expect(elastic.kind == .elasticsearch && elastic.encryption == .unverified && elastic.port == 9200)
        #expect(try DataAddress("opensearch://search.example.com:443").encryption == .verified && DataAddress("elasticsearch://localhost").encryption == .off)
    }
}
