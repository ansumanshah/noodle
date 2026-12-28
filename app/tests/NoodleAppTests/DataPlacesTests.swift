import AppKit
import NoodleCore
import NoodleData
import SwiftUI
import Testing
@testable import NoodleApp

/// The Databases section on every database that runs in Noodle right now, through the store the page uses. Off unless `NOODLE_DATA_PLACES` is set; it may also name more addresses, with spaces between.
/// Nothing is saved: the secrets stay in memory.
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["NOODLE_DATA_PLACES"] != nil)) struct DataPlacesTests {
    private static let socket = FileManager.default.homeDirectoryForCurrentUser.path + "/.noodle/run/docker.sock"

    @Test func everyDatabaseInNoodleOpens() async throws {
        _ = Fixture.home   // one time zone from the start, so the same moment reads the same everywhere
        let more = (ProcessInfo.processInfo.environment["NOODLE_DATA_PLACES"] ?? "").split(separator: " ").map(String.init).filter { $0.contains("://") }
        let found = await DataNearby.find(DockerAPI(path: Self.socket))
        print("found in Noodle: \(found.map(\.name))")
        let places = found + more.map { DataNearby(id: UUID().uuidString, name: (try? DataAddress($0).kind.name) ?? "?", image: "", address: $0) }
        #expect(!places.isEmpty)
        for place in places { await Self.look(place) }
    }

    private static func look(_ place: DataNearby) async {
        let clock = ContinuousClock(), start = clock.now
        var outside = DataStore.Outside.live
        // Additional addresses are supplied directly, without a container.
        if place.image.isEmpty { outside.containers = nil; outside.engineSocket = nil }
        else { outside.engineSocket = Self.socket; outside.containers = { try await DockerAPI(path: Self.socket).containers() } }
        let store = DataStore(secrets: ToolServerSecrets(load: { _ in [:] }, save: { _, _ in }), outside: outside)
        store.connect(place)
        await store.settle()
        if let names = store.choice?.names {
            print("\(place.name) offers \(names)")
            store.connect(place, database: names.contains("plume") ? "plume" : names[0])
            await store.settle()
        }
        guard store.schema != nil else { Issue.record("\(place.name): \(store.problem ?? "nothing opened")"); return }
        let connected = clock.now - start, space = store.workspace, tables = store.schema?.tables ?? []
        #expect(!tables.isEmpty, "\(place.name)")
        space.openFirst()
        await space.current?.browser?.settle()
        let first = clock.now - start
        _ = await RenderHarness.render(DataWorkspacePage(store: store).environment(\.productTone, Route.data.tone).buttonStyle(.neutralAction).frame(width: 1240, height: 640),
                                       name: "live-\(place.name)", size: CGSize(width: 1240, height: 640), compositeAppKitControls: false)
        for table in tables.prefix(12) {
            space.open(table.name)
            guard let browser = space.current?.browser else { Issue.record("\(place.name): \(table.name) has no tab"); continue }
            await browser.settle()
            #expect(browser.problem == nil, "\(place.name), \(table.name): \(browser.problem ?? "")")
            #expect(!browser.rows.isEmpty || table.rows == 0, "\(place.name), \(table.name): no rows of \(table.rows)")
            if let column = table.columns.last { browser.sort(column.name, ascending: true); await browser.settle(); #expect(browser.problem == nil, "\(place.name), \(table.name) by \(column.name): \(browser.problem ?? "")") }
            if !browser.rows.isEmpty { browser.select(0); await browser.settle() }
            if browser.hasMore { browser.readMore(); await browser.settle(); #expect(browser.rows.count > DataBrowse.pageSize && browser.problem == nil, "\(place.name), \(table.name): \(browser.problem ?? "no second page")") }
        }
        print("\(place.name): connected \(connected), first rows \(first), \(tables.count) tables, all looked through \(clock.now - start)")
    }
}
