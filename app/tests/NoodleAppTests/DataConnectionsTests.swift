import Foundation
@testable import NoodleCore
import NoodleData
import Synchronization
import Testing
@testable import NoodleApp

@MainActor @Suite struct DataConnectionsTests {
    private static let shop = "postgres://me:one@db.example.com/shop", local = "postgres://me:x@localhost/shop"

    private func connections(_ secrets: ToolServerSecrets) -> DataConnections {
        DataConnections(secrets: secrets) { id in
            DataStore(id: id, secrets: secrets, outside: .init(connect: { address in
                (await DataDemo.schema, false, { _, _ in [[.string(address.host)]] })
            }, model: DataModel { _, _ in "" }, query: { address, _, _ in .init(columns: ["host"], rows: [[.string(address.host)]], seconds: 0) }), clock: { DataDemo.clock })
        }
    }

    @Test func severalStayConnectedAndComeBack() async throws {
        let secrets = ToolServerSecrets.memory(), list = connections(secrets)
        #expect(list.stores.isEmpty && list.current === list.blank && !list.isAdding && SidebarDatabases.rowIDs(list).isEmpty)
        try await list.current.connect(Self.shop, key: "")
        let shop = try #require(list.stores.first)
        #expect(list.current === shop && list.blank !== shop)
        shop.workspace.open("users")
        shop.question = "half a question"
        list.add()
        #expect(list.isAdding)
        try await list.current.connect(Self.local, key: "")
        #expect(list.stores.count == 2 && list.current.address?.host == "localhost" && !list.isAdding)
        // The other one keeps what was open.
        #expect(shop.workspace.tabs.count == 1 && shop.question == "half a question" && list.current.workspace.tabs.isEmpty)
        shop.setPlace(.testing)
        shop.setPeople("payments")

        let later = connections(secrets)
        #expect(later.stores.map(\.address?.text) == [Self.shop, Self.local] && later.groups.map(\.place) == [.testing, .thisMac])
        await later.stores[0].open()
        #expect(later.stores[0].schema?.people == "payments" && later.stores[1].schema == nil)
        later.stores[0].disconnect()
        #expect(later.current === later.stores[0] && connections(secrets).stores.map(\.address?.text) == [Self.local])
        later.stores[0].disconnect()
        #expect(later.current === later.blank && connections(secrets).stores.isEmpty)
    }

    /// Saved by a version that knew one database.
    @Test func theOnlyDatabaseOfAnOlderVersionIsKept() async throws {
        let secrets = ToolServerSecrets.memory()
        try secrets.save(DataStore.firstID, ["address": Self.shop, "people": "users"])
        let list = connections(secrets)
        #expect(list.stores.count == 1 && list.current.title == "shop")
        list.add()
        try await list.current.connect(Self.local, key: "")
        #expect(connections(secrets).stores.map(\.address?.text) == [Self.shop, Self.local])
    }

    @Test func connectingTheSameOneAgainAddsNoSecondRow() async throws {
        let secrets = ToolServerSecrets.memory(), list = connections(secrets)
        try await list.current.connect(Self.shop, key: "")
        let shop = list.current
        shop.workspace.newQuery("select 1")
        shop.setPlace(.testing)
        list.add()
        try await list.current.connect(Self.shop, key: "")
        #expect(list.stores.count == 1 && list.current === shop && shop.workspace.tabs.count == 1)
        // A new password takes the place of the old one.
        list.add()
        try await list.current.connect(Self.shop.replacing("one", with: "two"), key: "")
        #expect(list.stores.count == 1 && list.current.address?.password == "two" && list.current.place == .testing)
        #expect(connections(secrets).stores.map(\.address?.password) == ["two"] && connections(secrets).stores.map(\.place) == [.testing])
    }

    /// Someone looks at another database while a new one is still connecting.
    @Test func aDatabaseThatConnectsLateDoesNotTakeThePage() async throws {
        let list = connections(.memory())
        try await list.current.connect(Self.shop, key: "")
        let shop = list.current, new = list.blank
        list.select(shop)
        try await new.connect(Self.local, key: "")
        #expect(list.current === shop && list.stores.count == 2 && list.blank !== new)
    }

    @Test func aQueryRunsOnItsOwnDatabase() async throws {
        let list = connections(.memory())
        try await list.current.connect(Self.shop, key: "")
        let shop = list.current
        list.add()
        try await list.current.connect(Self.local, key: "")
        let console = DataConsole(text: "select host", number: 1)
        shop.run(console)
        while console.isRunning { await Task.yield() }
        #expect(console.output?.rows == [[.string("db.example.com")]])
    }

    @Test(arguments: [("postgres://a:b@db.example.com/x", DataPlace.production), ("postgres://a:b@shop-staging.abc.rds.amazonaws.com/x", .testing), ("postgres://a:b@db.example.dev/x", .production),
                      ("postgres://a:b@latest.example.com/x", .production), ("postgres://a:b@db.acme-dev.com/x", .production), ("postgres://a:b@db.test.co.uk/x", .production),
                      ("postgres://a:b@prod-db.staging.example.com/x", .production), ("postgres://a:b@db.qa.example.co.uk/x", .testing), ("redis://localhost", .thisMac)])
    func whereADatabaseLivesIsGuessedCarefully(_ address: String, _ place: DataPlace) throws { #expect(DataPlace(try DataAddress(address)) == place) }

    @Test func theSidebarFindsItsRows() async throws {
        let list = connections(.memory())
        try await list.current.connect(Self.shop, key: "")
        let shop = list.current, row = SidebarDatabases.id(shop), users = SidebarDatabases.id("users", in: shop)
        #expect(SidebarDatabases.rowIDs(list) == [row, SidebarDatabases.id("payments", in: shop), users, SidebarDatabases.addID])
        #expect(SidebarDatabases.open(users, list) == .tables && SidebarDatabases.selected(list, on: .tables) == users)
        #expect(SidebarDatabases.selected(list, on: .data) == "data")
        // Arriving on the row, as arrow keys do, leaves the tables where they are.
        #expect(SidebarDatabases.open(row, list) == .tables && SidebarDatabases.rowIDs(list).count == 4)
        list.fold(shop)
        #expect(SidebarDatabases.rowIDs(list) == [row, SidebarDatabases.addID] && SidebarDatabases.selected(list, on: .tables) == row)
        list.fold(shop, false)
        #expect(SidebarDatabases.rowIDs(list).count == 4)
        #expect(SidebarDatabases.open(SidebarDatabases.addID, list) == .data && list.isAdding)
        list.leaveAdding()
        #expect(list.current === shop && SidebarDatabases.open("data", list) == nil)
    }

    @Test func tableSearchUsesVisibleNamesAndPreservesFoldedConnections() async throws {
        let list = connections(.memory())
        try await list.current.connect(Self.shop, key: "")
        let store = list.current, table = SidebarDatabases.id("users", in: store)
        list.fold(store, true)
        let folded = [SidebarDatabases.id(store), SidebarDatabases.addID]
        #expect(SidebarDatabases.rowIDs(list, search: " ") == folded)
        #expect(SidebarDatabases.rowIDs(list, search: " UsEr ") == [folded[0], table, folded[1]])
        #expect(SidebarDatabases.rowIDs(list, search: "not-a-table") == [SidebarDatabases.addID])
        #expect(SidebarDatabases.rowIDs(list) == folded)
        let denied = CompanySettings { $0 == .allowedDatabases ? [String]() : nil }
        CompanySettings.$testing.withValue(denied) {
            #expect(SidebarDatabases.rowIDs(list, search: "user") == [SidebarDatabases.addID])
        }
        #expect(SidebarDatabases.open(table, list) == .tables)
        #expect(SidebarDatabases.selected(list, on: .tables) == table)
    }

    @Test func tablesOfferConnectionDetailsAndAskAlsoOffersCharts() async throws {
        let list = connections(.memory())
        try await list.current.connect(Self.shop, key: "")
        let store = list.current
        let tables = DataHeading(store: store, showsDetails: .constant(false))
        var details = false
        let ask = DataHeading(store: store, showsDetails: .init(get: { details }, set: { details = $0 }), showsOverview: true)
        #expect(tables.actions.map(\.id) == ["database"])
        #expect(ask.actions.map(\.id) == ["overview", "database"])
        let open = try #require(ask.actions.first { $0.id == "database" })
        open.run()
        #expect(details)
        store.workspace.open("users")
        ViewText(DataTabStrip(workspace: store.workspace), "Table tabs").expect(shows: ["Chat"], hides: ["Row Details"])
    }

    /// The file of the first database is on a disk that is not plugged in while another one is connected.
    @Test func aDatabaseThatCannotBeReadNowKeepsItsRow() async throws {
        let secrets = ToolServerSecrets.memory(), file = FileManager.default.temporaryDirectory.appending(path: "noodle-\(UUID().uuidString).db").path(percentEncoded: false)
        try secrets.save(DataStore.firstID, ["address": file])
        let list = connections(secrets), missing = list.current
        #expect(missing.isSaved && missing.address == nil && missing.name == (file as NSString).lastPathComponent && missing.place == .thisMac)
        await missing.open()
        #expect(missing.problem?.contains("There is no file") == true && missing.isSaved)
        list.add()
        try await list.current.connect(Self.shop, key: "")
        #expect(connections(secrets).stores.count == 2)
        try Data().write(to: URL(fileURLWithPath: file))
        defer { try? FileManager.default.removeItem(atPath: file) }
        await missing.open()
        #expect(missing.schema != nil && missing.problem == nil)
        missing.disconnect()
        #expect(secrets.load(DataStore.firstID).isEmpty && connections(secrets).stores.map(\.address?.text) == [Self.shop])
    }

    @Test func aLockedListIsNeverWrittenOver() async throws {
        let memory = ToolServerSecrets.memory(), list = connections(memory)
        try await list.current.connect(Self.shop, key: "")
        let locked = connections(ToolServerSecrets(load: { _ in [:] }, save: memory.save, isBlocked: { _ in true }))
        locked.add()
        try await locked.current.connect(Self.local, key: "")
        #expect(locked.current.problem?.contains("not saved") == true && locked.current.schema != nil)
        #expect(connections(memory).stores.map(\.address?.text) == [Self.shop])
    }

    /// The page that started the read goes away before the tables are there.
    @Test func leavingThePageDoesNotStopTheRead() async throws {
        let (gate, open) = AsyncStream.makeStream(of: Void.self), secrets = ToolServerSecrets.memory()
        try secrets.save(DataStore.firstID, ["address": Self.shop])
        let store = DataStore(secrets: secrets, outside: .init(connect: { _ in
            for await _ in gate { break }
            return (await DataDemo.schema, false, { _, _ in [[.int(1)]] })
        }, model: DataModel { _, _ in "" }), clock: { DataDemo.clock })
        let first = Task { await store.open() }
        while store.work != .connecting { await Task.yield() }
        let second = Task { await store.open() }
        first.cancel()
        open.yield()
        await first.value
        await second.value
        #expect(store.schema != nil && store.problem == nil && store.work == nil)
    }

    @Test func databasesWithOneNameAreToldApart() async throws {
        let list = connections(.memory())
        for text in ["postgres://a:b@localhost:5432/app", "postgres://a:b@localhost:5433/app", "postgres://a:b@db.example.com/app", "postgres://a:b@db.example.com/shop"] {
            list.add()
            try await list.current.connect(text, key: "")
        }
        #expect(list.stores.map(\.title) == ["app on localhost:5432", "app on localhost:5433", "app on db.example.com", "shop"])
    }

    @Test func reusingAPortDoesNotReuseThePreviousContainersTabs() async throws {
        let list = connections(.memory())
        func database(_ id: String) -> DataNearby {
            DataNearby(id: id, name: "qa-shop", image: "postgres", address: Self.local)
        }
        let first = list.current
        first.connect(database("one"))
        await first.settle()
        first.workspace.open("users")
        list.add()
        let next = list.current
        next.connect(database("two"))
        await next.settle()
        #expect(list.current === next)
        #expect(list.current.workspace.tabs.isEmpty)
        #expect(first.title != next.title)
    }

    @Test func aReplacementDuringConnectionCannotProvideTablesOrDatabaseNames() async {
        let original = ContainerSummary(id: "one", names: ["shop"], image: "postgres", state: "running", status: "", created: 0,
                                        ports: [.init(ip: "127.0.0.1", privatePort: 5432, publicPort: 5432, type: "tcp")])
        for listNames in [false, true] {
            let owner = Mutex(original)
            let outside = DataStore.Outside(connect: { _ in
                owner.withLock { $0.id = "replacement" }
                if listNames { throw DataPlaces(asked: "", names: ["one", "two"]) }
                return (await DataDemo.schema, false, { _, _ in [] })
            }, model: DataModel { _, _ in "" }, containers: { [owner.withLock { $0 }] })
            let store = DataStore(secrets: .memory(), outside: outside)
            store.connect(DataNearby(id: original.id, name: original.name, image: original.image, address: Self.local))
            await store.settle()
            #expect(store.containerProblem == .unavailable)
            #expect(store.schema == nil && store.choice == nil && !store.isSaved)
        }
    }

    @Test func aReplacementDuringAReadCannotSupplyResults() async throws {
        let original = ContainerSummary(id: "one", names: ["shop"], image: "postgres", state: "running", status: "", created: 0,
                                        ports: [.init(ip: "127.0.0.1", privatePort: 5432, publicPort: 5432, type: "tcp")])
        let owner = Mutex(original), replace = Mutex(false)
        let outside = DataStore.Outside(connect: { _ in
            (await DataDemo.schema, false, { _, _ in
                if replace.withLock({ $0 }) { owner.withLock { $0.id = "replacement" } }
                return [[.int(1)]]
            })
        }, model: DataModel { _, _ in "" }, query: { _, _, _ in
            owner.withLock { $0.id = "replacement" }
            return .init(columns: ["id"], rows: [[.int(1)]], seconds: 0)
        }, containers: { [owner.withLock { $0 }] })
        let store = DataStore(secrets: .memory(), outside: outside)
        store.connect(DataNearby(id: original.id, name: original.name, image: original.image, address: Self.local))
        await store.settle()
        try #require(store.schema != nil)
        let console = DataConsole(text: "select 1", number: 1)
        store.run(console)
        while console.isRunning { await Task.yield() }
        #expect(console.output == nil && console.problem != nil)

        owner.withLock { $0 = original }
        replace.withLock { $0 = true }
        store.workspace.open("users")
        let browser = try #require(store.workspace.current?.browser)
        await browser.settle()
        #expect(browser.rows.isEmpty && browser.problem != nil)
    }

    @Test func aRestoredTabCannotSendAQueryBeforeItsContainerOpens() async throws {
        let secrets = ToolServerSecrets.memory()
        let id = String(repeating: "a", count: 64)
        let container = ContainerSummary(id: id, names: ["shop"], image: "postgres", state: "running", status: "", created: 0,
                                         ports: [.init(ip: "127.0.0.1", privatePort: 5432, publicPort: 5432, type: "tcp")])
        try secrets.save(DataStore.firstID, ["containerID": id, "address": "postgres://reader@127.0.0.1:5432/shop"])
        var outside = DataStore.Outside.live
        outside.containers = { [container] }
        outside.query = { _, _, _ in
            Issue.record("A query ran before the container connection was ready")
            return .init(columns: [], rows: [], seconds: 0)
        }
        let store = DataStore(secrets: secrets, outside: outside)
        let console = DataConsole(text: "select 1", number: 1)
        store.run(console)
        while console.isRunning { await Task.yield() }
        #expect(console.output == nil && console.problem != nil)
    }

    @Test func aSavedContainerMustStillOwnItsPort() async throws {
        let secrets = ToolServerSecrets.memory()
        let original = ContainerSummary(id: "one", names: ["shop"], image: "postgres", state: "running", status: "", created: 0,
                                        ports: [.init(ip: "127.0.0.1", privatePort: 5432, publicPort: 5432, type: "tcp")])
        let owner = Mutex(original), opens = Mutex(0)
        let outside = DataStore.Outside(connect: { _ in
            opens.withLock { $0 += 1 }
            return (await DataDemo.schema, false, { _, _ in [[.int(1)]] })
        }, model: DataModel { _, _ in "" }, query: { _, _, _ in
            Issue.record("A query reached the replacement")
            return .init(columns: [], rows: [], seconds: 0)
        }, containers: { [owner.withLock { $0 }] })
        func store() -> DataStore { DataStore(secrets: secrets, outside: outside) }
        let first = store()
        first.connect(DataNearby(id: original.id, name: original.name, image: original.image, address: Self.local))
        await first.settle()
        let restored = store()
        await restored.open()
        await restored.settle()
        try #require(restored.schema != nil && opens.withLock { $0 } == 2)

        owner.withLock { $0.id = "two" }
        let list = DataConnections(secrets: secrets) { DataStore(id: $0, secrets: secrets, outside: outside) }
        let later = list.current
        let nav = NavigationModel()
        later.showContainer = { nav.open(.container($0)) }
        await later.open()
        #expect(later.schema == nil && later.problem != nil)
        ViewText(DataPage(store: later), "Replacement").expect(shows: ["Connect Another Database", "Try Again"], hides: ["Show Container"])
        later.recoverContainer()
        #expect(list.isAdding && list.current.address == nil && later.isSaved && nav.detailContainer == nil)
        list.leaveAdding()
        #expect(list.current === later)
        let console = DataConsole(text: "select 1", number: 1)
        restored.run(console)
        while console.isRunning { await Task.yield() }
        #expect(console.output == nil && console.problem != nil)
        restored.workspace.open("users")
        let browser = try #require(restored.workspace.current?.browser)
        await browser.settle()
        #expect(browser.rows.isEmpty && browser.problem != nil)

        owner.withLock { $0 = original; $0.ports[0].publicPort = 5433 }
        await later.open()
        #expect(later.containerProblem == .unavailable)
        owner.withLock { $0 = original; $0.state = "exited" }
        await later.open()
        ViewText(DataPage(store: later), "Stopped").expect(shows: ["Show Container", "Try Again"], hides: ["Connect Another Database"])
        later.recoverContainer()
        #expect(nav.route == .containers && nav.detailContainer == original.id)
        #expect(opens.withLock { $0 } == 2)
        owner.withLock { $0 = original }
        await later.open()
        #expect(later.schema != nil && opens.withLock { $0 } == 3)
        #expect(later.containerProblem == nil && later.problem == nil)
    }

    @Test func remoteReadersAreNeverTheLocalSample() async throws {
        let list = connections(.memory())
        for host in ["one.example.com", "two.example.com"] {
            list.add()
            try await list.current.connect("postgres://sample_reader@\(host)/sample", key: "")
        }
        #expect(list.stores.count == 2)
        #expect(!list.current.isSample)
    }

    @Test func accessKeyIDsStayOutOfConnectionTitles() async throws {
        let list = connections(.memory())
        for name in ["firstFixture", "secondFixture"] {
            list.add()
            try await list.current.connect("s3://\(name):example@localhost/photos", key: "")
        }
        let titles = list.stores.map(\.title)
        #expect(Set(titles).count == 2)
        #expect(titles.allSatisfy { !$0.contains("Fixture") })
    }

    @Test func leavingConnectGoesBackToWhereSomeoneWas() async throws {
        let list = connections(.memory())
        for text in [Self.shop, Self.local] { list.add(); try await list.current.connect(text, key: "") }
        list.add()
        list.leaveAdding()
        #expect(list.current.address?.text == Self.local)
    }
}
