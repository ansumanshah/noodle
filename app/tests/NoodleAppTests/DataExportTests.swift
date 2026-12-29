import AppKit
@testable import NoodleCore
import NoodleData
import SQLite3
import SwiftUI
import Synchronization
import Testing
@testable import NoodleApp

@MainActor @Suite struct DataExportTests {
    @Test func resultActionsDescribeOnlyTheCurrentQuery() throws {
        let store = DataDemo.workspace(.query)
        let console = try #require(store.workspace.current?.console)
        func screen() -> ViewText { ViewText(DataQueryView(store: store, console: console), "SQL results") }

        screen().expect(shows: ["Copy Table", "Save CSV…"])
        console.selected = 1
        screen().expect(shows: ["Copy Row", "Save CSV…"], hides: ["Copy Table"])
        console.text = "select 1"
        screen().expect(shows: ["Previous result"], hides: ["Copy Table", "Save CSV…"])
        console.clearResult()
        screen().expect(hides: ["Previous result", "Copy Table", "Save CSV…"])
    }

    @Test func saveAndCopyUseOnlyTheRowsAlreadyReadFromSQLite() async throws {
        let folder = Fixture.home.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o750])
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("sample.db")
        var database: OpaquePointer?
        try #require(sqlite3_open(file.path, &database) == SQLITE_OK)
        let sql = """
        CREATE TABLE orders(id INTEGER PRIMARY KEY, name TEXT, amount REAL);
        INSERT INTO orders VALUES (1, 'Kai, "J"', 42.25), (2, ' =2+3', NULL);
        """
        let created = sqlite3_exec(database, sql, nil, nil, nil)
        sqlite3_close(database)
        try #require(created == SQLITE_OK)
        let original = try Data(contentsOf: file)
        let store = DataStore(id: UUID(), secrets: .memory())
        try await store.connect(file.path, key: "")
        defer { store.disconnect() }
        await store.settle()
        store.workspace.newQuery("SELECT id, name, amount FROM orders ORDER BY id")
        let console = try #require(store.workspace.current?.console)
        store.run(console)
        while console.isRunning { await Task.yield() }
        try #require(console.output?.rows.count == 2)
        if ProcessInfo.processInfo.environment["NOODLE_DATA_WINDOW"] == "export" {
            try await checkWindow(store, console)
        }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let all = QueryExport(store, console)
        try await all.copy(to: board)
        #expect(board.string(forType: .string) == "id\tname\tamount\n1\tKai, \"J\"\t42.25\n2\t' =2+3\t\n")
        #expect(board.types?.contains(.init("org.nspasteboard.ConcealedType")) == true)

        console.selected = 1
        let selection = QueryExport(store, console)
        try await selection.copy(to: board)
        #expect(board.string(forType: .tabularText) == "id\tname\tamount\n2\t' =2+3\t\n")
        let destination = folder.appendingPathComponent("orders.csv")
        try await selection.save(to: destination)
        let csv = try String(contentsOf: destination, encoding: .utf8)
        #expect(csv == "id,name,amount\n1,\"Kai, \"\"J\"\"\",42.25\n2,' =2+3,\n")
        let attrs = try FileManager.default.attributesOfItem(atPath: destination.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let parent = try FileManager.default.attributesOfItem(atPath: folder.path)
        #expect((parent[.posixPermissions] as? NSNumber)?.intValue == 0o750)
        let alias = folder.appendingPathComponent("alias.csv")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file)
        do {
            try await selection.save(to: alias)
            Issue.record("Replaced a database link")
        } catch { #expect((error as? CocoaError)?.code == .fileWriteNoPermission) }
        #expect(try Data(contentsOf: file) == original)

        console.text = "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 2001) SELECT i FROM n"
        store.run(console)
        while console.isRunning { await Task.yield() }
        let cut = try #require(console.output)
        try #require(cut.isCut && cut.rows.count == DataConsole.limit && console.selected == nil)
        let screen = ViewText(DataQueryView(store: store, console: console), "Partial SQL results")
        screen.expect(shows: ["first \(DataConsole.limit.formatted()) rows", "Copy Table", "Save CSV…"])
        try await QueryExport(store, console).save(to: destination)
        let values = try String(contentsOf: destination, encoding: .utf8).split(separator: "\n")
        #expect(values.count == DataConsole.limit + 1 && values.first == "i" && values.last == "2000")
    }

    @Test func clipboardKeepsEachValueInOneCell() {
        let text = DataCSV.encode(columns: ["a\tb", "x"], rows: [
            [.string("A\n=2\tB"), .string("X\r\nY")], [.string("-SUM(2)"), .int(-3)],
        ], format: .clipboard)
        #expect(text == "a\\tb\tx\nA\\n=2\\tB\tX\\r\\nY\n'-SUM(2)\t-3\n")
    }

    @Test func staleSelectionTabConnectionOrRunLeavesTheClipboardAlone() async throws {
        let store = DataDemo.workspace(.query), other = DataDemo.workspace(.query)
        let list = DataConnections(demo: [store, other])
        let console = try #require(store.workspace.current?.console)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("unchanged", forType: .string)
        let result = QueryExport(store, console)
        func refuse() async {
            do {
                try await result.copy(to: board)
                Issue.record("Copied a stale result")
            } catch { #expect(error is CancellationError) }
            #expect(board.string(forType: .string) == "unchanged")
        }
        console.selected = 1
        await refuse()
        console.selected = nil
        list.select(other)
        await refuse()
        list.select(store)
        let tab = try #require(store.workspace.currentID)
        store.workspace.newQuery()
        await refuse()
        store.workspace.currentID = tab
        console.text += " "
        await refuse()
        console.run { _ in .init(columns: ["id"], rows: [[1]], seconds: 0) }
        while console.isRunning { await Task.yield() }
        try #require(console.hasCurrentResult && console.selected == nil)
        await refuse()
    }

    @Test func policyChangeWhileChoosingAFilePreservesTheOldFile() async throws {
        let store = DataTests().store(DataTests.Log())
        try await store.connect(DataTests.text, key: "")
        await store.settle()
        let console = DataConsole(text: "select 42", number: 1, output: .init(columns: ["count"], rows: [[42]], seconds: 0))
        store.workspace.add(.query(console))
        let result = QueryExport(store, console)
        let url = Fixture.home.appendingPathComponent("\(UUID().uuidString).csv")
        defer { try? FileManager.default.removeItem(at: url) }
        try "previous".write(to: url, atomically: true, encoding: .utf8)
        let denied = CompanySettings { $0 == .allowedDatabases ? [String]() : nil }
        await CompanySettings.$testing.withValue(denied) {
            do {
                try await result.save(to: url)
                Issue.record("Saved a restricted result")
            } catch { #expect(error is CancellationError) }
        }
        #expect(try String(contentsOf: url, encoding: .utf8) == "previous")
        #expect(console.output == nil && store.schema == nil && console.text == "select 42")
    }

    @Test func cancelledSaveAndContainerReplacementCreateNoFile() async throws {
        let owner = Mutex(ContainerSummary(id: "original", names: ["shop"], image: "postgres", state: "running", status: "", created: 0,
                                           ports: [.init(ip: "127.0.0.1", privatePort: 5432, publicPort: 5432, type: "tcp")]))
        let outside = DataStore.Outside(connect: { _ in (await DataDemo.schema, false, { _, _ in [] }) },
                                        model: DataModel { _, _ in "" }, containers: { [owner.withLock { $0 }] })
        let store = DataStore(secrets: .memory(), outside: outside)
        store.connect(DataNearby(id: "original", name: "shop", image: "postgres", address: "postgres://reader@127.0.0.1:5432/shop"))
        await store.settle()
        try #require(store.schema != nil)
        let console = DataConsole(text: "select 42", number: 1, output: .init(columns: ["count"], rows: [[42]], seconds: 0))
        store.workspace.add(.query(console))
        let result = QueryExport(store, console)
        let url = Fixture.home.appendingPathComponent("\(UUID().uuidString).csv")
        defer { try? FileManager.default.removeItem(at: url) }
        let task = Task { try await result.save(to: url) }
        task.cancel()
        do {
            try await task.value
            Issue.record("Saved after cancellation")
        } catch { #expect(error is CancellationError) }
        owner.withLock { $0.id = "another" }
        do {
            try await result.save(to: url)
            Issue.record("Saved after container replacement")
        } catch { #expect(error is DataContainerProblem) }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}
