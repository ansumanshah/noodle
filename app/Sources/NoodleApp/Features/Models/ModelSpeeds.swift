import Foundation
import NoodleModels

/// Decode speed measured on this Mac, per model and Mac configuration, in `<home>/models/measured-speeds.json`.
struct ModelSpeeds {
    struct Record: Codable, Equatable {
        var tokensPerSecond: Double
        var contextTokens: Int?
        var cpuMoELayers: Int?
        var expertLayers: Int?
    }

    /// Shorter replies are mostly start-up noise.
    static let minimumTokens = 20

    private var records: [String: Record] = [:]
    private let file: URL?
    let mac: String

    /// A nil home keeps records in memory, for previews and tests.
    init(home: URL?, mac: String = ModelSpeeds.thisMac()) {
        self.mac = mac
        file = home?.appendingPathComponent("models/measured-speeds.json")
        if let file, let data = try? Data(contentsOf: file) {
            records = (try? JSONDecoder().decode([String: Record].self, from: data)) ?? [:]
        }
    }

    subscript(model: String) -> Record? { records[mac + "|" + model] }

    mutating func record(_ record: Record, model: String) {
        guard record.tokensPerSecond.isFinite, record.tokensPerSecond > 0 else { return }
        records[mac + "|" + model] = record
        guard let file, let data = try? JSONEncoder().encode(records) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    /// "Apple M4|16": a chip or memory change starts fresh.
    static func thisMac(memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> String {
        "\(ModelLibraryPolicy.chipName())|\(memory >> 30)"
    }
}

extension ModelsPageStore {
    /// Keeps the speed of a finished reply with the launch it ran under.
    func recordSpeed(model: String?) {
        guard !demo, let model, status.model == model, let metrics = generationMetrics,
              (metrics.outputTokens ?? 0) >= ModelSpeeds.minimumTokens, let rate = metrics.decodeTokensPerSecond else { return }
        speeds.record(.init(tokensPerSecond: rate, contextTokens: status.contextTokens,
                            cpuMoELayers: status.cpuMoELayers, expertLayers: status.expertLayers), model: model)
    }
}
