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

    @Test func longNumbersKeepEveryDigit() async throws {
        let reader = try reader(#"{"meta":[{"name":"id"},{"name":"said"}],"data":[[18446744073709551615,"a \"18446744073709551615, b"],[-170141183460469231731687303715884105728,null],[12345678901234567.89,1.5],[9223372036854775807,1e20],[0.12345678901234567,[18446744073709551615]]]}"#)
        let rows = try await reader.run("select 1", limit: 10, zone: "UTC").rows
        #expect(rows == [
            [.string("18446744073709551615"), .string("a \"18446744073709551615, b")], [.string("-170141183460469231731687303715884105728"), .null],
            [.string("12345678901234567.89"), .double(1.5)], [.int(.max), .double(1e20)], [.double(0.12345678901234567), .array([.string("18446744073709551615")])],
        ])
    }

    @Test func exactNumbersAreWrittenAndMeasured() {
        #expect(ExactNumber.value("-42") == .int(-42) && ExactNumber.value("3.50") == .double(3.5) && ExactNumber.value("18446744073709551615") == .string("18446744073709551615"))
        #expect(TDSType.number(UInt128(UInt64.max), isNegative: true, scale: 0) == .string("-18446744073709551615"))
        #expect(ExactNumber.measured(.string("18446744073709551615")) == .double(18446744073709551615) && ExactNumber.measured(.string("42")) == .string("42"))
    }

    @Test func aLongTotalStillDrawsAsANumber() async throws {
        let reader = try reader(#"{"meta":[{"name":"c0"}],"data":[[18446744073709551615]]}"#)
        var schema = Shop.schema
        schema.engine = .clickhouse
        let ask = AskData(schema: schema, clock: Shop.clock, model: DataModel { _, _ in "" }, reader: reader)
        let plan = try Shop.plan(#"{"kind":"numbers","title":"Signups","measures":[{"name":"Signups","source":"users","count":"rows"}]}"#)
        #expect(try await ask.run(plan).rows == [[.double(18446744073709551615)]])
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
