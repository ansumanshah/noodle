import Foundation
import NoodleData
import Observation
import SwiftUI

/// Where a database lives, so nobody takes the real one for a copy.
enum DataPlace: String, CaseIterable, Identifiable {
    case production, testing, thisMac
    var id: Self { self }
    var title: String {
        switch self {
        case .production: String(localized: "Production")
        case .testing: String(localized: "Testing")
        case .thisMac: String(localized: "This Mac")
        }
    }

    /// A guess. What is not on this Mac and does not say it is a test counts as production, the careful choice.
    init(_ address: DataAddress) {
        if address.isOnThisMac { self = .thisMac; return }
        let labels = address.host.lowercased().split(separator: ".")
        func words(_ labels: some Sequence<Substring>) -> [Substring] { labels.flatMap { $0.split { !$0.isLetter && !$0.isNumber } } }
        if words(labels).contains(where: { ["prod", "production", "live"].contains($0) }) { self = .production; return }
        // The company's own domain says nothing: acme-dev.com is no test, and neither is test.co.uk.
        let ending = labels.count > 2 && ["co", "com", "org", "net", "ac", "gov"].contains(labels[labels.count - 2]) ? 3 : 2
        self = words(labels.dropLast(ending)).contains { ["staging", "stage", "stg", "dev", "test", "testing", "qa", "sandbox", "preview"].contains($0) } ? .testing : .production
    }
}

/// Every database someone connected. Each has a store of its own, so tabs, answers and chats never mix.
@MainActor @Observable
final class DataConnections {
    private static var live: DataConnections?
    static func shared(demo: Bool) -> DataConnections {
        if demo { return DataDemo.connections }
        if let live { return live }
        let made = DataConnections()
        live = made
        return made
    }

    private(set) var stores: [DataStore] = []
    private(set) var current: DataStore
    /// The page that connects another one.
    private(set) var blank: DataStore
    /// Databases whose tables are put away in the list.
    private(set) var folded: Set<UUID> = []

    /// Where someone was before connecting another one.
    @ObservationIgnored private weak var before: DataStore?
    @ObservationIgnored private let secrets: ToolServerSecrets
    @ObservationIgnored private let make: @MainActor (UUID) -> DataStore
    private static let listID = UUID(uuid: (0x4E, 0x6F, 0x6F, 0x64, 0x6C, 0x65, 0x44, 0x61, 0x80, 0, 0, 0, 0, 0, 0, 2))

    convenience init(secrets: ToolServerSecrets = .shared) { self.init(secrets: secrets) { DataStore(id: $0, secrets: secrets) } }

    init(secrets: ToolServerSecrets, make: @escaping @MainActor (UUID) -> DataStore) {
        self.secrets = secrets
        self.make = make
        let first = make(UUID())
        blank = first
        current = first
        stores = ids.map(make).filter(\.isSaved)
        for store in stores + [blank] { wire(store) }
        if let store = stores.first { current = store }
    }

    /// For the demo.
    init(demo stores: [DataStore]) {
        secrets = .memory()
        make = { DataStore(id: $0, secrets: .memory(), demo: true) }
        let empty = DataStore(id: UUID(), secrets: .memory(), demo: true)
        blank = empty
        current = stores.first ?? empty
        self.stores = stores
        for store in stores { store.connections = self }
    }

    var groups: [(place: DataPlace, stores: [DataStore])] {
        DataPlace.allCases.map { place in (place, stores.filter { $0.place == place }) }.filter { !$0.stores.isEmpty }
    }
    var isAdding: Bool { current === blank && !stores.isEmpty }

    /// The name, and as much more as it takes to tell it from the others.
    func title(_ store: DataStore) -> String {
        let others = stores.filter { $0 !== store }, mine = Self.names(store)
        return mine.indices.first { i in !others.contains { Self.names($0)[i] == mine[i] } }.map { mine[$0] } ?? mine[mine.count - 1]
    }
    private static func names(_ store: DataStore) -> [String] {
        guard let address = store.address else { return Array(repeating: store.name, count: 4) }
        if address.kind == .sqlite { return [store.name, address.database, address.database, address.database] }
        let place = "\(address.description):\(address.port)"
        // A container can reuse the same login and port. The login is an access key ID on object stores. Use the connection's own ID instead.
        if store.containerID != nil || address.kind == .s3 || address.kind == .dynamodb {
            return [store.name, address.description, place, "\(place) · \(store.id.uuidString.prefix(8))"]
        }
        return [store.name, address.description, place, "\(address.user), \(place)"]
    }

    /// Do not create a live list or read Keychain items for someone who never opened Databases.
    static func checkOpenDatabases() { live?.checkAccess() }

    func checkAccess() {
        for store in stores where store.schema != nil { store.enforceAccess() }
    }

    func select(_ store: DataStore) {
        if store.schema != nil { store.enforceAccess() }
        current = store
    }
    func add() { if current !== blank { before = current }; current = blank }
    /// From the page that connects one, back to a database.
    func leaveAdding() { if isAdding, let store = stores.first(where: { $0 === before }) ?? stores.first { current = store } }
    func fold(_ store: DataStore) { fold(store, !folded.contains(store.id)) }
    func fold(_ store: DataStore, _ isFolded: Bool) { if isFolded { folded.insert(store.id) } else { folded.remove(store.id) } }

    // MARK: Keeping

    /// The first database was saved before there was a list.
    private var ids: [UUID] {
        let known = secrets.load(Self.listID)["ids"]?.split(separator: " ").compactMap { UUID(uuidString: String($0)) } ?? []
        return known.isEmpty ? [DataStore.firstID] : known
    }
    /// Starts from what is saved, so a database that could not be read just now is not lost.
    @discardableResult private func save(_ change: (inout [UUID]) -> Void, _ store: DataStore) -> Bool {
        do {
            // Written over, a list that is only locked would take every other database with it.
            guard !secrets.isBlocked(Self.listID) else { throw ToolServerProblem(String(localized: "The Keychain did not let Noodle read its list of databases, so this change is not saved.")) }
            var list = ids
            change(&list)
            try secrets.save(Self.listID, list.isEmpty ? [:] : ["ids": list.map(\.uuidString).joined(separator: " ")])
            return true
        } catch { store.problem = error.localizedDescription; return false }
    }

    private func wire(_ store: DataStore) {
        store.kept = { [weak self] in self?.keep($0) }
        store.gone = { [weak self] in self?.drop($0) }
        store.connections = self
        store.addAnother = { [weak self] in self?.add() }
    }

    private func keep(_ store: DataStore) {
        guard !stores.contains(where: { $0 === store }) else { return }
        let wasShown = current === store
        if store === blank { blank = make(UUID()); wire(blank) }
        var shown = store
        if let i = stores.firstIndex(where: { $0.isSame(as: store) }) {
            let old = stores[i]
            if old.address?.text == store.address?.text {
                // Connected already, with tabs that may be open.
                store.release()
                shown = old
                Task { await old.readAgain() }
            } else {
                // The same database with a new password, or a sample made again.
                store.inherit(old)
                stores[i] = store
                // The old one goes only when the list knows the new one.
                if save({ list in list = list.map { $0 == old.id ? store.id : $0 } }, store) { old.release() } else { store.forgetSaved() }
            }
        } else {
            stores.append(store)
            if !save({ $0.append(store.id) }, store) { store.forgetSaved() }
        }
        if wasShown || current !== blank && !stores.contains(where: { $0 === current }) { current = shown }
    }

    private func drop(_ store: DataStore) {
        guard let i = stores.firstIndex(where: { $0 === store }) else { return }
        stores.remove(at: i)
        folded.remove(store.id)
        save({ $0.removeAll { $0 == store.id } }, store)
        if current === store { current = stores.indices.contains(i) ? stores[i] : stores.last ?? blank }
    }
}

/// Which database a page is about, and whether it is the real one.
struct DataHeading: View {
    let store: DataStore
    @Binding var showsDetails: Bool
    var showsOverview = false

    var actions: [PageAction] {
        var actions: [PageAction] = []
        if showsOverview {
            actions.append(PageAction(id: "overview", title: "All Charts", symbol: "square.grid.2x2", disabled: !store.isAnswering) { store.clear() })
        }
        actions.append(PageAction(id: "database", title: "Database", symbol: "cylinder.split.1x2") { showsDetails = true })
        return actions
    }

    var body: some View {
        HStack(spacing: Space.s) {
            Text(store.title).font(.headline).lineLimit(1).truncationMode(.middle).help(store.address?.description ?? "")
            Text(store.place.title).font(.callout.weight(.medium)).foregroundStyle(store.place == .production ? AnyShapeStyle(Status.errorInk) : AnyShapeStyle(.secondary))
                .padding(.horizontal, Space.s).padding(.vertical, Space.xxs)
                .background(store.place == .production ? AnyShapeStyle(Status.error.opacity(0.12)) : AnyShapeStyle(.quaternary), in: Capsule())
            Label("Read only", systemImage: "lock").font(.callout).foregroundStyle(.secondary).help("Noodle only reads. It never changes your data.")
            Spacer(minLength: 0)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .pageActions(actions)
        .sheet(isPresented: $showsDetails) { DataDetailsSheet(store: store) }
        .motion(Motion.standard, value: store.place)
    }
}
