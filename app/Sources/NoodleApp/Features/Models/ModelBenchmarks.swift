import Foundation
import NoodleModels

/// Mac mini M4, 16 GB. Only complete, unit-tested function repairs can qualify for Coding.
struct ModelBenchmarks: Equatable, Sendable {
    struct Result: Hashable, Sendable {
        let rate: Double
        let peakMB: Double
        let solved: Int
        let firstPass: Int?
        let setup: String
        var unitTested = false
        var qualifiesForCoding: Bool {
            unitTested && solved >= 5 && (firstPass ?? 0) >= 4
        }
        func outranks(_ other: Self) -> Bool {
            if unitTested != other.unitTested { return unitTested }
            return (solved, firstPass ?? 0, rate, -peakMB) > (other.solved, other.firstPass ?? 0, other.rate, -other.peakMB)
        }
        var score: String { "\(solved)/\(firstPass == nil ? 12 : 6)" }
        var speed: String { String(localized: "\(rate.formatted(.number.precision(.fractionLength(1)))) tok/s") }
        var summary: String {
            if let firstPass { return String(localized: "\(score) solved · \(firstPass) on the first try") }
            return String(localized: "\(score) helper checks · \(speed)")
        }
    }

    // bench/model_pick.py, models-default-pick/summary.json. Short prompt median, ten warm requests.
    private static let helpers: [String: Result] = [
        "gemma4-e4b": .init(rate: 34.7, peakMB: 6339, solved: 12, firstPass: nil, setup: helperSetup),
        "qwen3.5-2b": .init(rate: 85.1, peakMB: 2406, solved: 11, firstPass: nil, setup: helperSetup),
        "qwen3.5-4b": .init(rate: 35.2, peakMB: 3920, solved: 12, firstPass: nil, setup: helperSetup)
    ]
    private static let helperSetup = "MLX · 4-bit · mlx-serve 26.11.4-pre-release.1"

    // Published aggregates at localmodel.run/api/benchmarks/mac-mini-m4-16gb.json.
    var runs = [
        Run(date: "2026-12-30", model: "hf.co/LiquidAI/LFM3-1.7B-GGUF:Q4_K_M", bytes: 1_099_627_808,
            result: Result(rate: 66.41, peakMB: 246, solved: 1, firstPass: 1, setup: "llama.cpp b13494 · 4K · q8_0")),
        Run(date: "2026-12-30", model: "hf.co/LiquidAI/LFM3-1.7B-GGUF:Q4_K_M", bytes: 1_099_627_808,
            result: Result(rate: 65.49, peakMB: 292, solved: 1, firstPass: 1, setup: "llama.cpp b13494 · 4K · f16")),
        // Same repairs on local weights. See bench/models-README.md.
        Run(date: "2026-12-30", model: "hf.co/LiquidAI/LFM3-1.7B-GGUF:Q4_K_M", bytes: 1_099_627_808,
            result: Result(rate: 61.48, peakMB: 571, solved: 0, firstPass: 0, setup: "mlx-serve 26.12.6 · 4K · f16")),
        Run(date: "2026-12-30", model: "hf.co/LiquidAI/LFM3-Audio-2B-GGUF:Q4_K_M", bytes: 1_403_437_856,
            result: Result(rate: 71.75, peakMB: 615, solved: 0, firstPass: 0, setup: "llama.cpp b13494 · 4K · q8_0")),
        Run(date: "2026-12-30", model: "hf.co/LiquidAI/LFM3-Audio-2B-GGUF:Q4_K_M", bytes: 1_403_437_856,
            result: Result(rate: 63.94, peakMB: 567, solved: 0, firstPass: 0, setup: "mlx-serve 26.12.6 · 4K · f16")),
        Run(date: "2026-12-30", model: "qwen3.5-4b", bytes: 3_061_129_077, backend: .mlx,
            result: Result(rate: 33.37, peakMB: 3099, solved: 2, firstPass: 1, setup: "mlx-serve 26.12.6 · MLX · 4K"))
    ]

    func coding(_ model: LocalModel) -> [Result] {
        guard model.source == nil, model.kind == .chat else { return [] }
        let matching = runs.filter { $0.model == model.id && $0.bytes == model.bytes && $0.backend == model.backend }
        let groups = Dictionary(grouping: matching, by: \.result.unitTested)
        return groups.values.flatMap { group in
            let newest = group.map(\.date).max()
            return group.filter { $0.date == newest }.map(\.result)
        }.sorted { $0.outranks($1) }
    }

    func comparisonDefault(_ models: [LocalModel]) -> LocalModel? {
        let installed = models.filter(\.installed)
        let pool = installed.isEmpty ? models : installed
        let measured = pool.compactMap { model in coding(model).first.map { (model, $0) } }
        return measured.min { $0.1.outranks($1.1) }?.0 ?? pool.first { helper($0) != nil } ?? pool.first
    }

    func reference(_ model: LocalModel) -> Result? {
        coding(model).first ?? helper(model)
    }

    func helper(_ model: LocalModel) -> Result? {
        guard model.source == nil, model.kind == .chat else { return nil }
        if model.backend == .mlx { return Self.helpers[model.id] }
        return nil
    }

    struct Run: Equatable, Sendable {
        let date: String
        let model: String
        let bytes: UInt64
        var backend: LocalModelBackend = .llamaCPP
        let result: Result
    }

    /// Only decode the local worker's summary. Never import prompts, model answers or paths.
    private struct Record: Decodable {
        struct Receipt: Decodable { let logicalID: String; let bytes: UInt64 }
        struct Report: Decodable {
            let model, server, cache, peakFootprint: String
            let context, total, solved, firstPass: Int
            let firstFileBytes: UInt64
            let medianDecodeTps, swapGrowthMib: Double
            let constrained: Bool
            let stop: String?
            let suite: String?
            let maxTokens, seed, cpuMoe: Int?
            let thinking, mappedCpu: Bool?
            let temperature, seconds: Double?
            let outcomes: [Int]?

            var verifiedBugFix: Bool {
                guard suite == "python-bugfix-v1", maxTokens == 2048, thinking == true, seed == 7,
                      temperature == 0, (seconds ?? 0) > 0, let outcomes, outcomes.count == 6,
                      outcomes.allSatisfy({ (0...2).contains($0) }) else { return false }
                return outcomes.count(where: { $0 == 1 }) == firstPass && outcomes.count(where: { $0 != 0 }) == solved
            }
        }
        let hardware, chip, date, engine: String
        let memory: UInt64
        let packBytes: UInt64?
        let receipt: Receipt
        let report: Report

        func run(bugFix: Bool) -> Run? {
            let r = report
            let mlx = engine == "mlx-serve" && r.cache == "default"
            let bytes = packBytes ?? receipt.bytes
            let dory = r.model == LlamaServer.doryID
            let cache = dory ? "f16" : "q8_0"
            if dory || r.model == LlamaServer.frogID {
                guard bugFix, engine == "llama.cpp", bytes == receipt.bytes,
                      bytes == (dory ? 2_693_927_648 : 2_736_583_328), r.cpuMoe != 99 else { return nil }
            }
            guard hardware == "Mac16,10", chip == "Apple M4", memory == 16 << 30,
                  (engine == "llama.cpp" && r.server == (dory ? LlamaServer.doryVersion : LlamaServer.version))
                    || (engine == "mlx-serve" && r.server == MLXServeRuntime.version),
                  receipt.logicalID == r.model,
                  receipt.bytes > 0, r.firstFileBytes == receipt.bytes, bytes >= receipt.bytes,
                  engine == "mlx-serve" ? (mlx || r.cache == "f16") : ["q8_0", "f16"].contains(r.cache),
                  r.context == 4096, !r.constrained, r.stop == nil, r.total == 6,
                  (0...6).contains(r.solved), (0...r.solved).contains(r.firstPass),
                  r.medianDecodeTps > 0, (0...192).contains(r.swapGrowthMib),
                  let peak = Double(r.peakFootprint.prefix { $0.isNumber || $0 == "." }), peak > 0, peak.isFinite,
                  r.peakFootprint.hasSuffix(" MB") || r.peakFootprint.hasSuffix(" GB") else { return nil }
            let mb = r.peakFootprint.hasSuffix(" GB") ? peak * 1024 : peak
            var setup = mlx ? "\(engine) \(r.server) · MLX · 4K" : "\(engine) \(r.server) · 4K · \(r.cache)"
            if bugFix {
                guard r.verifiedBugFix, packBytes != nil, r.medianDecodeTps < 10000 else { return nil }
                if mlx {
                    // The MLX receipt identifies the first file (often the chat template).
                    // Match the library model against the size of the complete pinned folder.
                    guard r.cpuMoe == nil, r.mappedCpu != true else { return nil }
                } else if r.mappedCpu == true {
                    guard engine == "llama.cpp", r.cache == cache, r.cpuMoe == nil else { return nil }
                    setup += " · CPU mmap"
                } else {
                    guard engine == "llama.cpp", r.cache == cache, let layers = r.cpuMoe, layers == 0 || layers == 99 else { return nil }
                    setup += layers == 0 ? " · GPU" : " · CPU MoE"
                }
            } else if r.suite != nil || r.maxTokens != nil {
                return nil
            }
            return Run(date: date, model: r.model, bytes: bytes, backend: mlx ? .mlx : .llamaCPP,
                       result: .init(rate: r.medianDecodeTps, peakMB: mb, solved: r.solved, firstPass: r.firstPass,
                                     setup: setup, unitTested: bugFix))
        }
    }

    @concurrent static func load(home: URL) async -> Self {
        var data = Self()
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let files = ["bugfix", "m4", "vault"].flatMap { name -> [URL] in
            let folder = home.appending(path: "benchmarks").appending(path: name)
            let entries = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
            return Array(entries.filter { $0.lastPathComponent.hasPrefix("20") && $0.pathExtension == "json" }
                .sorted { $0.lastPathComponent > $1.lastPathComponent }.prefix(128))
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        if let url = Bundle.main.url(forResource: "m4-bugfix", withExtension: "json")
            ?? Bundle.module.url(forResource: "m4-bugfix", withExtension: "json"),
           let bytes = try? Data(contentsOf: url),
           let published = try? decoder.decode([Record].self, from: bytes) {
            data.runs += published.compactMap { $0.run(bugFix: true) }
        }
        for file in files {
            if Task.isCancelled { break }
            guard let info = try? file.resourceValues(forKeys: keys), info.isRegularFile == true,
                  info.isSymbolicLink == false, let size = info.fileSize, size <= 512 * 1024,
                  let bytes = try? Data(contentsOf: file), let record = try? decoder.decode(Record.self, from: bytes),
                  file.lastPathComponent.hasPrefix(record.date + "-"),
                  let run = record.run(bugFix: file.deletingLastPathComponent().lastPathComponent == "bugfix") else { continue }
            data.runs.removeAll {
                $0.model == run.model && $0.bytes == run.bytes && $0.backend == run.backend
                    && $0.date == run.date && $0.result.setup == run.result.setup
            }
            data.runs.append(run)
        }
        if LlamaServer.doryExecutable(in: home.appending(path: "models")) == nil {
            data.runs.removeAll { $0.model == LlamaServer.doryID }
        }
        return data
    }
}
