import Foundation
import NoodleCore
import NoodleModels

/// How well a model suits this Mac. Mirrors website/src/lib/model-fit.ts so the site and the app agree.
enum ModelTier: Int, CaseIterable, Comparable {
    case well, tight, big

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    var title: LocalizedStringResource {
        switch self {
        case .well: "Runs well"
        case .tight: "Tight fit"
        case .big: "Too big for this Mac"
        }
    }
}

struct ModelFit: Equatable {
    let tier: ModelTier
    let neededGB: Double
    /// Rough words per second; nil for models that do not write words.
    let wordsPerSecond: Int?
}

extension ModelLibraryPolicy {
    /// Top-pick order, lower wins (website `rank`): follows measured checks and what other Mac apps default to.
    static let pickRank: [String: Int] = [
        "gemma4-e4b": 1, "gemma4-12b": 2, "gemma4-26b-a4b": 3, "qwen3.5-4b": 4, "hf.co/unsloth/Qwen3.5-9B-GGUF:Q4_K_M": 5,
        "gemma4": 6, "qwen3.5-2b": 7,
    ]
    /// Mixture-of-experts: weights read per word, in GB (website `activeGB`).
    static let activeGB: [String: Double] = [
        "hf.co/unsloth/Qwen4-35B-A3B-GGUF:UD-IQ1_S": 0.84, "hf.co/unsloth/Qwen4-35B-A3B-GGUF:UD-IQ2_XXS": 1.02, "hf.co/unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M": 2.04, "gemma4-26b-a4b": 2.3,
    ]
    /// Share of memory bandwidth a model really gets, where measured lower than the default 0.6 (website `bandwidthUse`).
    /// Qwen 4 on llama.cpp: 30 tok/s from 0.84 GB active on a 120 GB/s M4 (16gb-big-models.md).
    static let bandwidthUse: [String: Double] = [
        "hf.co/unsloth/Qwen4-35B-A3B-GGUF:UD-IQ1_S": 0.21, "hf.co/unsloth/Qwen4-35B-A3B-GGUF:UD-IQ2_XXS": 0.21, "hf.co/unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M": 0.21,
    ]
    /// Short honest labels for models that run, but not like the rest.
    static let notes: [String: String] = [
        "hf.co/unsloth/Qwen4-35B-A3B-GGUF:UD-IQ1_S": String(localized: "Big model · 1-bit · streams from disk"), "hf.co/unsloth/Qwen4-35B-A3B-GGUF:UD-IQ2_XXS": String(localized: "Big model · 2-bit · streams from disk"),
        "hf.co/unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M": String(localized: "Big model · 4-bit · streams from disk"),
    ]
    /// Measured minimum memory in GiB for models whose experts and n-gram table stream from disk: the formula calls them
    /// too big, but they load from this much memory (ADR 0025; website `streamsFromDiskMinGB`).
    static let streamsFromDiskMinGiB: [String: UInt64] = [
        "hf.co/unsloth/Qwen4-35B-A3B-GGUF:UD-IQ1_S": 16, "hf.co/unsloth/Qwen4-35B-A3B-GGUF:UD-IQ2_XXS": 24, "hf.co/unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M": 48,
    ]
    static let maxPicks = 5

    /// "6.2 GB" of memory a model needs.
    static func memory(_ fit: ModelFit) -> String { String(format: "%.1f GB", fit.neededGB) }

    /// Why a model will not fit, in plain words; nil when it fits. "Needs 13 GB of memory; this Mac can give models about 11 GB".
    static func fitReason(_ fit: ModelFit?, totalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> String? {
        guard let fit, fit.tier == .big else { return nil }
        let usable = max(3, Int(totalMemory >> 30) - 5)
        return String(localized: "Needs \(String(format: "%.1f", fit.neededGB)) GB of memory; this Mac can give models about \(usable) GB")
    }

    /// With no containers holding memory, only "too big" is worth a label: the tier sections say the rest.
    static func budgetLabel(_ model: LocalModel, totalMemory: UInt64, containerBytes: UInt64) -> String? {
        guard model.bytes > 0 else { return nil }
        let fit = ModelMemoryBudget.fit(model, totalMemory: totalMemory, containerBytes: containerBytes)
        guard containerBytes > 0 || fit == .tooBig else { return nil }
        return switch fit {
        case .fits: String(localized: "Fits")
        case .fitsIfContainersStop: String(localized: "Fits if you stop containers")
        case .tooBig: String(localized: "Too big for this Mac")
        }
    }

    /// GB per second by chip (website `bandwidth`).
    private static let chipBandwidth: [String: Double] = [
        "m1": 68, "m1 pro": 200, "m1 max": 400, "m1 ultra": 800,
        "m2": 100, "m2 pro": 200, "m2 max": 400, "m2 ultra": 800,
        "m3": 100, "m3 pro": 150, "m3 max": 400, "m3 ultra": 819,
        "m4": 120, "m4 pro": 273, "m4 max": 546,
        "m5": 153, "m5 pro": 307, "m5 max": 614, "m5 ultra": 1200, "m6": 170,
    ]

    /// Bandwidth of this Mac's chip; an M4 when the name is unknown, like the site.
    static func bandwidth(chip name: String) -> Double {
        let key = name.lowercased().replacingOccurrences(of: "apple ", with: "").trimmingCharacters(in: .whitespaces)
        return chipBandwidth[key] ?? 120
    }

    static func thisMacBandwidth() -> Double { bandwidth(chip: chipName()) }

    /// "Apple M4"; empty when the Mac does not say.
    static func chipName() -> String {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        guard size > 0 else { return "" }
        var buffer = [CChar](repeating: 0, count: size)
        sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0)
        return String(cBuffer: buffer)
    }

    /// usable = RAM - 5 GB (min 3); needed = weights * 1.15 + 0.5, or the weights, their known context cache and 0.5 when
    /// that is more; well <= 0.8 usable, tight <= usable. A model that fits only with a smaller context is tight.
    /// A model already on this Mac never reads "too big". Split GGUFs count only their resident shard.
    static func libraryFit(_ model: LocalModel, totalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory,
                           bandwidth: Double = 120) -> ModelFit? {
        guard model.bytes > 0 else { return nil }
        let weights = Double(model.residentBytes ?? model.bytes) / 1e9
        let usable = Double(ModelMemoryBudget.bytes(totalMemory: totalMemory)) / 1e9
        let plan = model.contextCost == nil ? nil : ModelMemoryBudget.plan(model, free: ModelMemoryBudget.bytes(totalMemory: totalMemory))
        let needed = plan.map { Double($0.need) / 1e9 } ?? weights * 1.15 + 0.5
        var tier: ModelTier = needed <= 0.8 * usable && plan?.reduced != true ? .well : needed <= usable ? .tight : .big
        if tier == .big, (model.installed && model.source == nil) || (streamsFromDiskMinGiB[model.id].map { totalMemory >> 30 >= $0 } ?? false) {
            tier = .tight
        }
        let perWord = bandwidth / (activeGB[model.id] ?? weights) * (bandwidthUse[model.id] ?? 0.6) * 0.75
        let words = model.kind == .chat ? Int(max(5, (perWord / 5).rounded() * 5)) : nil
        return ModelFit(tier: tier, neededGB: needed, wordsPerSecond: words)
    }

    /// Picked first (when `picks`), then one section per tier. Within a tier: installed, then top-pick rank, then the lightest.
    static func sections(_ models: [LocalModel], totalMemory: UInt64, bandwidth: Double, picks: Bool)
        -> (picked: [LocalModel], tiers: [(tier: ModelTier, models: [LocalModel])]) {
        var fits: [String: ModelFit] = [:]
        for model in models { fits[model.id] = libraryFit(model, totalMemory: totalMemory, bandwidth: bandwidth) }
        func tier(_ m: LocalModel) -> ModelTier { fits[m.id]?.tier ?? .well }
        func needed(_ m: LocalModel) -> Double { fits[m.id]?.neededGB ?? 0 }
        func order(_ m: LocalModel) -> [Double] { [m.installed ? 0 : 1, Double(pickRank[m.id] ?? 99), needed(m)] }
        let picked = picks
            ? Array(models.filter { pickRank[$0.id] != nil && $0.downloadable && tier($0) != .big }
                .sorted { (tier($0), pickRank[$0.id] ?? 99) < (tier($1), pickRank[$1.id] ?? 99) }.prefix(maxPicks))
            : []
        let rest = models.filter { m in !picked.contains { $0.id == m.id } }
        let tiers = ModelTier.allCases.compactMap { t -> (tier: ModelTier, models: [LocalModel])? in
            let group = rest.filter { tier($0) == t }.sorted { order($0).lexicographicallyPrecedes(order($1)) }
            return group.isEmpty ? nil : (t, group)
        }
        return (picked, tiers)
    }
}
