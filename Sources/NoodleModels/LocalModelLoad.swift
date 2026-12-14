import Foundation

/// Where a cold load is. Only what the runtime itself reports: llama-server gives a fraction on `/models/sse`,
/// mlx-serve only logs its stages.
public struct LocalModelLoad: Codable, Sendable, Equatable {
    public enum Stage: String, Codable, Sendable { case reading, preparing }

    public let stage: Stage
    /// 0...1 of the weights read; nil when the runtime gives no figure.
    public let fraction: Double?

    public init(stage: Stage, fraction: Double? = nil) {
        self.stage = stage
        self.fraction = fraction
    }

    /// The newest `status_change` event of llama-server's `/models/sse`; nil once loaded or with no progress in it.
    public static func fromEvents(_ text: String) -> LocalModelLoad? {
        for line in text.split(whereSeparator: \.isNewline).reversed() where line.hasPrefix("data:") {
            guard let event = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8)) as? [String: Any],
                  let data = event["data"] as? [String: Any] else { continue }
            guard data["status"] as? String == "loading",
                  let value = (data["progress"] as? [String: Any])?["value"] as? Double else { return nil }
            // Every tensor is in: what is left is the warm-up run on the GPU.
            return value >= 1 ? .init(stage: .preparing) : .init(stage: .reading, fraction: max(0, value))
        }
        return nil
    }

    /// The load mlx-serve's log is in the middle of; nil before one starts and after it is ready. MLX folders and
    /// GGUF files (its embedded llama.cpp) log different lines; both are taken from 26.12.3.
    public static func fromLog(_ text: String) -> LocalModelLoad? {
        var load: LocalModelLoad?
        for line in text.split(whereSeparator: \.isNewline) {
            if line.contains("[registry] model id="), line.contains(" ready") {
                load = nil
            } else if line.hasPrefix("[preflight] weights") || line.hasPrefix("[llama] opening engine:")
                        || (line.hasPrefix("Loading ") && line.contains(".safetensors")) {
                load = .init(stage: .reading)
            } else if line.hasPrefix("[llama] engine ready") || (line.hasPrefix("Loaded ") && line.contains("weights from")) {
                load = .init(stage: .preparing)
            }
        }
        return load
    }
}
