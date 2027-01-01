import AppKit
import NoodleCore
import NoodleModels
import SwiftUI

/// What Free Memory would give back, as `noodle memory reclaim --dry-run --json` prints it, and the apps using the most.
struct FreeMemoryPlan: Decodable, Equatable {
    struct App: Equatable, Identifiable {
        var id: Int32
        var name: String
        var bytes: UInt64
    }

    var model: String?
    var modelBytes: UInt64?
    var modelBusy = false
    var modelPinned = false
    var vmBytes: UInt64?
    var containers: [String] = []
    var containerIDs: [String] = []
    var apps: [App] = []

    private enum CodingKeys: String, CodingKey { case model, modelBytes, modelBusy, modelPinned, vmBytes, containers, containerIDs }

    /// The panel says so before it is pressed, and nothing else is unloaded.
    var unloadsModel: Bool { model != nil && !modelBusy && !modelPinned }
    /// Names the model, so one loaded after the person agreed stays.
    var modelArguments: [String] { if let model, unloadsModel { ["--only-model", model] } else { ["--keep-model"] } }
    /// Freed without stopping anything in use.
    var now: UInt64 { (modelBusy || modelPinned ? 0 : modelBytes ?? 0) + (containers.isEmpty ? vmBytes ?? 0 : 0) }
    /// Freed when the running containers are stopped too; 0 when none keeps the VM awake.
    var withContainers: UInt64 { containers.isEmpty || vmBytes == nil ? 0 : now + (vmBytes ?? 0) }

    /// Apps worth naming: 300 MB and up, biggest first, never Noodle itself.
    static func biggest(_ apps: [App], limit: Int = 5) -> [App] {
        Array(apps.filter { $0.bytes >= 300 << 20 }.sorted { $0.bytes > $1.bytes }.prefix(limit))
    }

    static let demo = FreeMemoryPlan(model: "gemma4", modelBytes: 3_650_000_000, vmBytes: 1_395_864_371, containers: ["web", "postgres"],
                                     apps: [App(id: 1, name: "Safari", bytes: 2_147_483_648), App(id: 2, name: "Xcode", bytes: 1_503_238_553)])
}

/// Reads the plan when the footer's memory popover opens and after each action, then every 5 s while it stays open.
struct FreeMemoryLive: View {
    let env: AppEnvironment
    let total: UInt64
    let used: UInt64
    @State private var plan: FreeMemoryPlan?
    @State private var failed = false

    var body: some View {
        FreeMemoryPanel(plan: env.demo ? .demo : plan, failed: failed, total: total, used: used, free: free)
            .task {
                guard !env.demo else { return }
                while !Task.isCancelled {
                    await read()
                    try? await Task.sleep(for: .seconds(5))
                }
            }
    }

    private func read() async {
        let result = await CLI.run(["memory", "reclaim", "--dry-run", "--json"], timeout: 20)
        guard !Task.isCancelled else { return }
        // A failed reading says nothing about memory, so it never shows as "nothing to free".
        guard result.code == 0, var next = try? JSONDecoder().decode(FreeMemoryPlan.self, from: Data(result.output.utf8)) else {
            plan = nil
            failed = true
            return
        }
        let me = ProcessInfo.processInfo.processIdentifier
        let running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != me }
            .map { ($0.processIdentifier, $0.localizedName ?? "") }
        let models = env.paths.root.appendingPathComponent("models")
        // A scan of every process, so off the main actor.
        let bytes = await Task.detached { ProcessMemory.footprintsByApp(excluding: models) }.value
        next.apps = FreeMemoryPlan.biggest(running.map { .init(id: $0.0, name: $0.1, bytes: bytes[$0.0] ?? 0) })
        guard !Task.isCancelled else { return }
        plan = next
        failed = false
    }

    /// Stops exactly the containers the person agreed to. Returns why not, or nil when all of them stopped.
    static func stop(_ agreed: [String], in containers: ContainersModel) async -> String? {
        // An old list could match what was agreed while something else runs.
        do { try await containers.refresh() } catch { return String(localized: "Couldn’t free memory: \(error.localizedDescription)") }
        let running = containers.items.filter(\.isRunning)
        guard Set(running.map(\.id)) == Set(agreed) else {
            return String(localized: "Other containers are running now. Nothing was stopped. Check the list and try again.")
        }
        // Projects stop in dependency order, as on the Containers page. Each step can fail, so none hides another's error.
        var problem: String?
        containers.actionError = nil
        for project in Set(running.compactMap(\.project)).sorted() {
            await containers.perform(.stop, project: project, only: Set(agreed))
            problem = problem ?? containers.actionError
        }
        containers.actionError = nil
        await containers.perform(.stop, ids: running.filter { $0.project == nil }.map(\.id))
        problem = problem ?? containers.actionError
        // One with another action under way is skipped without an error.
        let left = containers.items.filter { $0.isRunning && agreed.contains($0.id) }.map(\.name)
        if problem == nil, !left.isEmpty { problem = left.joined(separator: ", ") }
        return problem.map { String(localized: "Couldn’t stop every container: \($0)") }
    }

    /// Returns what happened, in plain words.
    private func free(_ agreed: FreeMemoryPlan, stopping: Bool) async -> String {
        guard !env.demo else { return String(localized: "Nothing is freed in the demo.") }
        if stopping, let problem = await Self.stop(agreed.containerIDs, in: env.containers) { return problem }
        let before = ModelMemoryWatchdog.availableMemory()
        let result = await CLI.run(["memory", "reclaim", "--json"] + agreed.modelArguments, timeout: 90)
        struct Reply: Decodable { var freedBytes: UInt64? }
        guard result.code == 0, let reply = try? JSONDecoder().decode(Reply.self, from: Data(result.output.utf8)) else {
            return String(localized: "Couldn’t free memory: \(result.output.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        await env.sync.refreshNow()
        await read()
        let after = ModelMemoryWatchdog.availableMemory()
        let freed = max(reply.freedBytes ?? 0, after > before ? after - before : 0)
        return freed > 0 ? String(localized: "Freed \(Fmt.bytes(Int(clamping: freed))). \(Fmt.bytes(Int(clamping: after))) is free now.")
            : String(localized: "Nothing was freed.")
    }
}

/// This Mac's memory, what Free Memory gives back before it is pressed, and the apps to quit for more.
struct FreeMemoryPanel: View {
    /// Nil until the first reading.
    let plan: FreeMemoryPlan?
    var failed = false
    let total: UInt64
    let used: UInt64
    /// The plan as it was shown, and whether to stop its containers first.
    let free: (FreeMemoryPlan, Bool) async -> String
    @State private var working = false
    /// The plan the person is confirming, kept as shown while new readings arrive.
    @State var confirming: FreeMemoryPlan?
    @State private var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            RuntimeCardRow("Free on this Mac", String(localized: "\(Self.size(total - min(used, total))) of \(Self.size(total))"))
            if let plan {
                content(plan)
            } else if failed {
                caption(String(localized: "Couldn’t read what Noodle is using. Trying again."))
            } else {
                ProgressView().controlSize(.small)
            }
            if let note { caption(note) }
        }
        .font(.callout)
        .motion(Motion.snappy, value: confirming)
        .motion(Motion.standard, value: plan)
        .padding(Space.panel)
        .frame(width: FooterChipPopover.width)
    }

    @ViewBuilder private func content(_ plan: FreeMemoryPlan) -> some View {
        Divider()
        VStack(alignment: .leading, spacing: Space.xs) {
            Text("Noodle can free").font(.callout.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if let model = plan.model {
                RuntimeCardRow(name: model, Self.size(plan.modelBytes ?? 0))
                if plan.modelPinned {
                    caption(String(localized: "Set to never unload, so it stays loaded."))
                } else if plan.modelBusy { caption(String(localized: "In use a moment ago, so it stays loaded.")) }
            }
            if let vm = plan.vmBytes {
                RuntimeCardRow("Linux VM", Self.size(vm))
                if !plan.containers.isEmpty {
                    caption(plan.containers.count == 1 ? String(localized: "Kept awake by 1 running container.")
                        : String(localized: "Kept awake by \(plan.containers.count) running containers."))
                }
            }
            if plan.model == nil, plan.vmBytes == nil { caption(String(localized: "Nothing. No model is loaded and the Linux VM is asleep.")) }
        }
        actions(plan)
        if !plan.apps.isEmpty {
            Divider()
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("Quit these apps to free more").font(.callout.weight(.semibold)).accessibilityAddTraits(.isHeader)
                ForEach(plan.apps) { RuntimeCardRow(name: $0.name, Self.size($0.bytes)) }
            }
        }
    }

    @ViewBuilder private func actions(_ plan: FreeMemoryPlan) -> some View {
        if let confirming {
            let names = confirming.containers.joined(separator: ", ")
            if let model = confirming.model, confirming.unloadsModel {
                caption(String(localized: "This stops \(names) and unloads \(model). Nothing is deleted."))
            } else {
                caption(String(localized: "This stops \(names). Nothing is deleted."))
            }
            HStack(spacing: Space.s) {
                Button("Stop Containers") { run(confirming, stopping: true) }.tint(Status.stopped)
                Button("Cancel") { self.confirming = nil }
            }
            .buttonStyle(.neutralAction).controlSize(.small).disabled(working)
        } else {
            VStack(alignment: .leading, spacing: Space.xs) {
                if plan.now > 0 {
                    Button("Free \(Self.size(plan.now))") { run(plan, stopping: false) }
                        .help("Unloads the idle model and puts the Linux VM to sleep. The VM wakes when needed. Start the model again in Models.")
                }
                if plan.withContainers > 0 {
                    Button("Stop Containers and Free \(Self.size(plan.withContainers))…") { confirming = plan }
                }
            }
            .buttonStyle(.neutralAction).controlSize(.small).disabled(working)
        }
    }

    private func run(_ agreed: FreeMemoryPlan, stopping: Bool) {
        working = true
        note = nil
        Task {
            let result = await free(agreed, stopping)
            note = result
            working = false
            confirming = nil
            AccessibilityNotification.Announcement(result).post()
        }
    }

    private func caption(_ text: String) -> some View {
        Text(verbatim: text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private static func size(_ bytes: UInt64) -> String { Fmt.bytes(Int(clamping: bytes)) }
}
