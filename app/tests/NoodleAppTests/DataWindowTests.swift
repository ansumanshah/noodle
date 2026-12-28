import AppKit
import NoodleData
import SwiftUI
import Testing
@testable import NoodleApp

/// Only the disposable databases named here. Never read or write the user's saved connections.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NOODLE_DATA_WINDOW"] == "1"))
struct DataWindowTests {
    // Redis starts empty. Give redis-cli its login only through stdin of the checkout's noodle.
    private static func redis(_ place: DataNearby, _ command: [String], expecting: String) throws {
        let process = Process(), input = Pipe(), output = Pipe()
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        process.executableURL = root.appendingPathComponent(".build/debug/noodle")
        process.environment = ProcessInfo.processInfo.environment.filter { $0.key != "NOODLE_HOME" }
        process.arguments = ["container", "exec", place.id, "sh", "-c",
                             #"IFS= read -r REDISCLI_AUTH && export REDISCLI_AUTH && exec redis-cli --raw "$@""#, "redis"] + command
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let address = try DataAddress(place.address)
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: Data(((address.password ?? "") + "\n").utf8))
        try input.fileHandleForWriting.close()
        let result = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let ok = process.terminationStatus == 0 && String(decoding: result, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == expecting
        try #require(ok)
    }

    // A refused HTTP response alone is not proof. A write can succeed and then fail to decode.
    private static func checkReadOnly(_ address: DataAddress) async throws {
        let reader = try address.open(by: .app)
        let name = "qa_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let create = address.kind == .clickhouse
            ? "create table \(name) engine = Memory as select 1 as n settings readonly = 0"
            : "create table \(name) (n int)"
        let count = switch address.kind {
        case .clickhouse: "select count(*) from system.tables where database = currentDatabase() and name = '\(name)'"
        case .mysql: "select count(*) from information_schema.tables where table_schema = database() and table_name = '\(name)'"
        case .postgres: "select count(*) from pg_tables where tablename = '\(name)'"
        default: "select count(*) from sqlite_master where name = '\(name)'"
        }
        let before = try await reader.run(count, limit: 1, zone: "UTC")
        try #require(before.rows == [[.int(0)]])
        await #expect(throws: DataRefusal.self) { try await reader.run(create, limit: 1, zone: "UTC") }
        let after = try await reader.run(count, limit: 1, zone: "UTC")
        #expect(after.rows == before.rows)
        await reader.close()
    }

    @Test func switchBetweenRunningDatabases() async throws {
        _ = Fixture.home
        let names: Set<String> = ["ask-your-data-sample", "ask-clickhouse", "ask-mariadb", "ask-mongo", "ask-redis", "ask-rabbit", "ask-s3"]
        let socket = FileManager.default.homeDirectoryForCurrentUser.path + "/.noodle/run/docker.sock"
        let places = await DataNearby.find(DockerAPI(path: socket)).filter { names.contains($0.name) }
        try #require(Set(places.map(\.name)) == names)
        let redis = try #require(places.first { $0.name == "ask-redis" })
        let key = "qa:noodle:\(UUID().uuidString)"
        try Self.redis(redis, ["set", key, "sample", "NX", "EX", "300"], expecting: "OK")
        defer {
            do { try Self.redis(redis, ["del", key], expecting: "1") }
            catch { Issue.record("Redis fixture cleanup failed") }
        }
        let secrets = ToolServerSecrets(load: { _ in [:] }, save: { _, _ in })
        let list = DataConnections(secrets: secrets) { id in
            var outside = DataStore.Outside.live
            outside.engineSocket = socket
            outside.containers = { try await DockerAPI(path: socket).containers() }
            return DataStore(id: id, secrets: secrets, outside: outside)
        }
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: WorkspaceStyle.defaultWindowSize),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ConnectionsWindow(list: list))
        window.setContentSize(WorkspaceStyle.defaultWindowSize)
        window.orderBack(nil)
        defer { window.close() }
        try #require(window.isVisible)
        for place in places {
            list.add()
            let store = list.blank
            store.connect(place)
            await store.settle()
            if let names = store.choice?.names, let first = names.first {
                store.connect(place, database: names.contains("plume") ? "plume" : first)
                await store.settle()
            }
            try #require(store.schema != nil, "\(place.name) did not open")
            #expect(list.current === store)
            let address = try #require(store.address)
            try await Self.checkReadOnly(address)
        }
        #expect(list.groups.map(\.place) == [.thisMac])
        #expect(list.stores.count == names.count)
        for store in list.stores {
            let table = try #require(store.schema?.tables.first?.name)
            let id = SidebarDatabases.id(table, in: store)
            #expect(SidebarDatabases.open(id, list) == .tables)
            let browser = try #require(list.current.workspace.current?.browser)
            await browser.settle()
            #expect(browser.problem == nil)
            #expect(SidebarDatabases.selected(list, on: .tables) == id)
            list.fold(store)
            #expect(!SidebarDatabases.rowIDs(list).contains(id))
            list.fold(store)
            window.displayIfNeeded()
        }
        for store in list.stores where store !== list.current { list.fold(store, true) }
        await Task.yield()
        window.contentView?.layoutSubtreeIfNeeded()
        let host = try #require(window.contentView)
        #expect(host.bounds.width >= WorkspaceStyle.defaultWindowSize.width)
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        let png = try #require(image.representation(using: .png, properties: [:]))
        try FileManager.default.createDirectory(at: RenderHarness.outputDir, withIntermediateDirectories: true)
        try png.write(to: RenderHarness.outputDir.appendingPathComponent("live-connections.png"))
    }
}

private struct ConnectionsWindow: View {
    let list: DataConnections
    var body: some View {
        HStack(spacing: 0) {
            List {
                SidebarDatabases(connections: list, tone: Route.data.tone, selected: SidebarDatabases.selected(list, on: .tables),
                                 showsTables: true) { _ = SidebarDatabases.open($0, list) }
            }.frame(width: DataPane.sideWidth)
            if !list.isAdding, list.current.schema != nil { DataWorkspacePage(store: list.current).id(list.current.id) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.productTone, Route.data.tone)
    }
}

/// Uses only the stopped fixture’s identity. No login is read and the container stays stopped.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["NOODLE_DATA_WINDOW"] == "stopped"))
func showStoppedDatabaseContainer() async throws {
    _ = Fixture.home
    let socket = FileManager.default.homeDirectoryForCurrentUser.path + "/.noodle/run/docker.sock"
    let api = DockerAPI(path: socket)
    let containers = try await api.containers()
    let fixture = try #require(containers.first { $0.name == "ask-clickhouse" && $0.state == "exited" })
    let secrets = ToolServerSecrets.memory()
    try secrets.save(DataStore.firstID, ["containerID": fixture.id, "address": "clickhouse://127.0.0.1:8123/shop"])
    var outside = DataStore.Outside.live
    outside.containers = { try await api.containers() }
    outside.connect = { _ in Issue.record("Tried to sign in to a stopped database"); throw CancellationError() }
    let store = DataStore(secrets: secrets, outside: outside), nav = NavigationModel()
    store.showContainer = { nav.open(.container($0)) }
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: WorkspaceStyle.defaultWindowSize),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: DataWorkspacePage(store: store))
    window.orderBack(nil)
    defer { window.close() }
    await store.open()
    try #require(window.isVisible && store.containerProblem == .inactive)
    store.recoverContainer()
    #expect(nav.route == .containers && nav.detailContainer == fixture.id)
    #expect(try await api.containers().contains { $0.id == fixture.id && $0.state == "exited" })
}
