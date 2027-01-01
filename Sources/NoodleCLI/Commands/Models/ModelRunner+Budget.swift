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
    func requireBudget(_ model: LocalModel, containerBytes: @autoclosure () -> UInt64 = containerMemory(),
                       keeping chosen: Int? = nil) throws {
        let total = ProcessInfo.processInfo.physicalMemory
        guard modelBudgetEnforced else { return }
        let held = containerBytes()
        let model = withContextCost(model)
        guard ModelMemoryBudget.fit(model, totalMemory: total, containerBytes: held, keeping: chosen) != .fits else { return }
        let plan = ModelMemoryBudget.plan(model, free: ModelMemoryBudget.free(totalMemory: total, containerBytes: held), keeping: chosen)
        throw CLIError(ModelMemoryBudget.refusal(name: model.name, need: plan.need, totalMemory: total, containerBytes: held,
                                                 alternatives: list(includeCatalog: true).map(withContextCost)))
    }
}

extension ModelRunner {
    /// The check before a load: the VM gives memory back first, then a model may take a smaller context, never below
    /// `chosen`. Returns that context, or nil for the normal one.
    func budgetContext(for id: String, llama: Bool, keeping chosen: Int? = nil) throws -> Int? {
        guard modelBudgetEnforced,
              let model = store.list(includeCatalog: false).first(where: { $0.id == id }).map(store.withContextCost) else { return nil }
        let total = ProcessInfo.processInfo.physicalMemory
        func fits(beside held: UInt64) -> ModelMemoryBudget.Plan? {
            guard ModelMemoryBudget.fit(model, totalMemory: total, containerBytes: held, keeping: chosen) == .fits else { return nil }
            return ModelMemoryBudget.plan(model, free: ModelMemoryBudget.free(totalMemory: total, containerBytes: held), keeping: chosen)
        }
        if let plan = fits(beside: containerMemory()), !plan.reduced { return nil }
        let held = containerMemory(reclaim: true)
        if let plan = fits(beside: held) {
            guard plan.reduced, let window = plan.window else { return nil }
            err("\(model.name) is loaded with a smaller context (\(window) tokens) to fit this Mac's memory budget")
            return window
        }
        let small = ModelMemoryBudget.smallerContextNeed(modelBytes: model.loadedBytes)
        let half = MLXServeLaunch.contextTokens(for: model.backend, physicalMemory: total) / 2
        let smallest = model.contextCost?.windows().last ?? half
        let fitsSmaller = !llama && ModelMemoryBudget.fit(need: small, totalMemory: total, containerBytes: held) == .fits
        if fitsSmaller, smallest >= chosen ?? 0 {
            err("\(model.name) is loaded with a smaller context (\(smallest) tokens) to fit this Mac's memory budget")
            return smallest
        }
        if let chosen, fitsSmaller || ModelMemoryBudget.fit(model, totalMemory: total, containerBytes: held) == .fits {
            throw CLIError("\(model.name) fits only with a context smaller than the \(chosen) tokens asked for. "
                + "Ask for less (History kept in a chat's settings, or --min-context), or stop containers.")
        }
        try store.requireBudget(model, containerBytes: held, keeping: chosen)
        return nil
    }

    /// Memory pressure while a model is loaded: containers grew or apps did. The VM gives memory back, and if the
    /// model still does not fit beside the containers, `status` says so and names one that does.
    func reclaimForPressure(_ session: Session) {
        let held = containerMemory(reclaim: true)
        guard held > 0, let model = store.list(includeCatalog: false).first(where: { $0.id == session.model }) else { return }
        // Judged at the context it already holds, not at one it could have started with.
        do { try store.requireBudget(model, containerBytes: held, keeping: readSession()?.contextTokens) } catch {
            // The reclaim took a while: a note for pressure that is already over would never be cleared.
            guard ModelMemoryWatchdog.pressureLevel() >= ModelMemoryWatchdog.warning else { return }
            err(error.localizedDescription)
            updateSession(session.id) { $0.budgetNote = error.localizedDescription }
        }
    }
}
