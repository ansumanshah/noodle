import Foundation
@testable import NoodleCore
import NoodleData
import SQLite3
import Testing
@testable import NoodleApp

@MainActor @Suite struct DataLocalChatTests {
    private func connected(_ log: DataTests.Log) async throws -> DataStore {
        let store = DataStore(secrets: .memory(), outside: .init(connect: { _ in
            (await DataDemo.schema, false, { sql, _ in await log.rows(sql) })
        }, model: DataModel { _, _ in
            Issue.record("An on-device question reached the cloud model")
            throw CancellationError()
        }, localPlan: { calculation, _ in
            try calculation.plan(measure: "count rows", group: "country")
        }))
        try await store.connect(DataTests.text, key: "")
        await store.settle()
        store.workspace.open("users")
        await store.workspace.current?.browser?.settle()
        store.chat.onDevice = true
        store.chat.text = "How many users are in each country?"
        return store
    }

    @Test func onDeviceQuestionsWaitForReviewAndWorkWithCloudOff() async throws {
        let log = DataTests.Log(), store = try await connected(log)
        let reads = await log.sql
        var policy = CompanySettings()
        policy.isCloudAIOff = true
        try await CompanySettings.$testing.withValue(policy) {
            store.askInChat()
            await store.chat.settle()
            let turn = try #require(store.chat.turns.first)
            #expect(!store.asksForKey && !store.hasKey)
            #expect(turn.steps.map(\.phase) == [.planning])
            #expect(turn.proposal?.by == [.field("users.country")])
            #expect(turn.answer == nil)
            #expect(await log.sql == reads)
            ViewText(DataChatView(store: store), "Local plan").expect(shows: ["All rows in users", "Run"], hides: ["Anthropic", "Preview what’s sent"])
            store.runInChat(turn.id)
            store.runInChat(turn.id)
            await store.chat.settle()
            let result = try #require(store.chat.turns.first)
            #expect(result.proposal == nil && result.problem == nil)
            #expect(result.steps.map(\.phase) == [.planning, .reading])
            #expect(result.steps.allSatisfy { ($0.elapsed ?? .seconds(-1)) >= .zero })
            let answer = try #require(result.answer)
            #expect(await log.sql == reads + [answer.query.sql])
            ViewText(DataChatView(store: store), "Local answer").expect(shows: ["Open as Query", "Read"], hides: ["Preview what’s sent"])
        }
    }

    @Test func changingTablesOrRevokingTheHostPreventsARead() async throws {
        let log = DataTests.Log(), store = try await connected(log)
        store.askInChat()
        await store.chat.settle()
        let turn = try #require(store.chat.turns.last)
        store.workspace.open("payments")
        await store.workspace.current?.browser?.settle()
        let reads = await log.sql
        store.runInChat(turn.id)
        await store.chat.settle()
        #expect(await log.sql == reads)
        store.workspace.open("users")
        var policy = CompanySettings()
        policy.allowedDatabases = []
        await CompanySettings.$testing.withValue(policy) {
            store.runInChat(turn.id)
            await store.chat.settle()
            #expect(store.chat.turns.isEmpty && store.visibleSchema == nil)
        }
        #expect(await log.sql == reads)
    }

    @Test func onlyAvailableMeasuresAndGroupsBecomeSQL() throws {
        let calculation = LocalCalculation(try #require(DataDemo.schema.table("payments")))
        let plan = try calculation.plan(measure: "total amount_cents", group: "status")
        #expect(plan.measures.first?.field == "payments.amount_cents")
        #expect(plan.measures.first?.name == "Total amount")
        #expect(plan.by == [.field("payments.status")])
        #expect(throws: DataRefusal.self) { try calculation.plan(measure: "unsupported", group: "no grouping") }
        #expect(throws: DataRefusal.self) { try calculation.plan(measure: "total user_id", group: "no grouping") }
        #expect(throws: DataRefusal.self) { try calculation.plan(measure: "count rows", group: "users.country") }
        #expect(throws: DataRefusal.self) { try calculation.plan(measure: "count rows", group: "status; delete from payments") }
        #expect(throws: DataRefusal.self) { try calculation.plan(measure: "total amount_cents", group: "amount_cents") }
    }

    @Test func aLocalQuestionNeverFallsBackWhenThereIsNoTable() async throws {
        let log = DataTests.Log(), store = try await connected(log)
        store.workspace.newQuery()
        let reads = await log.sql
        store.askInChat()
        await store.chat.settle()
        #expect(store.chat.turns.isEmpty && !store.asksForKey && !store.chat.draft.isEmpty)
        #expect(await log.sql == reads)
    }

    @Test func generatedQueriesKeepTheTableNameAndTheLocalDestination() async throws {
        let store = try await connected(DataTests.Log())
        store.workspace.newQuery(#"select a0."product" from "main"."sales" a0"#)
        let console = try #require(store.workspace.current?.console)
        #expect(console.title == "Query: main.sales")
        ViewText(DataQueryView(store: store, console: console), "Local query").expect(shows: ["Open Chat"], hides: ["Ask Claude"])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NOODLE_TEST_APPLE_INTELLIGENCE"] == "1"))
    func appleIntelligencePlansAndSQLiteCounts() async throws {
        let file = Fixture.home.appendingPathComponent("\(UUID()).sqlite")
        defer { try? FileManager.default.removeItem(at: file) }
        var database: OpaquePointer?
        try #require(sqlite3_open(file.path, &database) == SQLITE_OK)
        let sql = """
        CREATE TABLE sales(id INTEGER PRIMARY KEY, product TEXT, channel TEXT, revenue_usd INTEGER);
        INSERT INTO sales VALUES (1, 'Lamp', 'Store', 30), (2, 'Stand', 'Online', 60), (3, 'Lamp', 'Store', 50);
        """
        let created = sqlite3_exec(database, sql, nil, nil, nil)
        sqlite3_close(database)
        try #require(created == SQLITE_OK)
        let original = try Data(contentsOf: file)
        var outside = DataStore.Outside.live
        outside.model = DataModel { _, _ in Issue.record("Unexpected cloud call"); throw CancellationError() }
        let store = DataStore(id: UUID(), secrets: .memory(), outside: outside)
        try await store.connect(file.path, key: "")
        defer { store.disconnect() }
        await store.settle()
        store.workspace.open("sales")
        await store.workspace.current?.browser?.settle()
        #expect(store.startingQuestions == ["What’s the total revenue (USD) by product?"])
        ViewText(DataChatView(store: store), "Chat with no suggested questions").expect(shows: ["How many rows are in sales?"])
        store.chat.onDevice = true
        store.chat.text = "How much revenue did each product bring in?"
        store.askInChat()
        await store.chat.settle()
        let turn = try #require(store.chat.turns.last)
        let plan = try #require(turn.proposal)
        #expect(plan.measures.first?.count == .sum && plan.measures.first?.field == "sales.revenue_usd")
        #expect(plan.measures.first?.name == "Total revenue (USD)")
        #expect(plan.by == [.field("sales.product")])
        store.runInChat(turn.id)
        await store.chat.settle()
        let answer = try #require(store.chat.turns.last?.answer)
        #expect(answer.rows == [[.string("Lamp"), .int(80)], [.string("Stand"), .int(60)]])
        let next = try #require(store.chatQuestion)
        #expect(next == "What’s the total revenue (USD) by channel?")
        ViewText(DataChatView(store: store), "Next local question").expect(shows: ["Ask next", next])
        store.fillChat(next)
        #expect(store.chat.text == next && store.chat.turns.count == 1 && !store.chat.isAsking)
        store.askInChat()
        await store.chat.settle()
        let followUp = try #require(store.chat.turns.last)
        #expect(followUp.proposal?.by == [.field("sales.channel")])
        #expect(followUp.proposal?.measures.first?.field == "sales.revenue_usd")
        #expect(followUp.proposal?.measures.first?.count == .sum && followUp.answer == nil)
        store.runInChat(followUp.id)
        await store.chat.settle()
        #expect(store.chat.turns.last?.answer?.rows == [[.string("Store"), .int(80)], [.string("Online"), .int(60)]])
        #expect(store.chatQuestion == "What’s the average revenue (USD)?")
        store.chat.text = "How much revenue did we make last week?"
        store.askInChat()
        await store.chat.settle()
        #expect(store.chat.turns.last?.proposal == nil && store.chat.turns.last?.problem != nil)
        #expect(try Data(contentsOf: file) == original)
    }
}
