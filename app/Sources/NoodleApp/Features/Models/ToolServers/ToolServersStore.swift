import Foundation
import NoodleCore
import Observation

/// Every tool server the person added: what it is, whether it runs, its last lines, and calls to its tools.
/// A server starts with the first call that needs it and stops five minutes after the last one.
@MainActor @Observable
final class ToolServersStore {
    enum Phase: Equatable {
        case stopped, starting, running
        case downloading(String)
        case failed(String)
        var isBusy: Bool { switch self { case .starting, .downloading: true; default: false } }
    }

    private static var live: ToolServersStore?
    static func shared(demo: Bool) -> ToolServersStore {
        if demo { return ToolServersDemo.store }
        if let live { return live }
        let store = ToolServersStore(home: NoodlePaths.resolve().root)
        live = store
        return store
    }

    static let maximumLogLines = 400
    private(set) var servers: [ToolServer] = []
    var phases: [UUID: Phase] = [:]
    var logs: [UUID: [String]] = [:]
    /// The saved list could not be read or written.
    var problem: String?

    let demo: Bool
    let secrets: ToolServerSecrets
    let rules: ToolRules
    @ObservationIgnored let idle: Duration
    @ObservationIgnored let runner: any ToolServerRunner
    @ObservationIgnored private let file: URL?
    /// Why the saved list could not be read. Dismissing the banner does not make it safe to write over.
    @ObservationIgnored private var unreadable: String?
    /// The Keychain values of running servers, to keep them out of everything a server prints.
    @ObservationIgnored var values: [UUID: [String: String]] = [:]
    @ObservationIgnored var printed: [UUID: LineQueue] = [:]
    @ObservationIgnored var connections: [UUID: MCPConnection] = [:]
    @ObservationIgnored var opening: [UUID: Task<MCPConnection, Error>] = [:]
    @ObservationIgnored var calls: [UUID: Int] = [:]
    @ObservationIgnored var idleStops: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored var quitObserver: NSObjectProtocol?

    init(home: URL?, runner: any ToolServerRunner = DockerToolServerRunner(), secrets: ToolServerSecrets = .keychain,
         idle: Duration = .seconds(300), demo: Bool = false, servers: [ToolServer] = [],
         phases: [UUID: Phase] = [:], logs: [UUID: [String]] = [:], rules: [ToolRule] = []) {
        file = home?.appendingPathComponent("models/tools.json")
        self.runner = runner
        self.secrets = secrets
        self.idle = idle
        self.demo = demo
        self.servers = servers
        self.phases = phases
        self.logs = logs
        self.rules = ToolRules(home: home, rules: rules)
        load()
    }

    func phase(_ id: UUID) -> Phase { phases[id] ?? .stopped }
    func server(_ id: UUID?) -> ToolServer? { servers.first { $0.id == id } }

    // MARK: - The list

    private func load() {
        guard let file, FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            try ModelChatPersistence.validate(file)
            servers = try JSONDecoder().decode([ToolServer].self, from: Data(contentsOf: file))
        } catch {
            problem = String(localized: "The saved tools could not be read (\(error.localizedDescription)). They are still in \(file.path).")
            unreadable = problem
        }
    }

    /// A list that could not be read is never written over.
    private func save() {
        guard let file else { return }
        if let unreadable { problem = unreadable; return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do { try ModelChatPersistence.write(encoder.encode(servers), to: file) } catch {
            problem = String(localized: "The tools could not be saved (\(error.localizedDescription)).")
        }
    }

    /// Adds a server, or replaces the one with the same id after an edit, and starts it once to learn its tools.
    func put(_ draft: ToolServerDraft) async {
        var server = draft.server
        server.name = freeName(server.name, for: server.id)
        do { try secrets.save(server.id, draft.values) } catch { problem = error.localizedDescription; return }
        if let index = servers.firstIndex(where: { $0.id == server.id }) {
            // A different program is a different thing to trust.
            if !servers[index].sameProgram(as: server) { rules.remove { if case .tool(server.id, _) = $0.action { $0.answer == .allow } else { false } } }
            // The same package is still in the volume; anything else is downloaded again.
            server.downloaded = servers[index].downloaded && servers[index].source == server.source && servers[index].command == server.command
            servers[index] = server
            save()
            // After the list changed: a chat that calls in the meantime already gets the new setup.
            await stop(server.id)
        } else {
            servers.append(server)
            save()
        }
        await start(server.id)
    }

    private func freeName(_ name: String, for id: UUID) -> String {
        let taken = Set(servers.filter { $0.id != id }.map { $0.name.lowercased() })
        let base = name.isEmpty ? String(localized: "tools") : name
        return taken.contains(base.lowercased()) ? (2...).lazy.map { "\(base) \($0)" }.first { !taken.contains($0.lowercased()) } ?? base : base
    }

    func change(_ id: UUID, _ edit: (inout ToolServer) -> Void) {
        guard let index = servers.firstIndex(where: { $0.id == id }) else { return }
        edit(&servers[index])
        save()
    }

    func remove(_ id: UUID) async {
        guard let server = server(id) else { return }
        servers.removeAll { $0.id == id }
        save()
        rules.remove { if case .tool(id, _) = $0.action { true } else { false } }
        try? secrets.save(id, [:])
        await stop(id)
        (phases[id], logs[id], values[id], printed[id]) = (nil, nil, nil, nil)
        if !demo { await runner.forget(server) }
    }
}
