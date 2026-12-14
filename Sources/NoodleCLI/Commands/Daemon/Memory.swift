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

private let memoryUsage = "usage: noodle memory reclaim [--idle SECONDS] [--json]\n       noodle memory budget [--json]"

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
    var idle = 60, json = false
    var rest = args.dropFirst()
    while let arg = rest.popFirst() {
        if arg == "--json" {
            json = true
        } else if arg == "--idle", let value = rest.popFirst().flatMap({ Int($0) }), value >= 0 {
            idle = value
        } else {
            usageDie(memoryUsage)
        }
    }
    let runner = ModelRunner(store: modelStore())
    let before = residentTotal(runner)
    var unloaded = false
    if modelIdleLongEnough(lastRequest: runner.memory()?.lastRequest, now: Date(), idleSeconds: idle) {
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
}
