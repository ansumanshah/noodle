import Foundation

/// Memory the context cache of a GGUF takes on the engine Noodle starts it with, which reserves all of it at load.
public struct ModelContextCost: Codable, Sendable, Equatable {
    /// The smallest context Noodle steps down to: room for a system prompt and a short chat.
    public static let smallestWindow = 4096

    /// Bytes per token of context, counting every sequence the engine reserves.
    public let bytesPerToken: UInt64
    /// The context the engine starts with when nothing asks for a smaller one.
    public let window: Int

    public init(bytesPerToken: UInt64, window: Int) {
        self.bytesPerToken = bytesPerToken
        self.window = window
    }

    public func bytes(window: Int) -> UInt64 {
        let (bytes, overflow) = bytesPerToken.multipliedReportingOverflow(by: UInt64(max(0, window)))
        return overflow ? .max : bytes
    }

    /// The next context to try after `window` did not fit: half of it. Nil at the smallest, or when half would be
    /// less than `chosen`, the size a person asked to keep.
    public static func smaller(than window: Int, keeping chosen: Int? = nil) -> Int? {
        let half = window / 2
        return half >= max(smallestWindow, chosen ?? 0) ? half : nil
    }

    /// Every context this model may start with, largest first.
    public func windows(keeping chosen: Int? = nil) -> [Int] {
        Array(sequence(first: window) { Self.smaller(than: $0, keeping: chosen) })
    }
}

extension LlamaServer {
    /// nil when the header does not say what a token takes: no cache keys, a sliding window, or layers that keep no
    /// cache (a hybrid model), which `kvBytesPerToken` would count as if they did.
    public static func contextCost(ofGGUF url: URL, physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> ModelContextCost? {
        guard let perToken = kvBytesPerToken(ofGGUF: url), let architecture = architecture(ofGGUF: url) else { return nil }
        let hybrid = keys(ofGGUF: url).contains {
            $0 == "\(architecture).full_attention_interval" || $0.hasPrefix("\(architecture).ssm.") || $0.hasSuffix(".recurrent_layers")
        }
        guard !hybrid else { return nil }
        if handles(url, physicalMemory: physicalMemory) {
            // One pool shared by every slot (`--kv-unified`), so parallel requests do not multiply it. q8_0 is 17/32 of F16.
            return ModelContextCost(bytesPerToken: perToken / 32 * 17,
                                    window: contextTokens(physicalMemory: physicalMemory, architecture: architecture, kvBytesPerToken: perToken))
        }
        let (bytes, overflow) = perToken.multipliedReportingOverflow(by: mlxServeSequences)
        return ModelContextCost(bytesPerToken: overflow ? .max : bytes,
                                window: MLXServeLaunch.contextTokens(for: .llamaCPP, physicalMemory: physicalMemory))
    }
}
