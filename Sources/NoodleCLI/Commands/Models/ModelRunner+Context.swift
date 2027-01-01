import Foundation
import NoodleCore
import NoodleModels

/// A load that ran out of memory where a smaller context may fit.
struct ModelContextFailure: Error, LocalizedError {
    var errorDescription: String? { LocalModelMemoryRefusal.message + "\nThe model loaded, but its context did not fit." }
    /// The context that did not fit, nil when the launch never recorded one.
    var window: Int?
    /// The memory watchdog stopped the load, so one more try is all the Mac should take.
    var stoppedByWatchdog = false
}

extension ModelStore {
    /// `model` with its context cost, read from its GGUF header. `list` leaves it out because a loaded model's watcher
    /// calls that every second.
    func withContextCost(_ model: LocalModel) -> LocalModel {
        if let bytes = splashCompanionBytes(for: model) {
            var known = model
            known.companionBytes = bytes
            return known
        }
        guard model.contextCost == nil, model.installed, model.backend == .llamaCPP, model.kind == .chat, model.residentBytes == nil,
              model.unsupported == nil, let file = try? path(for: model.id) else { return model }
        var known = model
        known.contextCost = LlamaServer.contextCost(ofGGUF: file)
        return known
    }

    /// The companion Splash loads beside `model` on its next start, nil when Splash will not run it.
    func splashCompanionBytes(for model: LocalModel, mac: ModelSplash.Mac = .current) -> UInt64? {
        guard model.installed, model.backend == .mlx, mac.runsSplash, ModelSplash.enabled(root: directory.deletingLastPathComponent()),
              let folder = try? path(for: model.id), let companion = ModelSplash.companion(forModelAt: folder),
              ModelSplash.isInstalled(companion, weights: weights) else { return nil }
        return companion.bytes
    }
}

extension ModelRunner {
    /// Below this, a second load after the watchdog stopped the first would strain the Mac for too little.
    private static let worthwhileSaving: UInt64 = 512 << 20

    /// The context to try after `failed`, or nil to give up. `saving` is the memory the smaller one gives back.
    static func nextContext(after failed: Int, keeping chosen: Int?, stoppedByWatchdog: Bool, watchdogStops: Int,
                            saving: (Int) -> UInt64) -> Int? {
        guard let next = ModelContextCost.smaller(than: failed, keeping: chosen), watchdogStops < 2,
              !stoppedByWatchdog || saving(next) >= worthwhileSaving else { return nil }
        return next
    }

    /// Loads `model`, stepping the context down when it does not fit. `chosen` is a context size a person asked to
    /// keep; no step goes below it.
    func serve(_ model: String, host: String, port: Int, keepAlive: LocalModelKeepAlive? = nil,
               checkBudget: Bool = true, keeping chosen: Int? = nil, context: Int? = nil) throws -> LocalModelStatus {
        // A caller without a choice of its own, such as `model run`, keeps the one this model was started with, also
        // after a crash or a watchdog stop. An explicit stop deletes the record.
        let chosen = chosen ?? readSession().flatMap { $0.model == model ? $0.chosenContext : nil }
        let running = liveSession().flatMap { $0.model == model ? $0.keepAlive : nil }
        var keepAlive = keepAlive, window = context, check = checkBudget, watchdogStops = 0
        while true {
            do {
                return try serveOnce(model, host: host, port: port, keepAlive: keepAlive, checkBudget: check, keeping: chosen, context: window)
            } catch let failure as ModelContextFailure {
                watchdogStops += failure.stoppedByWatchdog ? 1 : 0
                let failed = try failure.window ?? window ?? normalContext(for: model)
                guard let next = Self.nextContext(after: failed, keeping: chosen, stoppedByWatchdog: failure.stoppedByWatchdog,
                                                  watchdogStops: watchdogStops, saving: { saving(for: model, from: failed, to: $0) }),
                      !otherModelLoaded(than: model) else { throw failure }
                err("Not enough memory for a context of \(failed) tokens. Trying \(next).")
                try stop(allModels: true)
                window = next
                check = false
                keepAlive = keepAlive ?? running
            }
        }
    }

    /// `model _smaller-context`: a chat request found that the model no longer loads with its context.
    func stepContextDown(_ model: String, keeping chosen: Int?) throws -> LocalModelStatus {
        guard let session = liveSession(), session.model == model else { throw CLIError("model \(model) is not running") }
        let id = MLXServeLaunch.modelID(model)
        let keep = [chosen, session.chosenContext].compactMap { $0 }.max()
        let window = try session.contextTokens ?? normalContext(for: model)
        // Someone else's request already stepped it down.
        if let full = session.fullContextTokens, window >= min(keep ?? 0, full),
           (try? records(session, timeout: 5).contains { $0.id == id && $0.loaded == true }) == true { return status() }
        guard let next = ModelContextCost.smaller(than: window, keeping: keep) else {
            throw CLIError(keep.map { "the context stays at \(window) tokens, because \($0) were asked for" }
                ?? "the context is already the smallest, \(window) tokens")
        }
        guard !otherModelLoaded(than: model) else { throw CLIError("another model is loaded. Stop it first.") }
        try stop(allModels: true)
        return try serve(model, host: session.host, port: session.port, keepAlive: session.keepAlive, checkBudget: false,
                         keeping: keep, context: next)
    }

    /// The context `model` starts with when memory is not short.
    func normalContext(for model: String) throws -> Int {
        let file = try store.path(for: model), total = ProcessInfo.processInfo.physicalMemory
        guard LlamaServer.handles(file, model: model) else { return MLXServeLaunch.contextTokens(for: try store.backend(for: model), physicalMemory: total) }
        return LlamaServer.contextTokens(physicalMemory: total, architecture: LlamaServer.architecture(ofGGUF: file),
                                         kvBytesPerToken: LlamaServer.kvBytesPerToken(ofGGUF: file))
    }

    /// Why a launch or load of a `backend` model failed, when its context is the reason. Only a GGUF reserves its
    /// context at load. The log holds this launch only, and the watchdog's note reaches it even while the launch lock is held.
    func contextFailure(_ session: Session, backend: LocalModelBackend?, after error: (any Error)? = nil) -> ModelContextFailure? {
        guard backend == .llamaCPP else { return nil }
        let window = readSession()?.contextTokens ?? session.contextTokens
        if var failure = error as? ModelContextFailure { failure.window = window; return failure }
        let log = logEnd()
        if log.split(separator: "\n").contains(where: { ModelMemoryWatchdog.isStopMessage(String($0)) }) {
            return ModelContextFailure(window: window, stoppedByWatchdog: true)
        }
        // A refusal for the weights stays what it is, whatever an earlier line says.
        guard error == nil, LocalModelMemoryRefusal.contextDidNotFit(log) else { return nil }
        return ModelContextFailure(window: window)
    }

    private func saving(for model: String, from: Int, to: Int) -> UInt64 {
        guard let file = try? store.path(for: model), let cost = LlamaServer.contextCost(ofGGUF: file) else { return 0 }
        return cost.bytes(window: from) - cost.bytes(window: to)
    }

    /// Changing the context restarts the server, which must not take another model away from whoever uses it. A server
    /// too busy to answer counts as in use.
    func otherModelLoaded(than model: String) -> Bool {
        guard let session = liveSession(), session.llamaServer != true else { return false }
        return (try? records(session, timeout: 5).contains { $0.loaded == true && $0.id != MLXServeLaunch.modelID(model) }) ?? true
    }

    /// Whether the running server must restart to give `model` its context: it holds less than `chosen`, or it was
    /// started for another model with a different one. Never while that other model is loaded.
    func contextNeedsRestart(for model: String, to context: Int?, keeping chosen: Int?) throws -> Bool {
        guard let current = liveSession(), let window = current.contextTokens else { return false }
        let short = try window < min(chosen ?? 0, normalContext(for: model))
        let differs = current.model != model && current.llamaServer != true
            && (context != nil || current.fullContextTokens != nil) && window != context
        guard short || differs else { return false }
        guard otherModelLoaded(than: model) else { return true }
        if short, let chosen {
            throw CLIError("\(current.model) is loaded with a context of \(window) tokens, less than the \(chosen) asked for. Stop it first.")
        }
        return false
    }
}
