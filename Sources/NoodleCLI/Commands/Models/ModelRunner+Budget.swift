import Foundation
import NoodleCore
import NoodleModels

/// `NOODLE_MODEL_BUDGET=off` skips the memory budget checks. Reads the process environment, not main.swift's
/// `env`, which is unset under `@testable import`.
var modelBudgetEnforced: Bool { ProcessInfo.processInfo.environment["NOODLE_MODEL_BUDGET"] != "off" }

/// What running containers keep of the budget now; 0 when noodled is not running. With `reclaim`, the VM is first
/// asked to give memory back. Never boots the VM.
func containerMemory(reclaim: Bool = false) -> UInt64 {
    let http = DockerHTTP(socketPath: socketPath, timeout: 10)
    func json(_ method: String, _ path: String) -> Any? {
        guard let reply = try? http.request(method, path), reply.status == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: reply.body)
    }
    if reclaim { _ = json("POST", "/noodle/vm/reclaim") }
    guard let running = json("GET", "/containers/json") as? [Any] else { return 0 }
    let usage = (json("GET", "/noodle/vm/status?usage=1") as? [String: Any])?["usage"] as? [String: Any]
    return ModelMemoryBudget.containerBytes(running: running.count, guestUsed: (usage?["memoryUsed"] as? NSNumber)?.uint64Value,
                                            vmFootprint: ProcessMemory.vmFootprint())
}

extension ModelStore {
    /// Throws with the reason when `model` cannot run beside `containerBytes`. A download needs no memory, so pull
    /// passes 0 and refuses only what is too big for this Mac; `serve` checks the containers.
    func requireBudget(_ model: LocalModel, containerBytes: @autoclosure () -> UInt64 = containerMemory()) throws {
        let total = ProcessInfo.processInfo.physicalMemory
        guard modelBudgetEnforced else { return }
        let held = containerBytes()
        guard ModelMemoryBudget.fit(model, totalMemory: total, containerBytes: held) != .fits else { return }
        throw CLIError(ModelMemoryBudget.refusal(name: model.name, need: ModelMemoryBudget.need(modelBytes: model.bytes),
                                                 totalMemory: total, containerBytes: held,
                                                 alternatives: list(includeCatalog: true)))
    }
}

extension ModelRunner {
    /// The check before a load: the VM gives memory back first, then an MLX-runtime model may take a smaller context.
    /// Returns that context, or nil for the normal one.
    func budgetContext(for id: String, llama: Bool) throws -> Int? {
        guard modelBudgetEnforced, let model = store.list(includeCatalog: false).first(where: { $0.id == id }) else { return nil }
        let total = ProcessInfo.processInfo.physicalMemory
        if ModelMemoryBudget.fit(model, totalMemory: total, containerBytes: containerMemory()) == .fits { return nil }
        let held = containerMemory(reclaim: true)
        if ModelMemoryBudget.fit(model, totalMemory: total, containerBytes: held) == .fits { return nil }
        let small = ModelMemoryBudget.smallerContextNeed(modelBytes: model.bytes)
        if !llama, ModelMemoryBudget.fit(need: small, totalMemory: total, containerBytes: held) == .fits {
            let context = MLXServeLaunch.contextTokens(for: model.backend, physicalMemory: total) / 2
            err("\(model.name) is loaded with a smaller context (\(context) tokens) to fit this Mac's memory budget")
            return context
        }
        try store.requireBudget(model, containerBytes: held)
        return nil
    }

    /// Memory pressure while a model is loaded: containers grew or apps did. The VM gives memory back, and if the
    /// model still does not fit beside the containers, `status` says so and names one that does.
    func reclaimForPressure(_ session: Session) {
        let held = containerMemory(reclaim: true)
        guard held > 0, let model = store.list(includeCatalog: false).first(where: { $0.id == session.model }) else { return }
        do { try store.requireBudget(model, containerBytes: held) } catch {
            // The reclaim took a while: a note for pressure that is already over would never be cleared.
            guard ModelMemoryWatchdog.pressureLevel() >= ModelMemoryWatchdog.warning else { return }
            err(error.localizedDescription)
            updateSession(session.id) { $0.budgetNote = error.localizedDescription }
        }
    }
}
