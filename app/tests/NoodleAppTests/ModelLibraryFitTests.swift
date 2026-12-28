import Testing
@testable import NoodleApp
import NoodleModels

@MainActor @Suite struct ModelLibraryFitTests {
    /// Sizes from the catalog and website/src/lib/model-fit.ts.
    static func gb(_ value: Double) -> UInt64 { UInt64(value * 1e9) }
    static let catalog: [LocalModel] = [
        LocalModel(id: "qwen3-0.6b-mlx", name: "Qwen 3 0.6B", bytes: gb(0.35), installed: false, downloadable: true, backend: .mlx),
        LocalModel(id: "qwen3.5-2b", name: "Qwen 3.5 2B", bytes: gb(1.75), installed: false, downloadable: true, backend: .mlx),
        LocalModel(id: "gemma4", name: "Gemma 4 E2B", bytes: gb(3.35), installed: false, downloadable: true),
        LocalModel(id: "qwen3.5-4b", name: "Qwen 3.5 4B", bytes: gb(2.9), installed: false, downloadable: true, backend: .mlx),
        LocalModel(id: "gemma4-e4b", name: "Gemma 4 E4B", bytes: gb(5.18), installed: false, downloadable: true, backend: .mlx),
        LocalModel(id: "hf.co/unsloth/Qwen3.5-9B-GGUF:Q4_K_M", name: "Qwen 3.5 9B", bytes: gb(5.7), installed: false, downloadable: true),
        LocalModel(id: "hf.co/unsloth/Qwen4-35B-A3B-GGUF:UD-IQ1_S", name: "Qwen 4 35B · 1-bit", bytes: gb(21.27),
                   installed: false, downloadable: true, residentBytes: 9_752_076_384),
        LocalModel(id: "gemma4-12b", name: "Gemma 4 12B", bytes: gb(6.77), installed: false, downloadable: true, backend: .mlx),
        LocalModel(id: "gemma4-26b-a4b", name: "Gemma 4 26B-A4B", bytes: gb(15.37), installed: false, downloadable: true, backend: .mlx),
    ]
    static let qwen4 = catalog[6]

    private func tiers(_ gib: UInt64, installed: Set<String> = []) -> [ModelTier: [String]] {
        let list = Self.catalog.map { m in
            installed.contains(m.id)
                ? LocalModel(id: m.id, name: m.name, bytes: m.bytes, installed: true, downloadable: true, backend: m.backend, residentBytes: m.residentBytes)
                : m
        }
        let s = ModelLibraryPolicy.sections(list, totalMemory: gib << 30, bandwidth: 120, picks: false)
        return Dictionary(uniqueKeysWithValues: s.tiers.map { ($0.tier, $0.models.map(\.id)) })
    }

    @Test func aKnownContextCacheCountsAndASmallerContextIsTight() {
        var model = LocalModel(id: "small", name: "Small", bytes: 396_705_472, installed: true, downloadable: false)
        #expect(abs((ModelLibraryPolicy.libraryFit(model, totalMemory: 16 << 30)?.neededGB ?? 0) - 0.96) < 0.01)
        model.contextCost = ModelContextCost(bytesPerToken: 60_928, window: 32768)
        let fit = ModelLibraryPolicy.libraryFit(model, totalMemory: 16 << 30)
        #expect(abs((fit?.neededGB ?? 0) - 2.89) < 0.01 && fit?.tier == .well)
        #expect(ModelLibraryPolicy.fit(model, totalMemory: 16 << 30) == .good)
        // 11 GB to give: the full context needs 13.1 GB, half of it 6.6 GB.
        model.contextCost = ModelContextCost(bytesPerToken: 372_000, window: 32768)
        #expect(ModelLibraryPolicy.libraryFit(model, totalMemory: 16 << 30)?.tier == .tight)
        #expect(ModelLibraryPolicy.fit(model, totalMemory: 16 << 30) == .tight)
        #expect(ModelLibraryPolicy.budgetLabel(model, totalMemory: 16 << 30, containerBytes: 0) == nil)
    }

    @Test func tiersAt8GB() {
        let t = tiers(8)
        #expect(t[.well] == ["qwen3-0.6b-mlx"])
        #expect(t[.tight] == ["qwen3.5-2b"])
        #expect(Set(t[.big] ?? []) == ["gemma4", "qwen3.5-4b", "gemma4-e4b", "hf.co/unsloth/Qwen3.5-9B-GGUF:Q4_K_M",
                                       "hf.co/unsloth/Qwen4-35B-A3B-GGUF:UD-IQ1_S", "gemma4-12b", "gemma4-26b-a4b"])
    }

    @Test func tiersAt16GBOrderByRankThenLightest() {
        let t = tiers(16)
        // Qwen 4 needs 9.752 * 1.15 + 0.5 = 11.7 GB of its resident shard: over 11 GB usable, but its measured minimum is 16 GB.
        #expect(t[.well] == ["gemma4-e4b", "gemma4-12b", "qwen3.5-4b", "hf.co/unsloth/Qwen3.5-9B-GGUF:Q4_K_M", "gemma4", "qwen3.5-2b",
                             "qwen3-0.6b-mlx"])
        #expect(t[.tight] == ["hf.co/unsloth/Qwen4-35B-A3B-GGUF:UD-IQ1_S"])
        #expect(t[.big] == ["gemma4-26b-a4b"])   // 15.37 * 1.15 + 0.5 = 18.2 GB, over 11 GB usable
    }

    @Test func modelThatDoesNotFitSaysWhyInPlainWords() throws {
        let big = try #require(Self.catalog.first { $0.id == "gemma4-26b-a4b" })
        let fit = ModelLibraryPolicy.libraryFit(big, totalMemory: 16 << 30)
        #expect(ModelLibraryPolicy.fitReason(fit, totalMemory: 16 << 30) == "Needs 18.2 GB of memory; this Mac can give models about 11 GB")
        let small = ModelLibraryPolicy.libraryFit(Self.catalog[0], totalMemory: 16 << 30)
        #expect(ModelLibraryPolicy.fitReason(small, totalMemory: 16 << 30) == nil)
        #expect(ModelLibraryPolicy.fitReason(nil) == nil)
    }

    @Test func qwen4CountsOnlyItsResidentShard() {
        // Whole file: 21.27 * 1.15 + 0.5 = 24.96 GB, too big at 24 GB. Resident shard: 11.7 GB <= 0.8 * 19.
        #expect(ModelLibraryPolicy.libraryFit(Self.qwen4, totalMemory: 24 << 30)?.tier == .well)
        #expect(ModelLibraryPolicy.libraryFit(Self.qwen4, totalMemory: 16 << 30)?.tier == .tight)
        #expect(ModelLibraryPolicy.libraryFit(Self.qwen4, totalMemory: 8 << 30)?.tier == .big)
        #expect((ModelLibraryPolicy.libraryFit(Self.qwen4, totalMemory: 24 << 30)?.neededGB ?? 99) < 12)
    }

    @Test func everythingRunsWellAt24And64GB() {
        #expect(tiers(24)[.big] == nil)
        let t = tiers(64)
        #expect(t[.well]?.count == Self.catalog.count)
        #expect(t[.tight] == nil && t[.big] == nil)
    }

    @Test func installedNeverReadsTooBigAndSortsFirst() {
        let t = tiers(8, installed: ["gemma4-e4b"])
        #expect(t[.tight] == ["gemma4-e4b", "qwen3.5-2b"])
    }

    @Test func picksFollowRankAndSkipTooBig() {
        let at16 = ModelLibraryPolicy.sections(Self.catalog, totalMemory: 16 << 30, bandwidth: 120, picks: true)
        #expect(at16.picked.map(\.id) == ["gemma4-e4b", "gemma4-12b", "qwen3.5-4b", "hf.co/unsloth/Qwen3.5-9B-GGUF:Q4_K_M", "gemma4"])
        #expect(at16.tiers.flatMap(\.models).count == 4)   // picks are not repeated below
        let at8 = ModelLibraryPolicy.sections(Self.catalog, totalMemory: 8 << 30, bandwidth: 120, picks: true)
        #expect(at8.picked.map(\.id) == ["qwen3.5-2b"])
    }

    @Test func wordsPerSecondMatchesTheSite() {
        // M4 (120 GB/s): 120 / 5.18 * 0.45 = 10.4 -> 10; Qwen 4 reads 0.84 GB per word: 64.3 -> 65.
        #expect(ModelLibraryPolicy.libraryFit(Self.catalog[4], totalMemory: 16 << 30, bandwidth: 120)?.wordsPerSecond == 10)
        #expect(ModelLibraryPolicy.libraryFit(Self.qwen4, totalMemory: 16 << 30, bandwidth: 120)?.wordsPerSecond == 25)
        #expect(ModelLibraryPolicy.bandwidth(chip: "Apple M4 Pro") == 273)
        #expect(ModelLibraryPolicy.bandwidth(chip: "Mystery") == 120)
    }
}
