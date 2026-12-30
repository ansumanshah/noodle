import Foundation
import NoodleModels

enum ModelGoal: CaseIterable, Identifiable {
    case coding, everyday, speed, memory
    var id: Self { self }
    var title: LocalizedStringResource {
        switch self {
        case .coding: "Coding"
        case .everyday: "Everyday"
        case .speed: "Speed"
        case .memory: "Low Memory"
        }
    }
}

struct ModelRecommendation {
    let model: LocalModel
    let goal: ModelGoal
    let estimate: UInt64
    let settings: ModelChatSettings
    let reference: ModelBenchmarks.Result?
    let localSpeed: Double?

    static func choices(_ models: [LocalModel]) -> [LocalModel] {
        models.filter {
            $0.kind == .chat && $0.unsupported == nil && $0.source == nil && $0.bytes > 0
                && ($0.installed || $0.downloadable)
        }
    }

    struct Memory {
        let total: UInt64
        let containers: UInt64
        var free: UInt64 { ModelMemoryBudget.free(totalMemory: total, containerBytes: containers) }
    }

    private static func plan(_ model: LocalModel, goal: ModelGoal, memory: Memory,
                             benchmarks: ModelBenchmarks, speeds: ModelSpeeds) -> Self? {
        let free = memory.free
        let budget = ModelMemoryBudget.plan(model, free: free)
        // Streamed GGUF packs have measured resident weights. Keep the buffer allowance and the Mac's reserve.
        let need: UInt64
        if let resident = model.residentBytes {
            guard resident > 0, resident <= free, memory.total >= 16 << 30 else { return nil }
            need = goal == .coding ? ModelMemoryBudget.smallerContextNeed(modelBytes: resident)
                : ModelMemoryBudget.need(modelBytes: resident)
        } else {
            need = budget.need
        }
        guard need <= free else { return nil }
        let reference: ModelBenchmarks.Result?
        if goal == .coding {
            guard let measured = benchmarks.coding(model).first(where: \.qualifiesForCoding) else { return nil }
            reference = measured
        } else {
            reference = benchmarks.helper(model)
        }
        // History is a chat setting, separate from the server's allocation and cache format.
        let requested = goal == .everyday ? 8192 : 4096
        let history = min(requested, budget.window ?? requested)
        let settings = ModelChatSettings(temperature: goal == .coding ? 0 : nil,
                                         maxTokens: goal == .coding ? 2048 : (goal == .speed ? 512 : nil),
                                         contextLength: history, thinking: goal == .coding, tools: false)
        return Self(model: model, goal: goal, estimate: need, settings: settings,
                    reference: reference, localSpeed: speeds[model.id]?.tokensPerSecond)
    }

    static func pick(_ models: [LocalModel], goal: ModelGoal, memory: Memory,
                     benchmarks: ModelBenchmarks, speeds: ModelSpeeds) -> Self? {
        let candidates = choices(models).compactMap {
            plan($0, goal: goal, memory: memory, benchmarks: benchmarks, speeds: speeds)
        }
        // No unsolicited downloads. A score can rank only models tested on the same tasks.
        let installed = candidates.filter(\.model.installed)
        let pool = installed.isEmpty || goal == .coding ? candidates : installed
        return pool.min { left, right in
            let a = left.rank, b = right.rank
            return a == b ? left.model.id < right.model.id : a.lexicographicallyPrecedes(b)
        }
    }

    private var rank: [Double] {
        let size = Double(estimate)
        let quality = Double(reference?.solved ?? -1)
        let preference = Double(ModelLibraryPolicy.pickRank[model.id] ?? 99)
        switch goal {
        case .coding:
            return [-quality, -Double(reference?.firstPass ?? 0), model.installed ? 0 : 1, -(reference?.rate ?? 0), size]
        case .everyday: return [-quality, preference, size]
        case .speed:
            if let localSpeed { return [0, -localSpeed, size] }
            // Use the common short-prompt test only. Repair throughput is a different workload.
            if let reference { return [1, -reference.rate, size] }
            return [2, size]
        case .memory: return [size]
        }
    }

    var detail: String {
        let need = String(format: "%.1f GB", Double(estimate) / 1e9)
        if goal == .memory { return String(localized: "About \(need) of memory · smallest estimated fit") }
        if goal == .speed, let localSpeed {
            return String(localized: "\(localSpeed.formatted(.number.precision(.fractionLength(1)))) tok/s in a chat on this Mac")
        }
        if let reference {
            return String(localized: "\(reference.summary) · Mac mini M4, 16 GB")
        }
        return String(localized: "No matching benchmark yet · about \(need) of memory")
    }
}
