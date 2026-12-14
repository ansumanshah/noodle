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

    /// Memory a model needs: weights plus 15% for context and buffers, plus 0.5 GB (the library's figure).
    public static func need(modelBytes: UInt64) -> UInt64 { modelBytes / 100 * 115 + 500_000_000 }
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

    public static func fit(need: UInt64, totalMemory: UInt64, containerBytes: UInt64) -> Fit {
        let budget = bytes(totalMemory: totalMemory)
        if need > budget { return .tooBig }
        return need > budget - min(budget, containerBytes) ? .fitsIfContainersStop : .fits
    }

    /// Models with `residentBytes` stream from disk and were measured to load beside a VM (ADR 0025), so the formula
    /// does not apply. shortcut: image and video models keep their own check (`ModelMemoryFit`).
    public static func fit(_ model: LocalModel, totalMemory: UInt64, containerBytes: UInt64) -> Fit {
        if model.residentBytes != nil || model.kind == .imageGeneration || model.kind == .videoGeneration || model.bytes == 0 {
            return .fits
        }
        return fit(need: need(modelBytes: model.bytes), totalMemory: totalMemory, containerBytes: containerBytes)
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
        let free = budget - min(budget, containerBytes)
        if let other = alternatives.filter({ $0.kind == .chat && $0.residentBytes == nil && self.need(modelBytes: $0.bytes) <= free })
            .max(by: { $0.bytes < $1.bytes }) {
            text += " \(other.name) (\(other.id)) fits now."
        }
        return text
    }
}
