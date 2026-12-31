import Foundation
import NoodleModels
import Testing
@testable import NoodleApp

@MainActor @Suite struct ModelRecommendationTests {
    static let liquid = LocalModel(id: "hf.co/LiquidAI/LFM3-1.7B-GGUF:Q4_K_M", name: "LFM3-1.7B · Q4_K_M",
                                   bytes: 1_099_627_808, installed: true, downloadable: true)
    static let gemma = LocalModel(id: "gemma4-e4b", name: "Gemma 4 E4B · 4-bit", bytes: 5_179_239_349,
                                  installed: true, downloadable: true, backend: .mlx)
    static let small = LocalModel(id: "qwen3.5-2b", name: "Qwen 3.5 2B · 4-bit", bytes: 1_749_079_691,
                                  installed: true, downloadable: true, backend: .mlx)

    private func pick(_ goal: ModelGoal, containers: UInt64 = 0, speeds: ModelSpeeds = .init(home: nil)) throws -> ModelRecommendation {
        try #require(ModelRecommendation.pick([Self.gemma, Self.small, Self.liquid], goal: goal,
                                               memory: .init(total: 16 << 30, containers: containers), benchmarks: .init(), speeds: speeds))
    }

    @Test func keepsTheTwoSuitesAndEnginesSeparate() throws {
        let data = ModelBenchmarks()
        #expect(data.coding(Self.liquid).map(\.peakMB) == [246, 292, 571])
        #expect(data.coding(Self.liquid).first?.score == "1/6")
        let qwen = LocalModel(id: "qwen3.5-4b", name: "Qwen", bytes: 3_061_129_077,
                              installed: true, downloadable: true, backend: .mlx)
        #expect(data.helper(qwen)?.score == "12/12")
        #expect(data.reference(qwen)?.score == "2/6")
        #expect(data.comparisonDefault([Self.liquid, Self.small, qwen])?.id == qwen.id)
        #expect(ModelRecommendation.pick([qwen, Self.liquid, Self.small], goal: .coding,
                                         memory: .init(total: 16 << 30, containers: 0), benchmarks: data, speeds: .init(home: nil)) == nil)
        let general = try pick(.everyday)
        #expect(general.model.id == Self.gemma.id)
        #expect(general.reference?.score == "12/12")
        #expect(try pick(.speed).model.id == Self.small.id)
        #expect(try pick(.memory).model.id == Self.liquid.id)
        #expect(try pick(.everyday, containers: 8_000_000_000).model.id == Self.small.id)
        var speeds = ModelSpeeds(home: nil)
        speeds.record(.init(tokensPerSecond: 31), model: Self.gemma.id)
        #expect(try pick(.speed, speeds: speeds).model.id == Self.gemma.id)
    }

    @Test func requiresBothQualityFloorsBeforeRankingModelsAndEngines() throws {
        var data = ModelBenchmarks()
        func add(_ model: LocalModel, solved: Int, first: Int, rate: Double, engine: String) {
            data.runs.append(.init(date: "2027-01-01", model: model.id, bytes: model.bytes, backend: model.backend,
                                   result: .init(rate: rate, peakMB: 600, solved: solved, firstPass: first,
                                                 setup: engine, unitTested: true)))
        }
        func candidate() -> ModelRecommendation? {
            ModelRecommendation.pick([Self.liquid, Self.small], goal: .coding,
                                     memory: .init(total: 16 << 30, containers: 0), benchmarks: data, speeds: .init(home: nil))
        }
        #expect(candidate() == nil)
        add(Self.liquid, solved: 6, first: 3, rate: 100, engine: "retry-heavy")
        add(Self.small, solved: 4, first: 4, rate: 120, engine: "fast")
        #expect(candidate() == nil)
        add(Self.liquid, solved: 5, first: 4, rate: 51, engine: "steady")
        let pick = try #require(candidate())
        #expect(pick.reference?.setup == "steady")
        #expect(pick.settings.temperature == 0)
        #expect(pick.settings.contextLength == 4096)
        #expect(pick.settings.maxTokens == 2048)
        #expect(pick.settings.thinking == true)
        #expect(!pick.settings.usesTools)
        add(Self.small, solved: 5, first: 5, rate: 25, engine: "accurate")
        #expect(candidate()?.reference?.setup == "accurate")
        add(Self.liquid, solved: 5, first: 5, rate: 28, engine: "faster")
        #expect(candidate()?.reference?.setup == "faster")
    }

    @Test func longRepairsRequireAllOutcomesAndSurviveNewerShortScores() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let directory = root.appending(path: "benchmarks/bugfix")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = LocalModel(id: "fixture", name: "Split", bytes: 21_272_334_624, installed: false,
                               downloadable: true, residentBytes: 9_752_076_384)
        let raw = """
        {"date":"2026-12-29","hardware":"Mac16,10","memory":17179869184,"chip":"Apple M4","engine":"llama.cpp",
        "receipt":{"logicalID":"fixture","bytes":9752076384},"packBytes":21272334624,
        "report":{"model":"fixture","server":"b13494","cache":"q8_0","context":4096,"total":6,"first_pass":4,
        "solved":5,"first_file_bytes":9752076384,"median_decode_tps":31.2,"swap_growth_mib":0,"constrained":false,
        "peak_footprint":"1.5 GB","suite":"python-bugfix-v1","max_tokens":2048,"outcomes":[1,2,1,1,0,1],
        "thinking":true,"seed":7,"temperature":0,"seconds":70.2,"cpu_moe":0}}
        """
        let file = directory.appending(path: "2026-12-29-test.json")
        for (key, wrong) in [("2048", "128"), ("1,2,1,1,0,1", "1,1,1,1,1,1"), ("true", "false"),
                             ("python-bugfix-v1", "unknown"), ("1,2,1,1,0,1", "1,2,1,1,0")] {
            try Data(raw.replacingOccurrences(of: key, with: wrong).utf8).write(to: file)
            let data = await ModelBenchmarks.load(home: root)
            #expect(data.coding(model).isEmpty)
        }
        try Data(raw.utf8).write(to: file)
        var data = await ModelBenchmarks.load(home: root)
        data.runs.append(.init(date: "2026-12-30", model: model.id, bytes: model.bytes,
                               result: .init(rate: 82, peakMB: 600, solved: 6, firstPass: 6, setup: "short")))
        #expect(data.coding(model).map(\.score) == ["5/6", "6/6"])
        #expect(data.coding(model).last?.qualifiesForCoding == false)
        func pick(_ containers: UInt64) -> ModelRecommendation? {
            ModelRecommendation.pick([Self.liquid, model], goal: .coding, memory: .init(total: 16 << 30, containers: containers),
                                     benchmarks: data, speeds: .init(home: nil))
        }
        #expect(pick(0)?.model.id == model.id)
        #expect(pick(1 << 30) == nil)

        let dory = LocalModel(id: LlamaServer.doryID, name: "Dory", bytes: 2_693_927_648, installed: false, downloadable: true)
        let report = raw.replacingOccurrences(of: "fixture", with: dory.id)
            .replacingOccurrences(of: "9752076384", with: String(dory.bytes))
            .replacingOccurrences(of: "21272334624", with: String(dory.bytes))
            .replacingOccurrences(of: "q8_0", with: "f16")
        try Data(report.replacingOccurrences(of: "b13494", with: LlamaServer.doryVersion).utf8).write(to: file)
        let withoutServer = await ModelBenchmarks.load(home: root)
        #expect(withoutServer.coding(dory).isEmpty)
        let server = root.appending(path: "models/llama-dory/dory-c7a20095/llama-server")
        try FileManager.default.createDirectory(at: server.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: server)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: server.path)
        let valid = await ModelBenchmarks.load(home: root)
        #expect(valid.coding(dory).first?.qualifiesForCoding == true)
        try Data(report.utf8).write(to: file)
        let wrongBuild = await ModelBenchmarks.load(home: root)
        #expect(wrongBuild.coding(dory).isEmpty)
    }

    @Test func codingMatchesTheWholeMLXPackAndSeparatesCPUProfiles() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let directory = home.appending(path: "benchmarks/bugfix")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let raw = """
        {"date":"2027-01-02","hardware":"Mac16,10","memory":17179869184,"chip":"Apple M4","engine":"mlx-serve",
        "receipt":{"logicalID":"fixture","bytes":17336},"packBytes":5179239349,
        "report":{"model":"fixture","server":"26.12.6","cache":"default","context":4096,"total":6,"first_pass":4,
        "solved":5,"first_file_bytes":17336,"median_decode_tps":31.2,"swap_growth_mib":0,"constrained":false,
        "peak_footprint":"1.5 GB","suite":"python-bugfix-v1","max_tokens":2048,"outcomes":[1,2,1,1,0,1],
        "thinking":true,"seed":7,"temperature":0,"seconds":70.2,"cpu_moe":null}}
        """
        let file = directory.appending(path: "2027-01-02-fixture.json")
        try Data(raw.utf8).write(to: file)
        let mlx = LocalModel(id: "fixture", name: "MLX", bytes: Self.gemma.bytes, installed: true, downloadable: false, backend: .mlx)
        let tiny = LocalModel(id: "fixture", name: "Partial", bytes: 17336, installed: true, downloadable: false, backend: .mlx)
        let data = await ModelBenchmarks.load(home: home)
        #expect(data.coding(mlx).first?.qualifiesForCoding == true)
        #expect(data.coding(tiny).isEmpty)
        let cpu = raw.replacingOccurrences(of: "mlx-serve", with: "llama.cpp")
            .replacingOccurrences(of: "26.12.6", with: "b13494").replacingOccurrences(of: "default", with: "q8_0")
            .replacingOccurrences(of: #""cpu_moe":null"#, with: #""cpu_moe":null,"mapped_cpu":true"#)
        let gguf = LocalModel(id: "fixture", name: "GGUF", bytes: Self.gemma.bytes, installed: true, downloadable: false)
        try Data(cpu.utf8).write(to: file)
        let mapped = await ModelBenchmarks.load(home: home)
        #expect(mapped.coding(gguf).first?.setup.contains("CPU mmap") == true)
        #expect(mapped.coding(mlx).isEmpty)
        try Data(cpu.replacingOccurrences(of: "null", with: "99").utf8).write(to: file)
        let invalid = await ModelBenchmarks.load(home: home)
        #expect(invalid.coding(gguf).isEmpty)
    }

    @Test func noScoreForOtherWeightsAndNoUnsafePick() {
        let other = LocalModel(id: Self.liquid.id, name: "LFM", bytes: 11, installed: true, downloadable: true)
        let gguf = LocalModel(id: Self.gemma.id, name: "Gemma", bytes: 10, installed: true, downloadable: true)
        #expect(ModelBenchmarks().reference(other) == nil)
        #expect(ModelBenchmarks().reference(gguf) == nil)
        let huge = LocalModel(id: "huge", name: "Huge", bytes: 18 << 30, installed: true, downloadable: false)
        var unsupported = Self.gemma
        unsupported.unsupported = "Not supported"
        let audio = LocalModel(id: "asr", name: "Speech", bytes: 100, installed: true, downloadable: false, kind: .speechToText)
        #expect(ModelRecommendation.pick([huge, unsupported, audio], goal: .coding,
                                         memory: .init(total: 16 << 30, containers: 0), benchmarks: .init(), speeds: .init(home: nil)) == nil)
    }

    @Test func localWorkerUpdatesOnlyTheMatchingHardwareAndPack() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let directory = root.appending(path: "benchmarks/m4")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let raw = """
        {"date":"2026-12-29","hardware":"Mac16,10","memory":17179869184,"chip":"Apple M4","engine":"llama.cpp",
         "receipt":{"logicalID":"fixture","bytes":1234},
         "report":{"model":"fixture","server":"b13494","cache":"f16","context":4096,"total":6,"first_pass":2,
         "solved":3,"first_file_bytes":1234,"median_decode_tps":31.2,"swap_growth_mib":0,"constrained":false,"peak_footprint":"1.5 GB"}}
        """
        let file = directory.appending(path: "2026-12-29-test.json")
        let model = LocalModel(id: "fixture", name: "Fixture", bytes: 1234, installed: true, downloadable: false)
        for text in [raw.replacingOccurrences(of: "Apple M4", with: "Apple M3"), raw.replacingOccurrences(of: "4096", with: "8192"),
                     raw.replacingOccurrences(of: "b13494", with: "other"), "{}"] {
            try Data(text.utf8).write(to: file)
            let results = await ModelBenchmarks.load(home: root)
            #expect(results.reference(model) == nil)
        }
        try Data(raw.utf8).write(to: file)
        let result = await ModelBenchmarks.load(home: root).reference(model)
        #expect(result?.peakMB == 1536)
        #expect(result?.score == "3/6")
        let vault = root.appending(path: "benchmarks/vault")
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        let native = raw.replacingOccurrences(of: "llama.cpp", with: "mlx-serve")
            .replacingOccurrences(of: "b13494", with: "26.12.6")
            .replacingOccurrences(of: "f16", with: "default")
            .replacingOccurrences(of: "\"solved\":3", with: "\"solved\":5")
        try Data(native.utf8).write(to: vault.appending(path: file.lastPathComponent))
        let updated = await ModelBenchmarks.load(home: root)
        let mlx = LocalModel(id: "fixture", name: "MLX", bytes: 1234, installed: true, downloadable: false, backend: .mlx)
        #expect(updated.reference(mlx)?.score == "5/6")
        #expect(updated.reference(model)?.score == "3/6")
    }
}
