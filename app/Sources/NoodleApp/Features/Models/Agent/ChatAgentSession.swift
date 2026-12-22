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
    private(set) var internet = false
    /// Secret-looking files were included in this copy, because the person asked.
    private(set) var includesSecrets = false
    /// A limit that was hit, in plain words; cleared when the next message starts.
    var notice: String?
    var changes: [ChatAgentChange] = []
    /// The copy could not be read after a reply, so what changed is unknown.
    var changesUnknown = false
    /// Paths the person left out of Apply.
    var excluded: Set<String> = []
    var report: ChatAgentApplyReport?
    var pending: ChatAgentPending?

    let limits: ChatAgentLimits
    let container: any ChatAgentContainer
    let root: URL
    /// Folders the agent may never copy: Noodle's own data.
    let protected: [URL]
    @ObservationIgnored var containerID: String?
    @ObservationIgnored var workspace: ChatAgentWorkspace?
    @ObservationIgnored var steps = 0
    @ObservationIgnored var decision: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var session = UUID().uuidString
    @ObservationIgnored private var quitObserver: NSObjectProtocol?

    init(container: any ChatAgentContainer = DockerChatAgentContainer(), limits: ChatAgentLimits = .init(),
         root: URL = NoodlePaths.resolve().root.appendingPathComponent("agent-chats", isDirectory: true),
         protected: [URL] = [NoodlePaths.resolve().root]) {
        self.container = container
        self.limits = limits
        self.root = root
        self.protected = protected
    }

    func isOn(for conversation: UUID?) -> Bool { conversation != nil && conversation == conversationID && phase != .off }

    /// At launch: removes containers and copies a crash or force quit left behind.
    func sweepLeftovers() {
        let (container, root) = (container, root)
        Task.detached(priority: .utility) {
            await container.sweep()
            try? FileManager.default.removeItem(at: root)
        }
    }

    /// Copies `folder` and starts the container. Ends any other chat's session first: one container at a time.
    func start(folder: URL, conversation: UUID, internet: Bool = false, includeSecrets: Bool = false) async {
        await end()
        self.folder = folder
        self.internet = internet
        includesSecrets = includeSecrets
        conversationID = conversation
        phase = .starting
        session = UUID().uuidString
        let (root, session, protected) = (root, session, protected)
        do {
            await container.sweep()
            // Earlier copies belong to sessions that ended with the app; nothing else lives here.
            try? FileManager.default.removeItem(at: root)
            workspace = try await Task.detached {
                try ChatAgentWorkspace.prepare(source: folder, root: root, session: session, protected: protected, includeSecrets: includeSecrets)
            }.value
            try await boot()
            watchQuit()
        } catch {
            workspace?.remove()
            workspace = nil
            phase = .failed(String(localized: "Agent could not start: \(error.localizedDescription)"))
        }
    }

    private func boot() async throws {
        guard let work = workspace?.work else { return }
        containerID = try await container.start(work: work, internet: internet, session: session)
        phase = .ready
    }

    /// Internet is fixed when a container is made, so changing it swaps the container. Files in the copy stay.
    /// If the old container cannot be removed, nothing changes: two containers must never share the copy.
    func setInternet(_ on: Bool) async {
        guard on != internet else { return }
        guard phase == .ready, let id = containerID else { internet = on; return }
        do {
            try await container.remove(id)
        } catch {
            notice = String(localized: "Internet was not changed: the old container could not be removed (\(error.localizedDescription)).")
            return
        }
        internet = on
        containerID = nil
        phase = .starting
        do { try await boot() } catch { phase = .failed(String(localized: "Agent could not restart: \(error.localizedDescription)")) }
    }

    /// Turns Agent off: removes the container and the copy. Unapplied changes go with it, and internet goes back off.
    func end() async {
        decide(false)
        if let id = containerID { try? await container.remove(id) }
        containerID = nil
        workspace?.remove()
        workspace = nil
        changes = []
        changesUnknown = false
        excluded = []
        report = nil
        notice = nil
        internet = false
        phase = .off
        conversationID = nil
    }

    func beginTurn() { steps = 0; notice = nil; report = nil }

    func decide(_ allow: Bool) {
        pending = nil
        decision?.resume(returning: allow)
        decision = nil
    }

    /// The app is quitting: remove the container before the process goes, waiting at most 3 seconds.
    private func watchQuit() {
        guard quitObserver == nil else { return }
        quitObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let id = self.containerID else { return }
                let container = self.container
                let done = DispatchSemaphore(value: 0)
                Task.detached { try? await container.remove(id); done.signal() }
                _ = done.wait(timeout: .now() + 3)
                self.workspace?.remove()
            }
        }
    }
}
