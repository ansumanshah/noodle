import Foundation
import Synchronization
import Testing
@testable import NoodleData

@Suite struct ReadOnlyQueryTests {
    @Test func clickHouseNeverDropsReadOnlyOrRepeatsRefusedSQL() async throws {
        let calls = Mutex(0)
        let reader = ClickHouseReader(try DataAddress("clickhouse://localhost/shop")) { request in
            calls.withLock { $0 += 1 }
            let query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
            #expect(query?.filter { $0.name == "readonly" }.map(\.value) == ["1"])
            return (400, Data("Code: 164. Cannot modify 'readonly'".utf8))
        }
        for sql in ["create table probe (n Int32) engine = Memory", "select 1"] {
            await #expect(throws: DataRefusal.self) { try await reader.run(sql, limit: 1, zone: "UTC") }
        }
        #expect(calls.withLock { $0 } == 2)
    }

    @Test func sqlServerRefusesChangesBeforeConnecting() async throws {
        let reader = SQLServerReader(try DataAddress("sqlserver://reader@localhost:1/shop"))
        for sql in ["create table probe (n int)", "select 1 into probe", "insert into probe values (1)"] {
            let error = await #expect(throws: DataRefusal.self) { try await reader.run(sql, limit: 1, zone: "UTC") }
            #expect(error?.message.contains("only reads") == true)
        }
    }

    @Test func copiesOfDocumentsRefuseChangesAndKeepTheirRows() async throws {
        let reader = SQLiteReader(memoryFor: try DataAddress("redis://localhost"))
        try await reader.change("create table probe (n int); insert into probe values (1)")
        for sql in ["delete from probe", "insert into probe values (2)", "update probe set n = 3", "drop table probe"] {
            await #expect(throws: DataRefusal.self) { try await reader.run(sql, limit: 1, zone: "UTC") }
            let answer = try await reader.run("select n from probe", limit: 2, zone: "UTC")
            #expect(answer.rows == [[.int(1)]])
        }
    }
}
