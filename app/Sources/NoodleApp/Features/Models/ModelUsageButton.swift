import SwiftUI
import NoodleCore
import NoodleModels

/// Opens the usage panel beside the model picker in the Chat toolbar, while a model runs.
struct ModelUsageButton: View {
    let store: ModelsPageStore
    let env: AppEnvironment
    @State private var shown = false

    var body: some View {
        Button("Model usage", systemImage: "gauge.with.dots.needle.50percent") { shown.toggle() }
            .labelStyle(.iconOnly).buttonStyle(.iconAction)
            .help("Context, speed and memory for the running model")
            .accessibilityIdentifier("models-usage")
            .popover(isPresented: $shown, arrowEdge: .bottom) { ModelUsageLive(store: store, env: env) }
    }
}

/// Reads pressure, swap and the VM's footprint every 2 s while the panel is open and the main window is on screen;
/// nothing while closed, minimized or hidden.
struct ModelUsageLive: View {
    let store: ModelsPageStore
    let env: AppEnvironment
    @State private var sample: ModelUsage.Sample?
    @State private var agents: [ModelAgentSetup] = []
    @State private var cacheBytes: Int64?

    var body: some View {
        ModelUsagePanel(usage: ModelUsage.make(store: store, sample: env.demo ? .demo : sample, agents: agents, cacheBytes: cacheBytes),
                        freeMemory: canFree ? { await sleepVM() } : nil, freeBlocked: freeBlocked, restart: restart)
            .task(id: env.sync.windowVisible) { await sampleWhileVisible() }
            .task(id: CacheReading(visible: env.sync.windowVisible, status: store.status, metrics: store.generationMetrics)) { await measureCache() }
    }

    /// Starts the same model again, which decides afresh how much fits on the GPU. Nil while it is answering.
    private var restart: (() async -> Void)? {
        guard !env.demo, store.activity == nil, store.status.model != nil else { return nil }
        return { await store.perform(.restart) }
    }

    private var canFree: Bool { env.connection.vmRunningNow && !env.demo }

    /// Free Memory sleeps the VM only while no container runs (`Engine.sleepVMsIfIdle`), so say so up front.
    private var freeBlocked: String? {
        let running = env.containers.runningCount
        guard running > 0 else { return nil }
        return running == 1 ? String(localized: "Stop the running container to sleep the Linux VM.")
            : String(localized: "Stop the \(running) running containers to sleep the Linux VM.")
    }

    /// What a new size reading waits for.
    private struct CacheReading: Equatable {
        var visible: Bool
        var backend: LocalModelBackend?
        var model: String?
        var promptTokens: Int?

        init(visible: Bool, status: LocalModelStatus, metrics: ModelGenerationMetrics?) {
            self.visible = visible
            backend = status.backend
            model = status.model
            promptTokens = metrics?.promptTokens
        }
    }

    /// Walks the cache folder when the panel opens and after a reply, not on the 2 s timer. The runtime writes a chat
    /// out after it has answered, so it looks once more a few seconds later.
    private func measureCache() async {
        guard !env.demo else { cacheBytes = nil; return }
        guard env.sync.windowVisible, store.activity != .prompt else { return }
        let folders = ModelPromptCache.directories(in: env.paths.root.appendingPathComponent("models"))
        for wait in [Duration.zero, .seconds(5)] {
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            // Chats that begin the same share files on disk through hard links.
            let bytes = await Task.detached { folders.reduce(Int64(0)) { $0 + StorageUsage.allocatedBytes(of: $1, linkedOnce: true) } }.value
            guard !Task.isCancelled else { return }
            cacheBytes = bytes
        }
    }

    private func sampleWhileVisible() async {
        guard !env.demo, env.sync.windowVisible else { return }
        if agents.isEmpty { agents = await Task.detached { ModelAgentSetup.installed() }.value }
        var startSwap: UInt64?
        while !Task.isCancelled {
            let swap = ModelMemoryWatchdog.swapUsed()
            let start = startSwap ?? swap
            startSwap = start
            // A scan of every process, so off the main actor.
            let vm = env.connection.vmRunningNow ? await Task.detached { ProcessMemory.vmFootprint() }.value : nil
            sample = ModelUsage.Sample(total: ProcessInfo.processInfo.physicalMemory, vm: vm ?? 0,
                                       pressure: ModelMemoryWatchdog.pressureLevel(), swapGrowth: swap - min(swap, start),
                                       available: ModelMemoryWatchdog.availableMemory())
            try? await Task.sleep(for: .seconds(2), tolerance: .milliseconds(500))
        }
    }

    private func sleepVM() async -> String {
        let socket = DockerSocket(path: env.paths.socket.path)
        let response: (status: Int, body: Data)
        do {
            let r = try await socket.request("POST", "/noodle/vm/sleep", timeout: 30)
            response = (r.status, r.body)
        } catch {
            return String(localized: "Couldn’t reach Noodle: \(error.localizedDescription)")
        }
        guard response.status < 300 else {
            return String(localized: "Couldn’t sleep the VM: \(DockerSocket.errorMessage(response.body))")
        }
        let slept = ((try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any])?["slept"] as? Bool ?? false
        await env.sync.refreshNow()
        if slept { return String(localized: "The Linux VM is asleep.") }
        // `VMController.sleepIfIdle`: a container started meanwhile, the VM is already asleep, or it is mid-operation.
        if let freeBlocked { return freeBlocked }
        return env.connection.vmRunningNow ? String(localized: "The Linux VM is busy. Try again in a moment.")
            : String(localized: "The Linux VM is already asleep.")
    }
}

extension ModelUsage {
    /// One reading of the Mac: its memory, the VM helper's footprint, pressure, and swap added since the panel opened.
    struct Sample: Equatable {
        var total: UInt64
        var vm: UInt64
        var pressure: Int32
        var swapGrowth: UInt64
        var available: UInt64?

        /// Fixed numbers for demo captures.
        static let demo = Sample(total: HostStats.demo.memoryTotal, vm: 2_254_857_830, pressure: 1, swapGrowth: 0, available: 9 << 30)
    }

    /// `sample` is nil until the first reading, and the memory row waits for it instead of showing made-up figures.
    @MainActor static func make(store: ModelsPageStore, sample: Sample?, agents: [ModelAgentSetup], cacheBytes: Int64? = nil) -> ModelUsage {
        let status = store.status
        let metrics = store.generationMetrics
        let used = metrics.flatMap { m in m.contextTokens ?? m.promptTokens.map { $0 + (m.outputTokens ?? 0) } }
        return ModelUsage(
            context: context(used: used, limit: store.contextLimit, agentPrompt: agentPrompt(agents)),
            speed: speed(metrics),
            cache: cache(metrics, diskBytes: cacheBytes),
            gpu: gpu(cpuMoELayers: status.cpuMoELayers, expertLayers: status.expertLayers),
            gpuShortfall: status.phase == .ready ? gpuShortfall(need: status.allOnGPUBytes, available: sample?.available) : nil,
            memory: sample.map {
                Memory(total: $0.total, model: status.phase == .ready ? store.residentBytes ?? 0 : 0,
                       vm: $0.vm, pressure: $0.pressure, swapGrowth: $0.swapGrowth)
            })
    }
}

extension ModelsPageStore {
    /// The chat's effective window: its own history limit when set, never above the running model's window.
    var contextLimit: Int? {
        [chat.current?.settings?.contextLength, status.contextTokens ?? inputSupport.contextLength].compactMap { $0 }.min()
    }
}

extension ModelAgentSetup {
    /// Agents set up for this server; reads a small file each, so callers keep it off the main actor.
    nonisolated static func installed() -> [ModelAgentSetup] { allCases.filter { $0.isInstalled() } }
}
