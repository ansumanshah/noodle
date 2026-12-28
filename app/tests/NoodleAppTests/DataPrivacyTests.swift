import Foundation
@testable import NoodleCore
import NoodleData
import Testing
@testable import NoodleApp

@MainActor @Suite struct DataPrivacyTests {
    private var denied: CompanySettings { CompanySettings { $0 == .allowedDatabases ? [String]() : nil } }

    @Test func reopenedDatabaseDropsRestrictedResultsButKeepsTheLoginAndDraft() async throws {
        let saved = ToolServerSecrets.memory()
        let store = DataTests().store(DataTests.Log(), secrets: saved)
        try await store.connect(DataTests.text, key: "")
        await store.settle()
        let cached = try #require(DataDemo.overview.first)
        store.open(cached)
        store.chat.fill([.init(question: "Orders?", answer: cached)])
        store.workspace.open("users")
        let browser = try #require(store.workspace.current?.browser)
        await browser.settle()
        let console = DataConsole(text: "select 42", number: 1, output: .init(columns: ["count"], rows: [[.int(42)]], seconds: 0))
        store.workspace.add(.query(console))
        store.workspace.side = .chat
        try #require(store.answer != nil && !store.chat.turns.isEmpty && console.output != nil)
        await CompanySettings.$testing.withValue(denied) {
            await store.open()
            #expect(store.schema == nil && store.answer == nil && store.overview.isEmpty)
            #expect(store.chat.turns.isEmpty && store.workspace.side == nil)
            #expect(browser.schema == nil && browser.rows.isEmpty)
            #expect(console.output == nil)
            #expect(store.problem?.contains("company") == true)
            store.open(cached)
            #expect(store.answer == nil)
        }
        #expect(store.isSaved && !saved.load(store.id).isEmpty)
        await store.open()
        await store.settle()
        #expect(store.schema != nil)
        #expect(store.workspace.current?.console?.text == "select 42")
        #expect(store.workspace.current?.console?.output == nil)
        #expect(store.answer == nil && store.chat.turns.isEmpty)
    }

    @Test func copyAndSidebarCheckBeforeTheNextRefresh() async throws {
        let local = DataTests().store(DataTests.Log()), other = DataStore(id: UUID(), secrets: .memory(), outside: .init(
            connect: { _ in (await DataDemo.schema, false, { _, _ in [] }) }, model: DataModel { _, _ in "" }))
        try await local.connect(DataTests.text, key: "")
        try await other.connect("postgres://reader@other.example/shop", key: "")
        await local.settle()
        await other.settle()
        let answer = try #require(DataDemo.overview.first)
        local.open(answer)
        other.open(answer)
        let list = DataConnections(demo: [local, other])
        let limited = CompanySettings { $0 == .allowedDatabases ? ["localhost"] : nil }
        CompanySettings.$testing.withValue(limited) {
            #expect(local.canCopy(answer))
            #expect(other.visibleSchema == nil)
            ViewText(DataWorkspacePage(store: other), "Restricted workspace").expect(hides: ["New Query", "Chat", "users"])
            ViewText(DataPage(store: other), "Restricted answer").expect(hides: ["Copy Table", "Copy SQL"])
            #expect(!other.canCopy(answer))
            #expect(other.answer == nil && other.schema == nil)
            #expect(local.schema != nil && local.answer != nil)
        }
        await other.open()
        await other.settle()
        let table = SidebarDatabases.id("users", in: other)
        try #require(SidebarDatabases.rowIDs(list).contains(table))
        CompanySettings.$testing.withValue(limited) {
            #expect(!SidebarDatabases.rowIDs(list).contains(table))
            list.checkAccess()
            #expect(other.schema == nil && local.schema != nil)
        }
        var cloudOff = CompanySettings()
        cloudOff.isCloudAIOff = true
        CompanySettings.$testing.withValue(cloudOff) {
            list.checkAccess()
            #expect(local.canCopy(answer))
            #expect(local.schema != nil)
        }
    }

    @Test func aDeniedReplyDoesNotExposeDatabaseChoices() async throws {
        let store = DataTests().store(DataTests.Log())
        try await store.connect(DataTests.text, key: "")
        await store.settle()
        let address = try #require(store.address)
        let binding = DataContainerBinding(id: nil, address: address, containers: nil) { store.enforceAccess() }
        await CompanySettings.$testing.withValue(denied) {
            await #expect(throws: CompanyRefusal.database(address.description)) {
                try await binding.checked { throw DataPlaces(asked: "", names: ["private_catalog"]) }
            }
            #expect(store.schema == nil)
            #expect(store.problem?.contains("private_catalog") == false)
        }
    }

    @Test func revokingAccessDismissesTheKeyPromptAndClearsThePreviousResult() async throws {
        let store = DataTests().store(DataTests.Log())
        try await store.connect(DataTests.text, key: "")
        await store.settle()
        let console = DataConsole(text: "select 1", number: 1, output: .init(columns: ["n"], rows: [[.int(1)]], seconds: 0))
        store.workspace.add(.query(console))
        store.chat.text = "How many?"
        store.askInChat()
        try #require(store.asksForKey)
        CompanySettings.$testing.withValue(denied) {
            store.enforceAccess()
            #expect(!store.asksForKey && console.output == nil)
            #expect(store.chat.text.isEmpty && store.schema == nil)
        }
    }
}
