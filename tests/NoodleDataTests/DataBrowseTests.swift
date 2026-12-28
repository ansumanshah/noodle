import Foundation
import NoodleCore
import Testing
@testable import NoodleData

private let live = ProcessInfo.processInfo.environment
private let everyone = [live["NOODLE_DATA_URL"] ?? ""].filter { !$0.isEmpty } + (live["NOODLE_DATA_OTHERS"] ?? "").split(separator: " ").map(String.init)

/// Looking through a table: which rows, in which order, and which words need no one's help.
@Suite struct DataBrowseTests {
    @Test func theNewestRowsComeFirstAndEqualOnesKeepTheirPlace() throws {
        let sql = try DataBrowse(table: "payments").sql(Shop.schema, Shop.clock, offset: 200)
        #expect(sql.contains(#"order by a."created_at" desc, a."id" desc limit 200 offset 200"#))
        let sorted = try DataBrowse(table: "payments", order: .init(column: "id", ascending: true)).sql(Shop.schema, Shop.clock)
        #expect(sorted.contains(#"order by a."id" asc limit 200 offset 0"#))
    }

    @Test func conditionsCanUseTheRowATableLinksTo() throws {
        let browse = DataBrowse(table: "payments", conditions: [.field("payments.status", .is, [.text("failed")]), .field("users.country", .is, [.text("IN")])])
        let sql = try browse.sql(Shop.schema, Shop.clock), count = try browse.countSQL(Shop.schema, Shop.clock)
        #expect(sql.contains("left join") && sql.contains("'failed'") && sql.contains("'IN'"))
        #expect(count.hasPrefix("select count(*) c0") && count.contains("'IN'") && !count.contains("order by"))
        #expect(throws: DataRefusal.self) { try DataBrowse(table: "payments", conditions: [.field("payments.nothing", .is, [.text("x")])]).sql(Shop.schema, Shop.clock) }
    }

    @Test func wordsATableKnowsNeedNoClaude() throws {
        let payments = try #require(Shop.schema.table("payments"))
        #expect(DataBrowse.known("Failed usd", in: payments) == [.field("payments.status", .is, [.text("failed")]), .field("payments.currency", .is, [.text("USD")])])
        #expect(DataBrowse.known("42", in: payments) == [.field("payments.id", .is, [.text("42")])])
        #expect(DataBrowse.known("failed last week", in: payments) == nil && DataBrowse.known(" ", in: payments) == nil)
    }

    private actor Replies {
        var left: [String], asked: [[DataMessage]] = []
        init(_ left: [String]) { self.left = left }
        func next(_ messages: [DataMessage]) -> String { asked.append(messages); return left.isEmpty ? "" : left.removeFirst() }
    }
    private func ask(_ replies: Replies) async throws -> DataBrowse {
        try await DataBrowse.ask("big ones", table: "payments", schema: Shop.schema, clock: Shop.clock, model: DataModel { _, messages in await replies.next(messages) })
    }

    @Test func claudeGetsOneChanceToCorrectAChoice() async throws {
        let good = #"{"where": [{"field": "payments.amount_cents", "op": "more_than", "values": [5000]}], "sort": {"field": "payments.amount_cents", "order": "highest"}}"#
        let replies = Replies([#"{"where": [{"field": "payments.size", "op": "is", "values": [1]}], "sort": null}"#, good]), found = try await ask(replies)
        #expect(found.order == .init(column: "amount_cents", ascending: false) && found.conditions.count == 1)
        #expect(await replies.asked.count == 2)
        let cannot = Replies([#"{"cannot": "Nothing says who is happy."}"#])
        await #expect(throws: DataCannot.self) { try await ask(cannot) }
        #expect(await cannot.asked.count == 1)
    }

    // MARK: Real databases

    /// Every table of every database named, two pages of it, without a row twice.
    @Test(.enabled(if: !everyone.isEmpty), arguments: everyone) func everyTableCanBeLookedThrough(_ url: String) async throws {
        let reader = try DataAddress(url).reader(), schema = try await reader.schema()
        for table in schema.tables {
            let browse = DataBrowse(table: table.name)
            let first = try await reader.rows(browse.sql(schema, Shop.clock), limit: 200, seconds: 20, zone: "UTC")
            let second = try await reader.rows(browse.sql(schema, Shop.clock, offset: 200), limit: 200, seconds: 20, zone: "UTC")
            #expect(first.count == 200 && first.allSatisfy { $0.count == table.columns.count }, "\(table.name)")
            if let key = table.columns.firstIndex(where: { $0.name == table.key }) { #expect(Set((first + second).map { "\($0[key])" }).count == first.count + second.count, "\(table.name)") }
            for column in table.columns { for up in [true, false] {
                let sorted = DataBrowse(table: table.name, order: .init(column: column.name, ascending: up))
                #expect(try await reader.rows(sorted.sql(schema, Shop.clock, limit: 5), limit: 5, seconds: 20, zone: "UTC").count == 5, "\(table.name).\(column.name)")
            } }
        }
        let failed = DataBrowse(table: "payments", conditions: try #require(schema.table("payments").flatMap { DataBrowse.known("failed", in: $0) }))
        let count = try await reader.rows(failed.countSQL(schema, Shop.clock), limit: 1, seconds: 20, zone: "UTC").first?.first?.int
        #expect(try #require(count) > 0)
        await reader.close()
    }

    @Test(.enabled(if: !everyone.isEmpty), arguments: everyone) func aQueryComesBackWithItsColumnNames(_ url: String) async throws {
        let address = try DataAddress(url), reader = address.reader()
        _ = try await reader.schema()
        let found = try await reader.run("select country, count(*) as people, 7 as people2 from users group by country order by country -- by hand\n;\n", limit: 3, zone: "UTC")
        #expect(found.columns == ["country", "people", "people2"] && found.rows.count == 3 && found.rows.allSatisfy { $0.count == 3 && $0[2].int == 7 })
        let twice = try await reader.run("select u.id, p.id from users u join payments p on p.user_id = u.id", limit: 2, zone: "UTC")
        #expect(twice.columns.count == 2 && twice.rows.count == 2 && twice.rows.allSatisfy { $0.count == 2 })
        #expect(try await reader.run("select id from users where 1 = 0", limit: 2, zone: "UTC").rows.isEmpty)
        for text in ["delete from users", "drop table users", "update users set country = 'XX'", "select 1; delete from users"] {
            _ = try? await reader.run(text, limit: 2, zone: "UTC")
        }
        #expect(try await reader.run("select count(*) from users where country <> 'XX' or country is null", limit: 1, zone: "UTC").rows.first?.first?.int == 6000)
        await #expect(throws: (any Error).self) { try await reader.run("select nothing_here from users", limit: 2, zone: "UTC") }
        await reader.close()
    }
}
