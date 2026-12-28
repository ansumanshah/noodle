import AppKit
import Foundation
import NoodleCore
import NoodleModels
import Observation

/// A step waiting for the person's answer.
struct ChatAgentPending: Identifiable, Equatable {
    let id = UUID()
    let action: ChatAgentAction
    /// The whole command with invisible characters written out, or a diff for a write.
    let detail: String
    /// Hidden lines, length or invisible characters, said before Allow.
    var warnings: [String] = []
    /// What "Always" would allow in this folder; nil when no rule can cover it.
    var always: ToolRule.Action?
    var lines: Int { detail.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count }
}

/// One chat's agent: its container, the folder copy, approvals, limits and the review at the end.
@MainActor @Observable
final class ChatAgentSession {
    enum Phase: Equatable { case off, starting, ready, failed(String) }

    var phase = Phase.off
    private(set) var conversationID: UUID?
    private(set) var folder: URL?
    var level = ChatAgentApproval.writes
    /// The toolchain and memory stay for the next folder; internet goes back off with every session.
    var setup = ChatAgentSetup()
    /// Secret-looking files were included in this copy, because the person asked.
    private(set) var includesSecrets = false
    /// The image that is coming down right now.
    var downloading: ChatAgentToolchain?
    /// Toolchains that need no download.
    var installed: Set<ChatAgentToolchain> = []
    /// A limit that was hit, in plain words; cleared when the next message starts.
    var notice: String?
    var changes: [ChatAgentChange] = []
    /// The copy could not be read after a reply, so what changed is unknown.
    var changesUnknown = false
    /// Paths the person left out of Apply.
    var excluded: Set<String> = []
    var report: ChatAgentApplyReport?
    /// Every Apply that can still be undone, newest first, from any chat.
    private(set) var applied: [ChatAgentApplied] = []
    /// Apply, Undo or Apply Again while it changes the person's folder. One at a time; turning Agent off waits for it.
    private var folderWork: Task<Void, Never>?
    var changingFolder: Bool { folderWork != nil }
    var pending: ChatAgentPending?

    let limits: ChatAgentLimits
    let container: any ChatAgentContainer
    let root: URL
    /// Folders the agent may never copy: Noodle's own data.
    let protected: [URL]
    /// Beside `root`, which is emptied at every start; old versions must outlive the session.
    let undo: ChatAgentUndoStore
    /// Tests replace this, so nothing lands in the real Trash.
    @ObservationIgnored var trash = ChatAgentWorkspace.moveToTrash
    var containerID: String?
    @ObservationIgnored var attempt = UUID()
    /// The setup of the container that still runs while its replacement downloads.
    @ObservationIgnored var beforeChange: ChatAgentSetup?
    var workspace: ChatAgentWorkspace?
    @ObservationIgnored var steps = 0
    @ObservationIgnored var decision: CheckedContinuation<ModelToolApproval.Decision, Never>?
    /// The remembered answers. nil in tests and previews.
    @ObservationIgnored var rules: ToolRules?
    @ObservationIgnored var session = UUID().uuidString
    @ObservationIgnored private var quitObserver: NSObjectProtocol?

    init(container: any ChatAgentContainer = DockerChatAgentContainer(), limits: ChatAgentLimits = .init(),
         root: URL = NoodlePaths.resolve().root.appendingPathComponent("agent-chats", isDirectory: true),
         protected: [URL] = [NoodlePaths.resolve().root]) {
        self.container = container
        self.limits = limits
        self.root = root
        self.protected = protected
        undo = ChatAgentUndoStore(root: root.deletingLastPathComponent().appendingPathComponent("agent-undo", isDirectory: true))
    }

    func loadApplied() async {
        let undo = undo
        applied = await Task.detached(priority: .utility) { undo.list() }.value
    }

    /// nil when another change is still running.
    func changeFolder<Result: Sendable>(_ work: @escaping @Sendable () -> Result) async -> Result? {
        guard folderWork == nil else { return nil }
        let task = Task.detached { work() }
        folderWork = Task { _ = await task.value }
        defer { folderWork = nil }
        return await task.value
    }

    func isOn(for conversation: UUID?) -> Bool { conversation != nil && conversation == conversationID && phase != .off }

    /// At launch: removes containers and copies a crash or force quit left behind, and old versions past their time.
    func sweepLeftovers() {
        let (container, root, undo) = (container, root, undo)
        Task.detached(priority: .utility) {
            undo.prune()
            await container.sweep()
            try? FileManager.default.removeItem(at: root)
        }
    }

    /// Copies `folder` and starts the container. Ends any other chat's session first: one container at a time.
    func start(folder: URL, conversation: UUID, internet: Bool = false, includeSecrets: Bool = false) async {
        await end()
        self.folder = folder
        setup.internet = internet
        includesSecrets = includeSecrets
        conversationID = conversation
        phase = .starting
        session = UUID().uuidString
        attempt = UUID()
        let (root, session, protected, undo, trash, current) = (root, session, protected, undo, trash, attempt)
        do {
            await container.sweep()
            guard attempt == current else { return }
            // Earlier copies belong to sessions that ended with the app; nothing else lives here.
            try? FileManager.default.removeItem(at: root)
            let copy = try await Task.detached {
                var copy = try ChatAgentWorkspace.prepare(source: folder, root: root, session: session, undo: undo,
                                                          protected: protected, includeSecrets: includeSecrets)
                copy.trash = trash
                return copy
            }.value
            guard attempt == current else { copy.remove(); return }
            workspace = copy
            watchQuit()
            try await boot()
        } catch {
            guard attempt == current else { return }
            workspace?.remove()
            workspace = nil
            phase = .failed(String(localized: "Agent could not start: \(error.localizedDescription)"))
        }
    }

    /// Turns Agent off: removes the container and the copy. Unapplied changes go with it, and internet goes back off.
    /// The session is off before anything here waits for the engine, so a newer one can start meanwhile.
    func end() async {
        await folderWork?.value
        attempt = UUID()
        decide(false)
        let (id, copy) = (containerID, workspace)
        (containerID, workspace, downloading, beforeChange) = (nil, nil, nil, nil)
        changes = []
        changesUnknown = false
        excluded = []
        report = nil
        notice = nil
        setup.internet = false
        phase = .off
        conversationID = nil
        if let id { try? await container.remove(id) }
        copy?.remove()
    }

    func beginTurn() { steps = 0; notice = nil; report = nil }

    func decide(_ allow: Bool) { decide(allow ? .once : .deny) }

    func decide(_ answer: ModelToolApproval.Decision) {
        pending = nil
        decision?.resume(returning: answer)
        decision = nil
    }

    /// The app is quitting: remove the container before the process goes, waiting at most 3 seconds.
    private func watchQuit() {
        guard quitObserver == nil else { return }
        quitObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.phase != .off else { return }
                let id = self.containerID
                let container = self.container
                let done = DispatchSemaphore(value: 0)
                Task.detached {
                    // One that is being made has no id yet; it is found by its label.
                    if let id { try? await container.remove(id) } else { await container.sweep() }
                    done.signal()
                }
                _ = done.wait(timeout: .now() + 3)
                self.workspace?.remove()
            }
        }
    }
}
