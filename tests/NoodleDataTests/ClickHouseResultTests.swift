import Foundation
import Testing
@testable import NoodleData

@Suite struct ClickHouseResultTests {
    private func reader(_ body: String) throws -> ClickHouseReader {
        ClickHouseReader(try DataAddress("clickhouse://localhost/shop")) { _ in (200, Data(body.utf8)) }
    }

    @Test(arguments: [
        #"{"meta":[{"name":"day"},{"name":"sales"}],"data":[["Monday",3],["Tuesday"]]}"#,
        #"{"meta":[{"name":"day"}],"data":[["Monday",3]]}"#,
        #"{"meta":[{"name":"day"}],"data":[null]}"#,
        #"{"data":[["Monday"]]}"#,
        #"{"meta":[{}],"data":[["Monday"]]}"#
    ])
    func malformedRowsNeverReachAChartOrExport(_ body: String) async throws {
        let reader = try reader(body)
        await #expect(throws: DataRefusal.self) { try await reader.run("select 1", limit: 10, zone: "UTC") }
    }

    @Test func aGroupedQuestionNeedsBothTheGroupAndTheValue() async throws {
        let reader = try reader(#"{"meta":[{"name":"c0"}],"data":[["US"]]}"#)
        var schema = Shop.schema
        schema.engine = .clickhouse
        let ask = AskData(schema: schema, clock: Shop.clock, model: DataModel { _, _ in "" }, reader: reader)
        var plan = try Shop.plan(#"{"kind":"numbers","title":"Signups","measures":[{"name":"Signups","source":"users","count":"rows"}]}"#)
        plan.by = [.field("users.country")]
        await #expect(throws: DataRefusal.self) { try await ask.run(plan) }
    }

    @Test func unexpectedSchemaColumnsAreRefused() async throws {
        let reader = try reader(#"{"meta":[{"name":"c0"},{"name":"c1"},{"name":"c2"},{"name":"c3"}],"data":[["shop","orders",10,"unexpected"]]}"#)
        await #expect(throws: DataRefusal.self) { try await reader.schema() }
    }

    @Test func malformedSamplesDoNotBecomeSuggestedValues() async throws {
        let reader = try reader(#"{"meta":[{"name":"c0"},{"name":"c1"},{"name":"c2"}],"data":[["example",15,42]]}"#)
        let status = Shop.column("status", "text", .text)
        let table = DataSchema.Table(schema: "public", relation: "orders", columns: [status], rows: 300_000)
        let schema = await reader.finish([table], .clickhouse, leftOut: 0)
        #expect(schema.column("orders.status")?.values == nil)
    }

    @Test func nullCellsAndEmptyResultsRemainValid() async throws {
        let values = try reader(#"{"meta":[{"name":"day"},{"name":"sales"}],"data":[["Monday",null],["Tuesday",1]]}"#)
        let result = try await values.run("select 1", limit: 1, zone: "UTC")
        #expect(result.columns == ["day", "sales"])
        #expect(result.rows == [[.string("Monday"), .null]])
        let empty = try reader(#"{"meta":[{"name":"day"}],"data":[]}"#)
        let table = try await empty.run("select 1", limit: 10, zone: "UTC")
        #expect(table.columns == ["day"] && table.rows.isEmpty)
    }
}
