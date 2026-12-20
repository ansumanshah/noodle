import Foundation
import NoodleModels

/// "Best for this Mac": what Noodle picks for a model, and the speed measured here. Nothing is estimated.
struct ModelBestSetup: Equatable {
    var quant: String?
    var split: String?
    var context: String?
    var speed: String

    /// `live` is the status of the running server; it wins over the saved record when it serves this model.
    static func make(_ model: LocalModel, live: LocalModelStatus, record: ModelSpeeds.Record?,
                     memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> ModelBestSetup {
        let running = live.model == model.id && live.phase == .ready ? live : nil
        let architecture = llamaArchitecture(model)
        let layers = running?.cpuMoELayers ?? record?.cpuMoELayers
        let experts = running?.expertLayers ?? record?.expertLayers
        var split = ModelUsage.gpu(cpuMoELayers: layers, expertLayers: experts)?.value
        if split == nil, architecture != nil, LlamaServer.cpuMoELayers(physicalMemory: memory) != nil {
            split = String(localized: "Chosen at start from free memory")
        }
        // llama.cpp's window is known before a first start; mlx-serve sizes its own.
        let tokens = running?.contextTokens ?? record?.contextTokens
            ?? architecture.map { LlamaServer.contextTokens(physicalMemory: memory, architecture: $0) }
        return ModelBestSetup(
            quant: quant(model), split: split,
            context: tokens.map { $0 % 1024 == 0 ? "\($0 / 1024)k" : "\($0)" },
            speed: record.map { String(localized: "\($0.tokensPerSecond.formatted(.number.precision(.fractionLength(0)))) tok/s, measured on this Mac") }
                ?? String(localized: "Not measured yet. Send a message to measure it."))
    }

    /// The GGUF tag of a Hub ID, else the "4-bit" or "Q4_K_M" its name carries.
    static func quant(_ model: LocalModel) -> String? {
        if let tag = model.id.split(separator: ":").dropFirst().last { return String(tag) }
        for text in [model.name, model.id] {
            if let found = text.range(of: #"\d+-bit|\d+bit|[Qq]\d(_[0-9A-Za-z]+)*"# + "(?![0-9A-Za-z.])", options: .regularExpression),
               found.lowerBound == text.startIndex || !text[text.index(before: found.lowerBound)].isLetter {
                return String(text[found])
            }
        }
        return nil
    }

    /// The architectures llama.cpp serves, told apart by ID since the app does not open the weights.
    static func llamaArchitecture(_ model: LocalModel) -> String? {
        guard model.backend == .llamaCPP else { return nil }
        let id = model.id.lowercased()
        if id.contains("qwen4") { return "qwen4exp" }
        if id.contains("glimmer") { return "muse-glimmer" }
        return id.contains("inkling-2") || id.contains("inkling2") ? "inkling2_loop" : nil
    }
}
