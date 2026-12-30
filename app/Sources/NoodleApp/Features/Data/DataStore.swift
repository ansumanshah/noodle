import Foundation
import NoodleAgent
import NoodleCore
import NoodleData
import Observation
import Synchronization

/// Ask your data: one database, one question at a time.
@MainActor @Observable
final class DataStore: Identifiable {
    enum Work: Equatable { case connecting, asking, counting, changing }

    /// What the page needs from the outside, so tests and the demo can answer themselves.
    struct Outside: Sendable {
        var connect: @Sendable (DataAddress) async throws -> (schema: DataSchema, canWrite: Bool?, rows: AskData.Rows)
        var model: DataModel
        var localPlan: @Sendable (LocalCalculation, String) async throws -> DataPlan = { try await $0.propose($1) }
        /// Any query, with the names of its columns.
        var query: (@Sendable (DataAddress, _ sql: String, _ zone: String) async throws -> DataConsole.Output)?
        var engineSocket: String?
        var containers: (@Sendable () async throws -> [ContainerSummary])?
        var nearby: @Sendable () async -> [DataNearby] = { [] }
        var sample: @Sendable (_ tell: @Sendable (String) async -> Void) async throws -> (id: String, address: String) = { _ in throw CancellationError() }

        /// The reader the page is using. A query asks the same one, so documents are not copied twice.
        private nonisolated final class Current: Sendable {
            // Keep the private port and login alive only as long as the active reader.
            final class Session: Sendable {
                let reader: any DataReader
                let address: DataAddress
                init(_ reader: any DataReader, _ address: DataAddress) { self.reader = reader; self.address = address }
            }
            private struct Weak { weak var session: Session? }
            private let held = Mutex(Weak())
            func keep(_ session: Session) { held.withLock { $0.session = session } }
            func reader(_ address: DataAddress) throws -> any DataReader {
                guard let session = held.withLock({ $0.session }), session.address == address else { return try address.open(by: .app) }
                try address.checkAllowed()
                return session.reader
            }
        }

        /// One for every store: each keeps the reader of its own database.
        static var live: Outside { make(Current()) }
        private static func make(_ current: Current) -> Outside { Outside(connect: { address in
            let reader = try address.open(by: .app)
            let schema = try await reader.schema(), canWrite = try await reader.canWrite()
            let session = Current.Session(reader, address)
            current.keep(session)
            return (schema, canWrite, {
                try address.checkAllowed()
                return try await session.reader.rows($0, limit: dataRowLimit + 1, seconds: 20, zone: $1)
            })
        }, model: .claude { ToolServerSecrets.shared.load(TasksStore.keyID(.claude))["key"] },
           query: { address, sql, zone in
               let clock = ContinuousClock(), start = clock.now
               let found = try await current.reader(address).run(sql, limit: DataConsole.limit + 1, zone: zone)
               return .init(columns: found.columns, rows: Array(found.rows.prefix(DataConsole.limit)), seconds: (clock.now - start) / .seconds(1), isCut: found.rows.count > DataConsole.limit)
           },
           engineSocket: NoodlePaths.resolve().socket.path,
           containers: { try await DockerAPI(path: NoodlePaths.resolve().socket.path).containers() },
           nearby: { await DataNearby.find(DockerAPI(path: NoodlePaths.resolve().socket.path)) },
           sample: { try await DataSample(api: DockerAPI(path: NoodlePaths.resolve().socket.path)).start($0) }) }
    }

    private(set) var address: DataAddress?
    private(set) var containerID: String?
    private(set) var containerProblem: DataContainerProblem?
    @ObservationIgnored var showContainer: (String) -> Void = { _ in }

    func recoverContainer() {
        guard let containerID, let containerProblem else { return }
        switch containerProblem {
        case .inactive: showContainer(containerID)
        case .unavailable: addAnother()
        }
    }
    /// Saved, but it cannot be used right now: its file is on a disk that is not here, or the Keychain is locked.
    private(set) var unread: String?
    private(set) var schema: DataSchema?
    /// nil when the database does not say.
    private(set) var canWrite: Bool? = false
    private(set) var hasKey: Bool
    private(set) var work: Work?
    var question = ""
    /// The question the answer belongs to; nil for a ready-made one.
    private(set) var asked: String?
    private(set) var answer: DataAnswer?
    /// What Claude chose, while the database is still counting.
    private(set) var chosen: DataPlan?
    /// One number over time, for the picture under it.
    private(set) var trend: DataSeries?
    /// Charts of the tables themselves, ready before anyone asks.
    private(set) var overview: [DataAnswer] = []
    private(set) var isLooking = false
    /// Goes up with every new answer, not with a changed choice: a new one is drawn from the start.
    private(set) var round = 0
    /// Why the data cannot answer.
    private(set) var unanswered: String?
    var problem: String?
    /// Databases running in Noodle, each one click away.
    private(set) var nearby: [DataNearby] = []
    /// What is being connected without a sheet: a container's id, or the sample.
    private(set) var opening: String?
    /// A server with several databases, waiting for someone to pick one.
    private(set) var choice: (id: String, names: [String])?
    /// How far the sample is.
    private(set) var progress: String?
    /// The first question needs a key; charts do not.
    enum KeyRequest { case question, chat, filter(DataBrowser) }
    private var keyRequest: KeyRequest?
    var asksForKey: Bool {
        get { keyRequest != nil }
        set { if !newValue { keyRequest = nil } }
    }

    /// The tables themselves, row by row.
    let workspace = DataWorkspace()
    let chat = DataChat()
    /// Goes to the page with the whole answer. The window sets it.
    @ObservationIgnored var showsAnswer: () -> Void = {}

    let demo: Bool
    @ObservationIgnored var clock: () -> DataClock
    @ObservationIgnored private let secrets: ToolServerSecrets
    @ObservationIgnored private let outside: Outside
    @ObservationIgnored private var rows: AskData.Rows?
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var entering: Task<Void, Never>?
    /// The choices on their way, so a second quick change builds on the first.
    @ObservationIgnored private var pending: DataPlan?
    /// Goes up with every read and when the database is let go, so only the newest read counts.
    @ObservationIgnored private var generation = 0
    /// What Claude chose for a question today. Asked again, only the database answers.
    @ObservationIgnored private var remembered: [String: DataPlan] = [:]
    let id: UUID
    /// Where the only database was saved before there could be several.
    static let firstID = UUID(uuid: (0x4E, 0x6F, 0x6F, 0x64, 0x6C, 0x65, 0x44, 0x61, 0x80, 0, 0, 0, 0, 0, 0, 1))

    /// Where it lives, when someone said so.
    private var chosenPlace: DataPlace?
    /// What the list of databases does when this one is saved, or let go.
    @ObservationIgnored var kept: (DataStore) -> Void = { _ in }
    @ObservationIgnored var gone: (DataStore) -> Void = { _ in }
    @ObservationIgnored var addAnother: () -> Void = {}

    init(id: UUID = DataStore.firstID, secrets: ToolServerSecrets = .shared, outside: Outside = .live, clock: @escaping () -> DataClock = { .now() }, demo: Bool = false) {
        self.id = id; self.secrets = secrets; self.outside = outside; self.clock = clock; self.demo = demo
        hasKey = demo || secrets.load(TasksStore.keyID(.claude))["key"] != nil
        try? load()
    }

    var starters: [DataPlan] { schema?.starters(clock()) ?? [] }
    var isAnswering: Bool { answer != nil || chosen != nil || unanswered != nil }

    // MARK: Connecting

    var isSample: Bool {
        guard let address else { return false }
        return address.kind == .postgres && address.host == "127.0.0.1" && address.database == "sample" && address.user == DataSample.reader
    }
    var isSaved: Bool { address != nil || unread != nil }
    var name: String { address?.name ?? (isFile ? unread.map { ($0 as NSString).lastPathComponent } : nil) ?? String(localized: "Database") }
    /// The name, told apart from other databases called the same.
    var title: String { connections?.title(self) ?? name }
    @ObservationIgnored weak var connections: DataConnections?
    var place: DataPlace { chosenPlace ?? address.map { DataPlace($0) } ?? (unread == nil || isFile ? .thisMac : .production) }
    private var isFile: Bool { unread.map { text in ["/", "~", "sqlite", "file:"].contains { text.hasPrefix($0) } } ?? false }

    private func load() throws {
        let saved = secrets.load(id)
        chosenPlace = saved["place"].flatMap(DataPlace.init(rawValue:))
        guard let text = saved["address"] else {
            unread = secrets.isBlocked(id) ? "" : nil
            if unread != nil { throw ToolServerProblem(String(localized: "The Keychain did not let Noodle read this database's address.")) }
            return
        }
        unread = text
        address = try DataAddress(text)
        containerID = saved["containerID"]
        unread = nil
    }
    /// The list does not know it, so nobody could delete it later.
    func forgetSaved() { try? secrets.save(id, [:]) }

    func setPlace(_ place: DataPlace) { chosenPlace = place; if !demo { do { try save() } catch { report(error) } } }

    /// The same database, whatever the password.
    func isSame(as other: DataStore) -> Bool {
        guard containerID == other.containerID, let a = address, let b = other.address else { return false }
        return isSample && other.isSample || a.kind == b.kind && a.host == b.host && a.port == b.port && a.user == b.user && a.database == b.database
    }

    /// What someone said about the database stays true with a new password.
    func inherit(_ old: DataStore) {
        chosenPlace = old.chosenPlace
        if let people = old.schema?.people ?? old.savedPeople, schema?.table(people) != nil { schema?.people = people; look() }
        do { try save() } catch { report(error) }
    }
    private var savedPeople: String? { secrets.load(id)["people"] }

    private func save() throws {
        guard let address else { return }
        var values = ["address": address.text]
        values["containerID"] = containerID
        values["people"] = schema?.people
        values["place"] = chosenPlace?.rawValue
        try secrets.save(id, values)
    }

    func findNearby() async {
        guard !demo, address == nil else { return }
        let found = await outside.nearby()
        if found != nearby { nearby = found }
    }

    func connect(_ found: DataNearby, database: String? = nil) {
        enter(found.id) { store in
            do { try await store.link(try database.map { try DataAddress(found.address).choosing($0).text } ?? found.address, key: "", containerID: found.id) }
            catch let places as DataPlaces { if !Task.isCancelled { store.choice = (found.id, places.names) } }
        }
    }

    func trySample() {
        enter(DataSample.name) { store in
            let sample = try await store.outside.sample { text in await store.tell(text) }
            try Task.checkCancellation()
            try await store.link(sample.address, key: "", containerID: sample.id)
        }
    }

    func stopOpening() { entering?.cancel(); (opening, progress) = (nil, nil) }
    private func tell(_ text: String) { if opening != nil { progress = text } }

    private func enter(_ id: String, _ body: @escaping @MainActor (DataStore) async throws -> Void) {
        guard !demo, opening == nil else { return }
        (opening, progress, problem, choice) = (id, nil, nil, nil)
        entering = Task { [weak self] in
            guard let self else { return }
            do { try await body(self) } catch { if !Task.isCancelled { report(error) } }
            if !Task.isCancelled { (opening, progress) = (nil, nil) }
        }
    }

    /// An address someone typed. It wins over a sample or a container still being opened.
    func connect(_ text: String, key: String) async throws {
        _ = try DataAddress(text)
        stopOpening()
        try await link(text, key: key)
    }

    /// Connects first and saves only an address that worked. The key can wait until the first question.
    private func link(_ text: String, key: String, containerID: String? = nil) async throws {
        var made = try DataAddress(text)
        if !key.isEmpty { try Self.checkAI(for: made); try check(key) }
        do { try await read(made, containerID: containerID) } catch let places as DataPlaces where places.asked.isEmpty && places.names.count == 1 {
            made = try made.choosing(places.names[0])
            try await read(made, containerID: containerID)
        }
        if !key.isEmpty { try saveKey(key) }
        try save()
        clear()
        kept(self)
    }

    private func check(_ key: String) throws {
        guard let good = try? AgentAPIKey(validating: key), !good.isForeign(to: .claude) else { throw TaskKeyError(agent: .claude) }
    }

    /// Tasks uses the same key, so this replaces it there too.
    func saveKey(_ key: String) throws {
        try Self.checkAI(for: address)
        try check(key)
        try secrets.save(TasksStore.keyID(.claude), ["key": key.trimmingCharacters(in: .whitespacesAndNewlines)])
        hasKey = true
        problem = nil
    }

    /// Opens the saved database when the page appears.
    func open() async {
        guard !demo else { return }
        hasKey = secrets.load(TasksStore.keyID(.claude))["key"] != nil
        guard schema == nil else { enforceAccess(); return }
        // The read is the store's own: someone who goes to another page meanwhile does not stop it.
        if let reading { await reading.value; return }
        guard isSaved, work == nil else { return }
        let task = Task {
            do {
                if address == nil { try load() }
                if let address { try await read(address, containerID: containerID) }
            } catch { report(error) }
        }
        reading = task
        await task.value
        if reading == task { reading = nil }
    }

    func readAgain() async {
        guard !demo, let address, work == nil, enforceAccess() else { return }
        do { try await read(address, containerID: containerID) } catch { report(error) }
    }

    var currentBinding: DataContainerBinding? { address.map { binding($0, containerID) } }

    private func binding(_ address: DataAddress, _ containerID: String?) -> DataContainerBinding {
        DataContainerBinding(id: containerID, address: address, containers: outside.containers) { [weak self] in
            self?.enforceAccess()
        }
    }

    private func read(_ address: DataAddress, containerID: String?) async throws {
        work = .connecting
        generation += 1
        let mine = generation
        // A question asked meanwhile, or a newer read, owns `work` by then.
        defer { if mine == generation, work == .connecting { work = nil } }
        problem = nil
        containerProblem = nil
        let binding = binding(address, containerID)
        let connected: DataAddress
        if let containerID, let socket = outside.engineSocket {
            connected = try await address.bound(to: containerID, socket: socket)
        } else { connected = address }
        var found = try await binding.checked { [connect = outside.connect] in try await connect(connected) }
        try Task.checkCancellation()
        guard mine == generation else { throw CancellationError() }
        let same = address == self.address && containerID == self.containerID
        if let people = savedPeople, same, found.schema.table(people) != nil { found.schema.people = people }
        // Rows, queries and answers of one database say nothing about the next.
        if !same { chosenPlace = nil; workspace.forget(); chat.clear(); remembered = [:] }
        let checked: AskData.Rows = { [read = found.rows] sql, zone in
            try await binding.checked { try await read(sql, zone) }
        }
        self.containerID = containerID
        (self.address, schema, canWrite, rows) = (connected, found.schema, found.canWrite, checked)
        workspace.use(found.schema, clock: clock, model: model(for: address), rows: checked)
        look()
    }

    /// Views may draw before the task that reopens a saved connection runs.
    var visibleSchema: DataSchema? {
        guard let schema else { return nil }
        guard !demo, let address else { return schema }
        do { try address.checkAllowed(); return schema } catch { return nil }
    }

    /// Drop data from a revoked host without deleting its login or someone's unsent SQL.
    @discardableResult func enforceAccess() -> Bool {
        guard !demo, let address else { return true }
        do { try address.checkAllowed(); return true }
        catch {
            if schema != nil {
                stopOpening()
                reading?.cancel()
                reading = nil
                generation += 1
                clearResults(keepingDrafts: true)
                // Release the private listener too. Reopening must bind to the container again.
                if containerID != nil, let original = try? DataAddress(address.text) { self.address = original }
            }
            report(error)
            return false
        }
    }

    private func clearResults(keepingDrafts: Bool) {
        looking?.cancel()
        (remembered, isLooking) = ([:], false)
        (schema, rows, canWrite, overview) = (nil, nil, false, [])
        workspace.forget(keepingDrafts: keepingDrafts)
        chat.clear()
        keyRequest = nil
        clear()
    }

    func disconnect() { if release() { gone(self) } }

    /// Forgets the database, here and in the Keychain.
    @discardableResult func release() -> Bool {
        guard !demo else { return false }
        stopOpening()
        job?.cancel()
        looking?.cancel()
        reading?.cancel()
        reading = nil
        generation += 1
        (remembered, isLooking) = ([:], false)
        do { try secrets.save(id, [:]) } catch { report(error); return false }
        (address, containerProblem, chosenPlace, unread, containerID) = (nil, nil, nil, nil, nil)
        clearResults(keepingDrafts: false)
        return true
    }

    func setPeople(_ name: String) {
        guard address != nil, enforceAccess(), schema?.people != name else { return }
        schema?.people = name
        if !demo { do { try save() } catch { report(error) } }
        look()
    }

    // MARK: Asking

    /// The profile may have changed since the schema was read, even between attempts.
    private func model(for address: DataAddress) -> DataModel {
        if demo { return DataModel { _, _ in throw DataRefusal(String(localized: "Example chat. Nothing is sent.")) } }
        return DataModel { [model = outside.model] system, messages in
            try Task.checkCancellation()
            try Self.checkAI(for: address)
            return try await model.reply(system, messages)
        }
    }

    private var data: AskData? {
        guard let schema, let rows, let address else { return nil }
        return AskData(schema: schema, clock: clock(), model: model(for: address), rows: rows)
    }

    func ask() {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, enforceAccess(), let data, isAIAllowed() else { return }
        guard hasKey else { keyRequest = .question; return }
        let key = [text.lowercased(), data.clock.today.text, data.clock.zone, data.schema.people ?? "", data.schema.description].joined(separator: "\n")
        let known = remembered[key]
        start(.asking) { store in
            if let known { store.choose(known) }
            let outcome: DataOutcome = if let known { .answer(try await data.run(known)) } else { try await data.ask(text) { plan in await store.choose(plan) } }
            try Task.checkCancellation()
            if case .answer(let answer) = outcome { store.remembered[key] = answer.plan }
            store.asked = text
            if store.chosen == nil { store.round += 1 }
            store.chosen = nil
            switch outcome {
            case .answer(let answer):
                (store.answer, store.unanswered, store.trend) = (answer, nil, nil)
                let trend = await store.trend(answer, data)
                if !Task.isCancelled { store.trend = trend }
            case .cannotAnswer(let why): (store.answer, store.unanswered, store.trend) = (nil, why, nil)
            }
        }
    }

    /// The profile can change while the key sheet is open or between two model requests.
    nonisolated private static func checkAI(for address: DataAddress?) throws {
        guard !CompanySettings.current.isCloudAIOff else { throw CompanyRefusal.cloudAI }
        try address?.checkAllowed()
    }

    var aiRestriction: String? {
        guard !demo else { return nil }
        do { try Self.checkAI(for: address); return nil }
        catch CompanyRefusal.cloudAI { return String(localized: "Your company has turned off cloud AI.") }
        catch { return error.localizedDescription }
    }

    private func isAIAllowed() -> Bool {
        guard !demo else { return false }
        guard let restriction = aiRestriction else { return true }
        problem = restriction
        return false
    }

    var chatTable: DataSchema.Table? {
        guard let name = workspace.current?.browser?.table else { return nil }
        return visibleSchema?.table(name)
    }

    func askInChat() {
        guard !demo, !chat.draft.isEmpty, enforceAccess() else { return }
        if chat.onDevice {
            guard let table = chatTable else { return }
            let calculation = LocalCalculation(table)
            chat.propose { [localPlan = outside.localPlan] question in try await localPlan(calculation, question) }
            return
        }
        guard let data, isAIAllowed() else { return }
        guard hasKey else { keyRequest = .chat; return }
        chat.ask(data)
    }

    func runInChat(_ id: UUID) {
        guard !demo, enforceAccess(), let table = chatTable, let data,
              chat.turns.last?.proposal?.measures.first?.source == table.name else { return }
        chat.run(id, in: data)
    }

    func find(in browser: DataBrowser) {
        guard enforceAccess() else { return }
        if !browser.find(hasKey: hasKey && !demo), isAIAllowed() { keyRequest = .filter(browser) }
    }

    func saveKeyAndContinue(_ key: String) throws {
        try saveKey(key)
        let pending = keyRequest
        keyRequest = nil
        switch pending {
        case .question: ask()
        case .chat: askInChat()
        case .filter(let browser): find(in: browser)
        case nil: break
        }
    }

    func run(_ console: DataConsole) {
        guard let query = outside.query, let address, !demo, enforceAccess() else { return }
        // The Keychain address is available before the reader is bound to the container.
        guard rows != nil else { console.problem = String(localized: "Open the database before running a query."); return }
        let zone = clock().zone
        let binding = binding(address, containerID)
        console.run { sql in
            try await binding.checked { try await query(address, sql, zone) }
        }
    }

    /// Another choice: the database answers again and Claude is not asked. The page keeps the last answer until then.
    func change(_ edit: (inout DataPlan) -> Void) {
        guard let last = pending ?? answer?.plan else { return }
        var plan = last
        edit(&plan)
        guard plan != last else { return }
        plan.title = plan.plainTitle
        show(plan)
    }

    func show(_ plan: DataPlan, readyMade: Bool = false) {
        guard enforceAccess(), let data else { return }
        defer { pending = plan }
        start(.changing) { store in
            let answer = try await data.run(plan), trend = await store.trend(answer, data)
            try Task.checkCancellation()
            // Together, so a new number never stands over an old picture.
            (store.answer, store.unanswered, store.trend, store.pending) = (answer, nil, trend, nil)
            if readyMade { (store.asked, store.question) = (nil, ""); store.round += 1 }
        }
    }

    /// A chart of the overview, already counted.
    func open(_ ready: DataAnswer) {
        guard enforceAccess(), schema != nil else { return }
        stop()
        (answer, unanswered, asked, question, trend, problem) = (ready, nil, nil, "", nil, nil)
        round += 1
    }

    /// A button can outlive the result it was drawn for.
    func canCopy(_ result: DataAnswer) -> Bool {
        enforceAccess() && answer == result
    }

    func stop() { job?.cancel(); (work, chosen, pending) = (nil, nil, nil) }

    func clear() { stop(); (answer, unanswered, asked, trend, problem, question) = (nil, nil, nil, nil, nil, "") }

    private func choose(_ plan: DataPlan) {
        guard work == .asking, !Task.isCancelled else { return }
        (chosen, work, unanswered) = (plan, .counting, nil)
        round += 1
    }

    /// The number is on the page already; the picture under it follows.
    private func trend(_ answer: DataAnswer, _ data: AskData) async -> DataSeries? {
        guard let found = await data.trend(answer.plan) else { return nil }
        let clock = clock()
        return DataSeries(found.now, before: found.before, named: (DataFormat.period(answer.plan.period, clock), DataFormat.period(answer.plan.compareWith, clock)), clock)
    }

    /// Counts the overview one chart at a time. One that fails or takes too long is left out.
    private func look() {
        looking?.cancel()
        overview = []
        guard let data else { return }
        let plans = starters
        isLooking = true
        looking = Task { [weak self] in
            for plan in plans {
                guard let answer = try? await data.run(plan), !Task.isCancelled else { if Task.isCancelled { return }; continue }
                if !answer.rows.isEmpty { self?.overview.append(answer) }
            }
            self?.isLooking = false
        }
    }

    /// A newer click wins; what an older one brings back is dropped.
    private func start(_ kind: Work, _ body: @escaping @MainActor (DataStore) async throws -> Void) {
        job?.cancel()
        (work, problem, chosen, pending) = (kind, nil, nil, nil)
        job = Task { [weak self] in
            guard let self else { return }
            do { try await body(self) } catch { if !Task.isCancelled { (chosen, pending) = (nil, nil); report(error) } }
            if !Task.isCancelled { work = nil }
        }
    }

    func settle() async { await entering?.value; await looking?.value; await job?.value }

    private func report(_ error: any Error) {
        guard !(error is CancellationError) else { return }
        containerProblem = error as? DataContainerProblem
        problem = error.localizedDescription
    }

    /// For the demo page.
    func fill(address: DataAddress, schema: DataSchema, answer: DataAnswer?, asked: String?, overview: [DataAnswer], trend: DataSeries?, chosen: DataPlan?, rows: @escaping AskData.Rows) {
        (self.address, self.schema, self.answer, self.asked, self.rows, question) = (address, schema, answer, asked, rows, asked ?? "")
        (self.overview, self.trend, self.chosen) = (overview, trend, chosen)
    }
}
