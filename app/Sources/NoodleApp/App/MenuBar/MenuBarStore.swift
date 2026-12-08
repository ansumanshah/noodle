import Foundation
import AppKit
import Observation
import NoodleCore
import NoodleModels

/// Menu bar data that the window stores do not hold. Everything is read when the menu opens: no timer, no polling.
@MainActor @Observable
final class MenuBarStore {
    static let shared = MenuBarStore()
    private(set) var machines: [LinuxMachine] = []
    /// The model runner, read with `noodle model status`. Nil until the first opening.
    private(set) var modelStatus: LocalModelStatus?
    /// Weight size of the running model, the panel's memory figure.
    private(set) var modelBytes: UInt64?
    /// The catalog name ("Gemma 4 E2B") of the running model, so the panel matches the rest of the app.
    private(set) var modelName: String?
    /// The Models store, once the user starts or asks. Never made just by opening the panel.
    private(set) var activeStore: ModelsPageStore?
    private(set) var asked = false
    private(set) var asking = false
    private(set) var starting = false
    private(set) var note: String?
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var lastRefresh = Date.distantPast

    /// Containers, VM resources and the machine list, once per opening.
    func refresh(env: AppEnvironment) async {
        guard !refreshing, Date().timeIntervalSince(lastRefresh) > 1, env.connection.transition == nil else { return }
        refreshing = true
        defer { refreshing = false; lastRefresh = Date() }
        async let list = loadMachines(demo: env.demo)
        async let model = loadModelStatus(demo: env.demo)
        env.runnerRepos.reload(env: env)
        do {
            try await env.service.ping()
            async let readiness: Void = env.sync.refreshVMReadiness()
            try await env.containers.refresh()
            if !env.connection.isUp { env.connection.phase = .up }
            await readiness
        } catch {
            let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            if env.connection.isUp || env.connection.phase == .connecting { env.connection.phase = .down(text) }
        }
        let fresh = await list
        if fresh != machines { machines = fresh }
        let status = await model
        if status != modelStatus { modelStatus = status }
        let entry = await loadModel(status, demo: env.demo)
        modelBytes = entry?.bytes ?? (status?.phase == .ready ? modelBytes : nil)
        modelName = entry?.name
    }

    private func loadModelStatus(demo: Bool) async -> LocalModelStatus? {
        if demo { return ModelsPage.existingStore(demo: true)?.status }
        return await LocalModelStatus.loadFromCLI() ?? modelStatus
    }

    private func loadModel(_ status: LocalModelStatus?, demo: Bool) async -> LocalModel? {
        guard status?.phase == .ready, let id = status?.model else { return nil }
        if demo { return ModelsPage.existingStore(demo: true)?.models.first { $0.id == id } }
        let result = await CLI.run(["model", "catalog", "--json"], timeout: 5)
        guard result.code == 0, let models = try? JSONDecoder().decode([LocalModel].self, from: Data(result.output.utf8)) else { return nil }
        return models.first { $0.id == id }
    }

    /// Test and render hook: shows a model state without a runner.
    func show(status: LocalModelStatus?, bytes: UInt64?, store: ModelsPageStore?, asked: Bool) {
        modelStatus = status; modelBytes = bytes; activeStore = store; self.asked = asked
        modelName = store?.models.first { $0.id == status?.model }?.name
    }

    private func modelsStore(_ env: AppEnvironment) -> ModelsPageStore {
        let store = activeStore ?? ModelsPage.sharedStore(demo: env.demo)
        activeStore = store
        return store
    }

    func start(env: AppEnvironment) async {
        guard !starting else { return }
        starting = true; note = nil
        defer { starting = false }
        let store = modelsStore(env)
        await store.refresh()
        guard let model = store.selectedModel, model.installed else {
            note = String(localized: "No model is installed. Open Noodle, go to Models and download one."); return
        }
        await store.perform(.start(model.id))
        modelStatus = store.status
        modelBytes = model.bytes
    }

    func stop(env: AppEnvironment) async {
        let store = modelsStore(env)
        await store.perform(.stop)
        modelStatus = store.status
        modelBytes = nil
    }

    /// Return in the Ask field: starts the default model when none runs, then streams the answer into the panel.
    func ask(_ text: String, env: AppEnvironment) async {
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !asking else { return }
        asking = true; note = nil
        defer { asking = false }
        if modelStatus?.phase != .ready { await start(env: env) }
        let store = modelsStore(env)
        guard store.status.phase == .ready || env.demo else { return }
        asked = true
        await store.test(question)
    }

    /// The chat is already saved by the store; flush it so the full app, which may be a fresh process, reads it.
    func openInChat(env: AppEnvironment) {
        activeStore?.chat.flush()
        env.showMainWindow(.route(.chat))
    }

    private func loadMachines(demo: Bool) async -> [LinuxMachine] {
        if demo { return DemoFlags.empty ? [] : DemoLinuxMachines.items }
        let result = await CLI.run(["machine", "list", "--json"], timeout: 5)
        guard result.code == 0, let data = result.output.data(using: .utf8),
              let list = try? JSONDecoder().decode([LinuxMachine].self, from: data) else { return machines }
        return list
    }

    /// Refreshes when the panel becomes the key window. Event driven: nothing runs while it is closed.
    func watchOpenings(env: AppEnvironment) async {
        for await note in NotificationCenter.default.notifications(named: NSWindow.didBecomeKeyNotification) {
            guard note.object is NSPanel else { continue }
            await refresh(env: env)
        }
    }
}

extension LocalModelStatus {
    /// `noodle model status --json`, read without creating the Models store. Nil when the CLI fails or is missing.
    /// The menu bar and the status footer share it.
    static func loadFromCLI() async -> LocalModelStatus? {
        let result = await CLI.run(["model", "status", "--json"], timeout: 5)
        guard result.code == 0 else { return nil }
        return try? JSONDecoder().decode(LocalModelStatus.self, from: Data(result.output.utf8))
    }
}
