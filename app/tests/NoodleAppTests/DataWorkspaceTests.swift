import AppKit
import Foundation
import NoodleCore
import NoodleData
import Testing
@testable import NoodleApp

@MainActor @Suite struct DataWorkspaceTests {
    private actor Log { var sql: [String] = []; func ran(_ text: String) { sql.append(text) } }

    /// 450 payments, 200 at a time.
    private static let rows: AskData.Rows = { sql, _ in
        if sql.hasPrefix("select count(*)") { return [[.int(sql.contains("failed") ? 7 : 450)]] }
        if sql.contains("limit 1 ") { return [[.int(42), .string("IN"), .string("ios"), .bool(false), .string("2026-10-02 09:14:00")]] }
        let offset = sql.split(separator: " offset ").last.flatMap { Int($0) } ?? 0, end = sql.contains("failed") ? 7 : 450
        return (offset..<max(offset, min(end, offset + 200))).map { [.int(Int64($0)), .int(42), .int(999), .string("succeeded"), .string("2026-12-19 10:00:00")] }
    }

    @Test func demoQueryShowsHighestRevenueFirst() throws {
        let console = try #require(DataDemo.workspace(.query).workspace.current?.console)
        let result = try #require(console.output)
        #expect(console.text.contains("order by revenue desc"))
        #expect(result.columns.last == "revenue")
        let amounts = result.rows.compactMap { $0.last?.double }
        #expect(amounts.count == result.rows.count && amounts.count > 1)
        #expect(amounts == amounts.sorted(by: >))
    }

    @Test func aChatClearedWhileClaudeAnswersTakesTheNextQuestion() async {
        let chat = DataChat()
        let data = AskData(schema: DataDemo.schema, clock: DataDemo.clock, model: DataModel { _, _ in try await Task.sleep(for: .seconds(30)); return "{}" }, rows: { _, _ in [] })
        chat.text = "How many people?"
        chat.ask(data)
        #expect(chat.isAsking)
        chat.clear()
        #expect(!chat.isAsking && chat.turns.isEmpty)
        chat.text = "And now?"
        chat.ask(data)
        #expect(chat.turns.count == 1)
        chat.clear()
    }

    private func workspace(_ log: Log, reply: String = "{}") async -> DataWorkspace {
        let made = DataWorkspace()
        made.use(DataDemo.schema, clock: { DataDemo.clock }, model: DataModel { _, _ in reply }, rows: { sql, zone in await log.ran(sql); return try await Self.rows(sql, zone) })
        return made
    }

    @Test func aTableOpensOnceAndClosingGoesToTheNextTab() async {
        let workspace = await workspace(Log())
        workspace.openFirst()
        #expect(workspace.current?.title == "users")
        workspace.open("payments")
        workspace.newQuery("select * from habits")
        #expect(workspace.tabs.map(\.title) == ["users", "payments", "Query: habits"])
        workspace.open("users")
        #expect(workspace.tabs.count == 3 && workspace.current?.title == "users")
        workspace.close(workspace.tabs[0].id)
        #expect(workspace.current?.title == "payments")
        workspace.forget()
        #expect(workspace.tabs.isEmpty && workspace.current == nil)
    }

    @Test func moreRowsArriveAtTheEndAndSortingStartsOver() async throws {
        let log = Log(), workspace = await workspace(log)
        workspace.open("payments")
        let browser = try #require(workspace.current?.browser)
        await browser.settle()
        #expect(browser.rows.count == 200 && browser.hasMore)
        browser.readMore(); await browser.settle()
        browser.readMore(); await browser.settle()
        #expect(browser.rows.count == 450 && !browser.hasMore && browser.rows.last?.first == .int(449))
        browser.sort("amount_cents", ascending: true); await browser.settle()
        #expect(browser.rows.count == 200)
        #expect(await log.sql.last { $0.contains("order by") }?.contains("amount_cents") == true)
    }

    @Test func aKnownWordFiltersWithoutClaudeAndOtherWordsNeedAKey() async throws {
        let workspace = await workspace(Log(), reply: #"{"where": [{"field": "payments.amount_cents", "op": "more_than", "values": [5000]}], "sort": null}"#)
        workspace.open("payments")
        let browser = try #require(workspace.current?.browser)
        browser.words = "failed"
        #expect(browser.find(hasKey: false))
        await browser.settle()
        #expect(browser.browse?.conditions.map(\.summary) == ["status is failed"] && browser.total == 7 && browser.words.isEmpty)
        browser.words = "over 50 dollars"
        #expect(!browser.find(hasKey: false) && browser.words == "over 50 dollars")
        #expect(browser.find(hasKey: true))
        await browser.settle()
        #expect(browser.browse?.conditions.map(\.summary) == ["amount cents > 5000"])
    }

    @Test func aRowShowsWhatBelongsToItAndLeadsThere() async throws {
        let workspace = await workspace(Log())
        workspace.open("payments")
        let browser = try #require(workspace.current?.browser)
        await browser.settle()
        browser.select(3); await browser.settle()
        let person = try #require(browser.links.first)
        #expect(person.table == "users" && person.isParent && person.row?[1] == .string("IN"))
        browser.follow(person); await browser.settle()
        #expect(browser.table == "users" && browser.browse?.conditions.count == 1 && browser.selected == nil)
        browser.back(); await browser.settle()
        #expect(browser.table == "payments" && browser.before.isEmpty)
    }

    @Test func aStoppedQueryLeavesTheLastAnswer() async throws {
        let console = DataConsole(text: "select 1", number: 1)
        console.run { _ in .init(columns: ["one"], rows: [[.int(1)]], seconds: 0.01) }
        while console.isRunning { await Task.yield() }
        #expect(console.output?.rows == [[.int(1)]])
        #expect(!console.showsPreviousResult)
        console.run { _ in try await Task.sleep(for: .seconds(60)); return .init(columns: [], rows: [], seconds: 60) }
        #expect(console.showsPreviousResult)
        console.stop()
        #expect(!console.isRunning && console.output?.columns == ["one"] && console.problem == nil)
        #expect(console.showsPreviousResult)
        console.run { _ in throw DataRefusal("no such column: x") }
        while console.isRunning { await Task.yield() }
        #expect(console.problem == "no such column: x")
        console.problem = nil
        #expect(console.showsPreviousResult && console.output?.rows == [[.int(1)]])
    }

    @Test func onlyAnUneditedGeneratedQueryShowsThePlansColumnTitles() async throws {
        let workspace = DataWorkspace()
        let titles = ["Product", "Total revenue"]
        workspace.newQuery("select product as c0, revenue as c1 from sales", generatedTitles: titles)
        let console = try #require(workspace.current?.console)
        let result = DataConsole.Output(columns: ["c0", "c1"], rows: [[.string("Lamp"), .int(50)]], seconds: 0)
        console.run { _ in result }
        while console.isRunning { await Task.yield() }
        #expect(console.columnTitles == titles)
        #expect(console.output?.columns == ["c0", "c1"])
        console.text = "select revenue as c0, product as c1 from sales"
        console.run { _ in result }
        while console.isRunning { await Task.yield() }
        #expect(console.columnTitles == ["c0", "c1"])
        console.clearResult()
        #expect(console.columnTitles.isEmpty)
    }

    @Test func queryRowsKeepTheTitleOfTheSQLThatRan() async {
        let console = DataConsole(text: "select id from users", number: 1, output: .init(columns: ["id"], rows: [[.int(1)]], seconds: 0))
        #expect(console.resultTitle == "Query: users" && !console.showsPreviousResult)

        console.text = "select id from payments"
        #expect(console.title == "Query: payments" && console.resultTitle == "Query: users")
        #expect(console.showsPreviousResult && console.output?.rows == [[.int(1)]])

        console.run { _ in .init(columns: ["id"], rows: [[.int(2)]], seconds: 0) }
        console.text = "select id from habits"
        while console.isRunning { await Task.yield() }
        #expect(console.title == "Query: habits" && console.resultTitle == "Query: payments")
        #expect(console.showsPreviousResult && console.output?.rows == [[.int(2)]])

        console.run { _ in .init(columns: ["id"], rows: [[.int(3)]], seconds: 0) }
        while console.isRunning { await Task.yield() }
        #expect(console.resultTitle == "Query: habits" && console.output?.rows == [[.int(3)]])
        #expect(!console.showsPreviousResult)

        let workspace = DataWorkspace()
        workspace.add(.query(console))
        console.text = "select id from users"
        #expect(console.showsPreviousResult)
        workspace.forget(keepingDrafts: true)
        #expect(workspace.current?.title == "Query: users")
        #expect(console.output == nil && console.resultTitle == nil && !console.showsPreviousResult)
    }

    @Test func theGridUpdatesItsAccessibleNameWhenTheResultNameChanges() {
        func grid(_ name: String, round: Int) -> RowGrid {
            RowGrid(name: name, columns: [], count: 0, round: round, cell: { _, _ in .init(text: "") }, tone: WorkspaceStyle.databases)
        }
        let table = NSTableView()
        let first = grid("Query: users", round: 1)
        let coordinator = first.makeCoordinator()
        coordinator.update(first, table)
        #expect(table.accessibilityLabel() == "Query: users")
        coordinator.update(grid("Query: payments", round: 2), table)
        #expect(table.accessibilityLabel() == "Query: payments")
    }

    @Test func identifiersAlignWithNamesAndAmountsWithNumbers() {
        let id = DataSchema.Column(name: "id", type: "integer", kind: .number)
        let amount = DataSchema.Column(name: "amount", type: "numeric", kind: .number)
        #expect(!RowGrid.Column(id, key: "id", links: []).isNumber)
        #expect(!RowGrid.Column(id, key: nil, links: ["id"]).isNumber)
        #expect(RowGrid.Column(amount, key: "id", links: []).isNumber)
    }

    @Test func aNumberKeepsEveryDigit() {
        let number = DataSchema.Column(name: "n", type: "numeric", kind: .number), text = DataSchema.Column(name: "t", type: "text", kind: .text)
        #expect(RowGrid.Cell(.double(6214.48), number).text == "6214.48" && RowGrid.Cell(.double(12), number).text == "12")
        #expect(RowGrid.Cell(.int(9_007_199_254_740_993), number).text == "9007199254740993")
        #expect(RowGrid.Cell(.null, number).look == .empty && RowGrid.Cell(.string(""), text).text.isEmpty)
    }
}
