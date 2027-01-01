import Foundation

/// The one memory budget shared by the Linux VM and the model servers: what is left of this Mac's memory after
/// macOS's own share and a headroom. Pure arithmetic; callers measure what containers hold.
public enum ModelMemoryBudget {
    static let gib: UInt64 = 1 << 30
    /// 3 GiB for macOS itself and 2 GiB of headroom. Matches the "about 11 GB" the model library quotes at 16 GB.
    static let reservedGiB: UInt64 = 5

    public static func bytes(totalMemory: UInt64) -> UInt64 {
        max(3, totalMemory / gib > reservedGiB ? totalMemory / gib - reservedGiB : 0) * 1_000_000_000
    }

    /// Memory a model needs: weights plus 0.5 GB for buffers, plus its context cache. The cache is 15% of the weights
    /// until it is known to be more, so a known cache replaces that 15% and is never added to it.
    public static func need(modelBytes: UInt64, cacheBytes: UInt64 = 0) -> UInt64 {
        let (known, overflow) = (modelBytes + 500_000_000).addingReportingOverflow(cacheBytes)
        return overflow ? .max : max(modelBytes / 100 * 115 + 500_000_000, known)
    }

    /// How a model would load: the memory it needs and, where its cache size is known, the context it gets.
    public struct Plan: Sendable, Equatable {
        public let need: UInt64
        /// nil when the cache size is unknown.
        public let window: Int?
        /// The context is smaller than the one the model normally gets.
        public let reduced: Bool
    }

    /// The largest context whose memory is within `free`, or the smallest allowed one when none is. Never below
    /// `chosen`, a context size a person asked to keep. The cache only ever shrinks the context: a model whose weights
    /// fit with the 15% margin is never called too big because of it.
    public static func plan(_ model: LocalModel, free: UInt64, keeping chosen: Int? = nil) -> Plan {
        guard let cost = model.contextCost else { return Plan(need: need(modelBytes: model.loadedBytes), window: nil, reduced: false) }
        let plans = cost.windows(keeping: chosen).map {
            Plan(need: need(modelBytes: model.loadedBytes, cacheBytes: cost.bytes(window: $0)), window: $0, reduced: $0 < cost.window)
        }
        let smallest = plans[plans.count - 1], withoutCache = need(modelBytes: model.loadedBytes)
        return plans.first { $0.need <= free }
            ?? (withoutCache <= free ? Plan(need: withoutCache, window: smallest.window, reduced: smallest.reduced) : smallest)
    }

    // shortcut: the saving of a halved context is not measured per model; only weights plus 0.5 GB are required for it.
    public static func smallerContextNeed(modelBytes: UInt64) -> UInt64 { modelBytes + 500_000_000 }

    /// What running containers keep of the budget: what the guest uses plus the balloon's headroom, never more than
    /// the VM helper holds. Nothing without running containers, because the idle VM can sleep.
    public static func containerBytes(running: Int, guestUsed: UInt64?, vmFootprint: UInt64?) -> UInt64 {
        guard running > 0 else { return 0 }
        guard let reported = guestUsed else { return vmFootprint ?? 0 }
        let used = min(reported, 1 << 50)  // a guest figure must not overflow the sum
        let kept = max(512 << 20, used + used / 4 + (256 << 20))
        return min(kept, vmFootprint ?? kept)
    }

    public enum Fit: Sendable, Equatable {
        case fits, fitsIfContainersStop, tooBig

        public var label: String {
            switch self {
            case .fits: "Fits"
            case .fitsIfContainersStop: "Fits if you stop containers"
            case .tooBig: "Too big for this Mac"
            }
        }
    }

    /// What models can use beside running containers.
    public static func free(totalMemory: UInt64, containerBytes: UInt64) -> UInt64 {
        let budget = bytes(totalMemory: totalMemory)
        return budget - min(budget, containerBytes)
    }

    public static func fit(need: UInt64, totalMemory: UInt64, containerBytes: UInt64) -> Fit {
        let budget = bytes(totalMemory: totalMemory)
        if need > budget { return .tooBig }
        return need > budget - min(budget, containerBytes) ? .fitsIfContainersStop : .fits
    }

    /// Models with `residentBytes` stream from disk and were measured to load beside a VM (ADR 0025), so the formula
    /// does not apply. shortcut: image and video models keep their own check (`ModelMemoryFit`).
    /// A model that fits only with a smaller context fits: that is how it loads.
    public static func fit(_ model: LocalModel, totalMemory: UInt64, containerBytes: UInt64, keeping chosen: Int? = nil) -> Fit {
        if model.residentBytes != nil || model.kind == .imageGeneration || model.kind == .videoGeneration || model.bytes == 0 {
            return .fits
        }
        return fit(need: plan(model, free: free(totalMemory: totalMemory, containerBytes: containerBytes), keeping: chosen).need,
                   totalMemory: totalMemory, containerBytes: containerBytes)
    }

    /// Why `name` is refused, in plain words, with the largest smaller model that fits now.
    public static func refusal(name: String, need: UInt64, totalMemory: UInt64, containerBytes: UInt64,
                               alternatives: [LocalModel] = []) -> String {
        let gb = { (bytes: UInt64) in String(format: "%.1f GB", Double(bytes) / 1e9) }
        let budget = bytes(totalMemory: totalMemory)
        var text = "\(name) needs about \(gb(need)) of memory; this Mac can give models and containers \(gb(budget))"
        switch fit(need: need, totalMemory: totalMemory, containerBytes: containerBytes) {
        case .tooBig: text += ", so it is too big for this Mac."
        default: text += " and running containers use \(gb(containerBytes)). It fits if you stop containers."
        }
        let free = free(totalMemory: totalMemory, containerBytes: containerBytes)
        if let other = alternatives.filter({ $0.kind == .chat && $0.residentBytes == nil && plan($0, free: free).need <= free })
            .max(by: { $0.bytes < $1.bytes }) {
            text += " \(other.name) (\(other.id)) fits now."
        }
        return text
    }
}
