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
    }

    private func loadModelStatus(demo: Bool) async -> LocalModelStatus? {
        if demo { return ModelsPage.existingStore(demo: true)?.status }
        return await LocalModelStatus.loadFromCLI() ?? modelStatus
    }

    private func loadMachines(demo: Bool) async -> [LinuxMachine] {
        if demo { return DemoFlags.empty ? [] : DemoLinuxMachines.items }
        let result = await CLI.run(["machine", "list", "--json"], timeout: 5)
        guard result.code == 0, let data = result.output.data(using: .utf8),
              let list = try? JSONDecoder().decode([LinuxMachine].self, from: data) else { return machines }
        return list
    }

    /// Watches for the menu bar menu opening. Idle between openings.
    func watchOpenings(env: AppEnvironment) async {
        for await note in NotificationCenter.default.notifications(named: NSMenu.didBeginTrackingNotification) {
            let menu = note.object as? NSMenu
            guard Relaunch.isMenuBarOnly || menu?.items.contains(where: { $0.title == "Open Noodle" }) == true else { continue }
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
