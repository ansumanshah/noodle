import Foundation
import NoodleCore
import Testing
@testable import NoodleData

private let server = ProcessInfo.processInfo.environment["NOODLE_DATA_REDIS"]

/// A real Redis with every kind of thing in database 1 (`bench/ask-your-data/redis-kinds.sh`). Off unless `NOODLE_DATA_REDIS` names it, without a database.
@Suite(.enabled(if: server != nil)) struct RedisLiveTests {
    private func reader(_ database: Int = 1) throws -> any DataReader { try DataAddress("\(server ?? "")/\(database)").reader() }

    @Test func everyKindIsATable() async throws {
        let reader = try reader(), schema = try await reader.schema()
        let rows = Dictionary(uniqueKeysWithValues: schema.tables.map { ($0.relation, $0.rows) })
        #expect(rows == ["leaderboard": 3, "queue": 2, "feature_flags": 2, "online": 2, "signups": 2, "session": 2, "keys": 2, "cart": 4])
        for table in schema.tables {
            let shown = try await reader.run(DataBrowse(table: table.name).sql(schema, DataClock(today: Shop.clock.today, zone: "UTC"), offset: 0, limit: 50), limit: 50, zone: "UTC")
            #expect(shown.rows.count == table.rows, "\(table.relation)")
        }
        #expect(try await reader.rows("select member, score from leaderboard order by score desc") == [[.string("ann"), .double(120)], [.string("bob"), .double(95.5)], [.string("carol"), .double(40)]])
        #expect(try await reader.rows("select kind from queue order by position") == [[.string("welcome")], [.string("receipt")]])
        #expect(try await reader.rows("select plan, expires_in > 0 from session order by user_id") == [[.string("pro"), .int(1)], [.string("free"), .null]])
        #expect(try await reader.rows("select sum(items), min(bytes) > 0 from cart") == [[.int(8), .int(1)]])
        #expect(try await reader.rows("select type, value from keys order by key desc") == [[.string("string"), .int(12345)], [.string("string"), .string("small and fast")]])
        #expect(schema.table("signups")?.time == "added_at")
        // What Claude is given: no people, no addresses, no products.
        #expect(!["ann", "carol", "example.test", "product-"].contains { schema.description.contains($0) }, "\(schema.description)")
        await reader.close()
    }

    @Test func aReaderMayDoAllOfItAndCannotWrite() async throws {
        var parts = try #require(URLComponents(string: server ?? ""))
        (parts.user, parts.password, parts.path) = ("noodle_reader", "choose-a-password", "/1")
        let address = try DataAddress(parts.string ?? ""), reader = address.reader()
        #expect(try await reader.schema().tables.count == 8)
        #expect(try await reader.rows("select min(bytes) > 0 from cart") == [[.int(1)]])
        #expect(try await reader.canWrite() != true)
        #expect(try await self.reader().canWrite() == true)
        await #expect(throws: DataRefusal("Noodle only reads.")) { try await RedisStore(address).ask([["DEL", "visits"]]) }
        await reader.close()
    }

    @Test func anEmptyDatabaseAndNoPasswordAreSaidPlainly() async throws {
        await #expect(throws: DataRefusal("Database 5 of this server has no keys.")) { try await reader(5).schema() }
        var parts = try #require(URLComponents(string: server ?? ""))
        (parts.user, parts.password) = (nil, nil)
        await #expect(throws: DataRefusal("This server needs a password. Write it as redis://:password@host.")) { try await DataAddress(parts.string ?? "").reader().schema() }
    }
}
