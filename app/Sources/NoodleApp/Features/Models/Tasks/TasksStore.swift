import Foundation
import NoodleAgent
import NoodleCore
import NoodleModels
import Observation

/// Claude Code and Codex tasks on a copy of a folder: one at a time, each with its record in `agent-runs`.
@MainActor @Observable
final class TasksStore {
    enum Work: Equatable { case settingUp, running }

    private static var live: TasksStore?
    /// Closing the window must not end the app while it runs a task or sets up.
    static var isWorking: Bool { live?.work != nil }
    static func shared(demo: Bool) -> TasksStore {
        if demo { return TasksDemo.store }
        if let live { return live }
        let made = TasksStore(root: NoodlePaths.resolve().root)
        live = made
        return made
    }

    var tasks: [AgentRunMeta] = []
    private(set) var work: Work?
    /// The task this window started, once it has an id.
    private(set) var current: String?
    private(set) var settingUp = AgentProgram.claude
    var log: [String] = []
    var problem: String?
    /// A task that ended before it had a record, so that New Task opens with it again.
    private(set) var unstarted: TaskDraft?
    /// nil until checked.
    var sandboxes: Set<AgentProgram>?
    var hasSandbox: Bool? { sandboxes.map { !$0.isEmpty } }
    private(set) var keys: Set<AgentProgram> = []
    var localModels: [LocalModel]?   // chat models on this Mac a task can use; nil until asked
    /// Sites allowed since, by folder.
    private var allowed: [String: [String]] = [:]
    /// A task this app did not start is running: from Terminal, or from before the app was reopened.
    private(set) var isBusyElsewhere = false
    let demo: Bool

    @ObservationIgnored private(set) var job: Task<Void, Never>?
    @ObservationIgnored let store: AgentRunStore
    @ObservationIgnored let sites: AgentAllowedSites
    @ObservationIgnored private let command: TaskCommand
    @ObservationIgnored private let secrets: ToolServerSecrets
    nonisolated static func keyID(_ agent: AgentProgram) -> UUID {
        UUID(uuid: (0x4E, 0x6F, 0x6F, 0x64, 0x6C, 0x65, 0x4B, 0x65, 0x80, 0, 0, 0, 0, 0, 0, agent == .claude ? 1 : 2))
    }

    init(root: URL, command: TaskCommand = .live, secrets: ToolServerSecrets = .keychain, demo: Bool = false) {
        store = AgentRunStore(noodleRoot: root)
        sites = AgentAllowedSites(noodleRoot: root)
        self.command = command
        self.secrets = secrets
        self.demo = demo
        keys = Set(AgentProgram.allCases.filter { demo && $0 == .claude || !demo && secrets.load(Self.keyID($0))["key"] != nil })
    }

    func refresh() async {
        guard !demo else { return }
        let store = store, sites = sites
        let (all, known, busy) = await Task.detached(priority: .userInitiated) { () -> ([AgentRunMeta], [String: [String]], Bool) in
            let all = store.list()
            let folders = Set(all.filter { !$0.blockedEgress.isEmpty }.map(\.folder))
            let known = Dictionary(uniqueKeysWithValues: folders.map { ($0, (try? sites.hosts(for: URL(fileURLWithPath: $0))) ?? []) })
            // Only a running task holds the lock. Taking it for a moment is cheap, and only done when a record claims to run.
            guard all.contains(where: { $0.status == .running }) else { return (all, known, false) }
            guard let lock = try? store.lock() else { return (all, known, true) }
            lock.release()
            return (all, known, false)
        }.value
        (tasks, allowed, isBusyElsewhere) = (all, known, busy && work == nil)
        // Not every few seconds while a task runs, only because one of them was never wanted.
        if hasSandbox != true || !needsWatching && sandboxes?.count != AgentProgram.allCases.count { await askForSandboxes() }
    }

    /// A cancelled question to the engine has no answer, and Stop or leaving the page cancels. So it is asked in a job of its own.
    private func askForSandboxes() async { sandboxes = await Task { [command] in await command.sandboxes() }.value }

    /// One task runs at a time, so of the records that say "running" only the newest can be true.
    func isRunning(_ task: AgentRunMeta) -> Bool {
        guard task.status == .running else { return false }
        return task.id == current || isBusyElsewhere && task.id == tasks.first { $0.status == .running }?.id
    }

    /// Whether the page has to look for a task's end.
    var needsWatching: Bool { isBusyElsewhere || current != nil }

    func loadModels() async {
        guard !demo, let all = await command.models() else { return }
        localModels = all.filter { $0.installed && $0.kind == .chat && $0.source == nil && $0.unsupported == nil }
    }

    /// Key by key, so an empty field never deletes a saved one.
    func saveKey(_ text: String, for agent: AgentProgram = .claude) throws {
        guard let key = try? AgentAPIKey(validating: text), !key.isForeign(to: agent) else { throw TaskKeyError(agent: agent) }
        try secrets.save(Self.keyID(agent), ["key": text.trimmingCharacters(in: .whitespacesAndNewlines)])
        keys.insert(agent)
    }

    func forgetKey(for agent: AgentProgram = .claude) {
        do { try secrets.save(Self.keyID(agent), [:]); keys.remove(agent) } catch { problem = error.localizedDescription }
    }

    /// What New Task opens with: what was not started yet, or a task for an agent that is set up.
    /// Someone whose earlier tasks were Claude's has only an older Claude Code, and is not moved to OpenAI.
    var nextDraft: TaskDraft { unstarted ?? TaskDraft(model: sandboxes == [.codex] && tasks.allSatisfy { AgentProgram(model: $0.model) == .codex } ? AgentSandbox.codexModels[1] : AgentSandbox.defaultModel) }

    /// After a setup from New Task: what was written there, once its agent is ready.
    var draftAfterSetup: TaskDraft? { unstarted.flatMap { sandboxes?.contains($0.agent) == true ? $0 : nil } }

    /// Builds the agent's sandbox image, once per version. `draft` is what New Task held; it opens with it again.
    func setUp(_ agent: AgentProgram = .claude, keeping draft: TaskDraft? = nil) {
        guard work == nil, !demo else { return }
        if let draft { unstarted = draft }
        settingUp = agent
        begin(.settingUp, ["agent", "build"] + (agent == .codex ? ["--codex"] : []), agent: agent)
    }

    func start(_ draft: TaskDraft) {
        guard work == nil, !demo else { return }
        unstarted = draft
        let agent = draft.agent
        guard !draft.isLocal else { return begin(.running, draft.arguments, agent: agent) }
        // Without it the command would look for another key, and spend that one.
        guard let key = secrets.load(Self.keyID(agent))["key"], !key.isEmpty else {
            keys.remove(agent)
            problem = String(localized: "Your \(agent.company) API key could not be read from the Keychain. Open New Task and enter it again.")
            return
        }
        begin(.running, draft.arguments, agent: agent, environment: [agent.keyVariable: key, "NOODLE_AGENT_KEY_COMMAND": ""])
    }

    private func begin(_ kind: Work, _ arguments: [String], agent: AgentProgram, environment: [String: String] = [:]) {
        guard work == nil, !demo else { return }
        (work, current, log, problem) = (kind, nil, [], nil)
        job = Task { [weak self, command] in
            let result = await command.run(arguments, environment) { line in Task { @MainActor in self?.heard(line) } }
            guard let self else { return }
            let known = current
            // A task with a record says there how it ended.
            if result.code != 0, result.code != 130, !Task.isCancelled, known == nil { problem = Self.reason(result.output) }
            if known == nil { await askForSandboxes() }
            if kind == .running, problem != nil, let sandboxes, !sandboxes.contains(agent) {
                problem = sandboxes.isEmpty ? String(localized: "Tasks has to be set up first. Press Set Up, then New Task: what you wrote is still there.")
                    : String(localized: "\(agent.name) has to be set up first. Press New Task: what you wrote is still there.")
            }
            (work, current, job) = (nil, nil, nil)
            await refresh()
        }
    }

    /// The command's own last sentence, without its name in front.
    private static func reason(_ output: String) -> String {
        let last = output.split(separator: "\n").last.map(String.init) ?? ""
        let text = event(last) ?? last
        return text.isEmpty ? String(localized: "The task could not start.") : text.replacingOccurrences(of: "noodle: ", with: "")
    }

    private static func event(_ line: String) -> String? {
        (try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: String])?["text"]
    }

    private func heard(_ line: String) {
        let text = AgentEvent.printable(Self.event(line) ?? line)
        guard !text.isEmpty else { return }
        if work == .running, current == nil, let match = text.firstMatch(of: /^run ([0-9]{8}-[0-9]{6}-[0-9a-f]{4}): copying/) {
            (current, unstarted) = (String(match.1), nil)
            Task { await refresh() }
        }
        log = (log + [text.replacing(/^run [0-9a-f-]+:\s/, with: "")]).suffix(400)
    }

    func stop() { job?.cancel() }

    func allow(_ site: String, for task: AgentRunMeta) {
        let folder = URL(fileURLWithPath: task.folder)
        do { try sites.allow(site, for: folder); allowed[task.folder] = try sites.hosts(for: folder) } catch { problem = error.localizedDescription }
    }

    /// Sites the task was refused that can be allowed and are not yet.
    func refused(_ task: AgentRunMeta) -> [String] {
        AgentAllowedSites.offers(task.blockedEgress, allowed: task.allowHosts + (allowed[task.folder] ?? [])).sites
            .filter { !AgentProgram(model: task.model).isOwnSite($0) }
    }
}
