import Darwin
import NoodleCore
import NoodleModels
import Foundation

func memorySnapshot() -> [String: Any] {
    let model = ModelRunner(store: modelStore()).memory()
    return ["vmResidentBytes": ProcessMemory.vmFootprint() as Any? ?? NSNull(),
            "modelResidentBytes": model?.resident as Any? ?? NSNull(),
            "modelLastRequest": model?.lastRequest.map { ISO8601DateFormatter().string(from: $0) } as Any? ?? NSNull()]
}

func modelIdleLongEnough(lastRequest: Date?, now: Date, idleSeconds: Int) -> Bool {
    guard let lastRequest else { return false }
    return now.timeIntervalSince(lastRequest) >= Double(idleSeconds)
}

func memoryReclaimJSON(modelUnloaded: Bool, vmSlept: Bool, freedBytes: UInt64?) -> [String: Any] {
    ["schemaVersion": 1, "modelUnloaded": modelUnloaded, "vmSlept": vmSlept, "freedBytes": freedBytes as Any? ?? NSNull()]
}

/// What `memory reclaim` would give back now, and what is in the way. `--dry-run` prints it and the app's panel shows it.
struct MemoryReclaimPlan: Codable, Equatable {
    var schemaVersion = 1
    /// Every model the server holds, because unloading stops them all.
    var model: String?
    /// The running model's memory. File-backed weights are left out: macOS already counts those as free.
    var modelBytes: UInt64?
    /// The model was used too recently to unload.
    var modelBusy = false
    /// One of them is set to never unload.
    var modelPinned = false
    var vmBytes: UInt64?
    /// Running containers, which keep the Linux VM awake.
    var containers: [String] = []
    var containerIDs: [String] = []

    var freesModel: UInt64 { modelBusy || modelPinned ? 0 : modelBytes ?? 0 }
    var freesVM: UInt64 { containers.isEmpty ? vmBytes ?? 0 : 0 }

    /// Leaves the model alone unless it is still the one named: the app names what the person agreed to unload, and
    /// another may have been loaded since.
    mutating func keepModel(unless agreed: String?) {
        if model != agreed || agreed == nil { model = nil; modelBytes = nil }
    }

    var notes: [String] {
        var notes: [String] = []
        if model != nil, modelPinned {
            notes.append("The model is set to never unload, so it stays loaded. Stop it with: noodle model stop")
        } else if model != nil, modelBusy { notes.append("The model was used a moment ago, so it stays loaded. Stop it with: noodle model stop") }
        if vmBytes != nil, !containers.isEmpty {
            notes.append("\(containers.count) container\(containers.count == 1 ? " is" : "s are") running (\(containers.joined(separator: ", "))), so the Linux VM stays awake.")
        }
        return notes
    }
}

/// Local IDs of the models a server holds: the active one, then the others mlx-serve keeps loaded beside it.
func loadedModels(active: String, records: [ModelRunner.Record], local: [String]) -> [String] {
    [active] + records.filter { $0.loaded == true && $0.id != MLXServeLaunch.modelID(active) }
        .map { record in local.first { MLXServeLaunch.modelID($0) == record.id } ?? record.id }
}

private func memoryReclaimPlan(_ runner: ModelRunner, idle: Int) throws -> MemoryReclaimPlan {
    let model = runner.memory(), session = runner.liveSession(), vm = ProcessMemory.vmFootprint()
    let reply = try? DockerHTTP(socketPath: socketPath, timeout: 10).request("GET", "/containers/json")
    let listed = reply.flatMap { try? JSONSerialization.jsonObject(with: $0.body) as? [[String: Any]] }
    // Not the same as no containers: the VM may be busy.
    if listed == nil, vm != nil { throw CLIError("the Noodle engine did not say which containers are running. Try again.") }
    let running = listed ?? []
    var loaded = session.map { [$0.model] } ?? [], known = true
    if let session, session.llamaServer != true {
        if let records = try? runner.records(session, timeout: 3) {
            loaded = loadedModels(active: session.model, records: records, local: runner.store.list(includeCatalog: false).map(\.id))
        } else { known = false }
    }
    return MemoryReclaimPlan(model: model == nil ? nil : loaded.joined(separator: ", "), modelBytes: model?.resident,
                             modelBusy: model != nil && !(known && modelIdleLongEnough(lastRequest: model?.lastRequest, now: Date(), idleSeconds: idle)
                                 && session.map(runner.isIdle) == true),
                             modelPinned: loaded.contains(where: runner.isPinned),
                             vmBytes: vm,
                             containers: running.compactMap { ($0["Names"] as? [String])?.first?.trimmingCharacters(in: ["/"]) }.sorted(),
                             containerIDs: running.compactMap { $0["Id"] as? String }.sorted())
}

private let memoryUsage = "usage: noodle memory reclaim [--idle SECONDS] [--keep-model | --only-model NAME] [--dry-run] [--json]\n       noodle memory budget [--json]"

private func sleepVM() -> Bool {
    let http = DockerHTTP(socketPath: socketPath, timeout: 30)
    guard ping(), let reply = try? http.request("POST", "/noodle/vm/sleep"),
          let body = try? JSONSerialization.jsonObject(with: reply.body) as? [String: Any] else { return false }
    return body["slept"] as? Bool == true
}

private func residentTotal(_ runner: ModelRunner) -> UInt64? {
    let parts = [ProcessMemory.vmFootprint(), runner.memory()?.resident].compactMap { $0 }
    return parts.isEmpty ? nil : parts.reduce(0, +)
}

private func memoryBudget(json: Bool) {
    let budget = ModelMemoryBudget.bytes(totalMemory: ProcessInfo.processInfo.physicalMemory), containers = containerMemory()
    let free = budget - min(budget, containers)
    if json { jsonOut(["schemaVersion": 1, "budgetBytes": budget, "containerBytes": containers, "modelBytes": free]); return }
    out("Budget \(budget / 1_000_000) MB, containers \(containers / 1_000_000) MB, left for models \(free / 1_000_000) MB")
}

func cmdMemory(_ args: [String]) {
    if args.first == "budget" {
        guard args.count == 1 || args == ["budget", "--json"] else { usageDie(memoryUsage) }
        return memoryBudget(json: args.count == 2)
    }
    guard args.first == "reclaim" else { usageDie(memoryUsage) }
    var idle = 60, json = false, dryRun = false, keepModel = false, onlyModel: String?
    var rest = args.dropFirst()
    while let arg = rest.popFirst() {
        if arg == "--json" {
            json = true
        } else if arg == "--keep-model" {
            keepModel = true
        } else if arg == "--only-model", let name = rest.popFirst(), !name.isEmpty {
            onlyModel = name
        } else if arg == "--dry-run" {
            dryRun = true
        } else if arg == "--idle", let value = rest.popFirst().flatMap({ Int($0) }), value >= 0 {
            idle = value
        } else {
            usageDie(memoryUsage)
        }
    }
    let runner = ModelRunner(store: modelStore())
    var plan: MemoryReclaimPlan
    do { plan = try memoryReclaimPlan(runner, idle: idle) } catch { die(error.localizedDescription) }
    plan.keepModel(unless: keepModel ? nil : onlyModel ?? plan.model)
    if dryRun {
        if json { out(jsonLine(encoding: plan)); return }
        if let model = plan.model, plan.freesModel > 0 { out("Would unload \(model): \(plan.freesModel >> 20) MiB") }
        if plan.freesVM > 0 { out("Would put the Linux VM to sleep: \(plan.freesVM >> 20) MiB") }
        if plan.freesModel + plan.freesVM == 0 { out("Nothing to free") }
        plan.notes.forEach { out($0) }
        return
    }
    let before = residentTotal(runner)
    var unloaded = false
    if plan.model != nil, !plan.modelBusy, !plan.modelPinned {
        do {
            try stopModelRunnerIfPresent()
            unloaded = true
        } catch {
            note("could not unload the model: \(error.localizedDescription)")
        }
    }
    let slept = sleepVM()
    let after = residentTotal(runner) ?? 0
    let freed = before.map { $0 > after ? $0 - after : 0 }
    if json { jsonOut(memoryReclaimJSON(modelUnloaded: unloaded, vmSlept: slept, freedBytes: freed)); return }
    if unloaded { out("Model unloaded") }
    if slept { out("VM put to sleep") }
    out(unloaded || slept ? "Freed \((freed ?? 0) >> 20) MiB" : "Nothing to free")
    plan.notes.forEach { out($0) }
}
