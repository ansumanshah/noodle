import Foundation
import NoodleModels

/// The usage panel's rows as plain values, so formatting and thresholds are tested without a view. A row the runtime
/// gives no figure for is nil and hidden, never estimated.
struct ModelUsage: Equatable {
    enum Level: Equatable { case normal, warning, critical }

    /// A row's value and its bar: `fraction` of the track, 0...1.
    struct Row: Equatable {
        var value: String
        var fraction: Double
        var level = Level.normal
    }

    /// What the model and the Linux VM hold, against the Mac's memory. The footer already shows the Mac's total in use.
    struct Memory: Equatable {
        var total: UInt64
        var model: UInt64
        var vm: UInt64
        /// `kern.memorystatus_vm_pressure_level`, and swap added since the panel's first reading.
        var pressure: Int32
        var swapGrowth: UInt64

        func share(_ bytes: UInt64) -> Double { total > 0 ? min(Double(bytes) / Double(total), 1) : 0 }
        /// "3.4 GB model · 2.1 GB VM"; the VM part drops out while it sleeps.
        var text: String {
            let model = String(localized: "\(Fmt.bytes(Int(clamping: self.model))) model")
            return vm > 0 ? model + " · " + String(localized: "\(Fmt.bytes(Int(clamping: vm))) VM") : model
        }

        /// Swap growth under this is page-in noise, not a Mac starting to swap.
        static let swapNoise: UInt64 = 64 << 20

        // shortcut: the guard counts swap from the model's start, the panel from when it opened; record startSwap in status if they disagree.
        /// Red when `ModelMemoryWatchdog.shouldStop` would stop the model; amber at warning pressure or growing swap.
        var level: Level {
            if pressure >= ModelMemoryWatchdog.critical
                || (pressure >= ModelMemoryWatchdog.warning && swapGrowth > ModelMemoryWatchdog.swapGrowthLimit) { return .critical }
            return pressure >= ModelMemoryWatchdog.warning || swapGrowth > Self.swapNoise ? .warning : .normal
        }
    }

    var context: Row?
    var speed: String?
    var gpu: Row?
    var memory: Memory?

    /// "18k of 32k". Amber past 80% or when a connected agent's typical first prompt is bigger than the window; red when full.
    static func context(used: Int?, limit: Int?, agentPrompt: Int? = nil) -> Row? {
        guard let limit, limit > 0 else { return nil }
        let used = max(0, used ?? 0)
        let share = Double(used) / Double(limit)
        let level: Level = share >= 1 ? .critical : share >= 0.8 || (agentPrompt ?? 0) > limit ? .warning : .normal
        return Row(value: ModelGenerationMetrics.contextText(used: used, limit: limit), fraction: min(share, 1), level: level)
    }

    /// "1.2 s · 210 in · 31 out tok/s": time to first token, prompt and writing rates. The prompt rate only comes from the
    /// server; mlx-serve reports none, so it drops out.
    static func speed(_ metrics: ModelGenerationMetrics?) -> String? {
        guard let metrics else { return nil }
        func n(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(0))) }
        var parts: [String] = []
        if let first = metrics.timeToFirstToken {
            parts.append(String(localized: "\(first.formatted(.number.precision(.fractionLength(1)))) s"))
        }
        var rates: [String] = []
        if let prompt = metrics.serverPromptPerSecond { rates.append(String(localized: "\(n(prompt)) in")) }
        if let decode = metrics.decodeTokensPerSecond { rates.append(String(localized: "\(n(decode)) out")) }
        if !rates.isEmpty { parts.append(String(localized: "\(rates.joined(separator: " · ")) tok/s")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// llama.cpp only: "28 of 40 layers on GPU", counting layers whose experts stay on the GPU (`--n-cpu-moe` moves the rest).
    static func gpu(cpuMoELayers: Int?, expertLayers: Int?) -> Row? {
        guard let cpu = cpuMoELayers, let total = expertLayers, total > 0 else { return nil }
        let onGPU = total - min(max(cpu, 0), total)
        return Row(value: String(localized: "\(onGPU) of \(total) layers on GPU"), fraction: Double(onGPU) / Double(total))
    }

    // shortcut: tokens before the first word, measured for Claude Code (docs/architecture/models.md: 15-25k), estimated for the rest.
    /// Typical first prompt (system prompt plus tool schemas) for each agent Noodle can set up.
    static func typicalPrompt(_ agent: ModelAgentSetup) -> Int {
        switch agent {
        case .claudeCode: 25_000
        case .codex: 18_000
        case .continueDev: 12_000
        }
    }

    /// The largest typical first prompt among agents set up for this server; nil when none is.
    static func agentPrompt(_ agents: [ModelAgentSetup]) -> Int? { agents.map(typicalPrompt).max() }

    /// A new memory reading is worth publishing once it moves 64 MB, or appears or goes.
    static func residentChanged(_ old: UInt64?, _ new: UInt64?) -> Bool {
        guard let old, let new else { return (old == nil) != (new == nil) }
        return max(old, new) - min(old, new) >= 64 << 20
    }
}

extension ModelUsage.Level {
    /// Read after a row's value, so VoiceOver hears what the colour shows.
    var spoken: String? {
        switch self {
        case .normal: nil
        case .warning: String(localized: "Warning")
        case .critical: String(localized: "Critical")
        }
    }
}
