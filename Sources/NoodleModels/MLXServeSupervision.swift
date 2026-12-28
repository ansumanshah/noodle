import Foundation
import NoodleCore

/// Restart policy for an unexpectedly exited runtime: 1 s, 2 s, 4 s ... capped at 30 s, and give up on the
/// fifth crash within ten minutes. The caller passes the time, so tests need no clock.
public struct MLXServeCrashPolicy: Sendable {
    public enum Decision: Equatable, Sendable {
        case restart(after: TimeInterval)
        case giveUp
    }

    public static let window: TimeInterval = 600
    public static let limit = 5
    public static let maxDelay: TimeInterval = 30
    private var crashes: [Date] = []
    private let baseDelay: TimeInterval

    public init(baseDelay: TimeInterval = 1) { self.baseDelay = baseDelay }

    public mutating func recordCrash(at now: Date) -> Decision {
        crashes = crashes.filter { now.timeIntervalSince($0) < Self.window } + [now]
        guard crashes.count < Self.limit else { return .giveUp }
        return .restart(after: min(Self.maxDelay, baseDelay * pow(2, Double(crashes.count - 1))))
    }
}

/// mlx-serve answers HTTP 400 with "GPU memory" in the message when its admission check refuses a request.
/// Only a shortfall that says what "is available" can pass once memory frees up; "even after freeing" the prefix
/// cache means the prompt can never fit, which is a different problem (start a new chat or a shorter prompt).
public enum LocalModelMemoryRefusal {
    public static let message = "This Mac is short on memory right now. Close some apps or try a smaller model."

    // shortcut: text match on mlx-serve errors.zig messages, replace with a typed code if the server adds one
    public static func matches(_ body: String) -> Bool {
        body.contains("GPU memory") && body.contains("is available") && !body.contains("even after freeing")
    }

    /// A load refused by the memory preflight: mlx-serve answers 503 with error type "out_of_memory".
    public static func loadRefused(_ body: String) -> Bool {
        body.contains(#""type":"out_of_memory""#) || body.contains(#""type": "out_of_memory""#)
    }

    /// The weights loaded but the context cache did not fit. mlx-serve reports it as `SessionCreateFailed` and refuses
    /// every retry until it restarts; llama-server logs a failed allocation and exits. mlx-serve's own memory refusals
    /// (`loadRefused`) count the weights only, so a smaller context cannot help those.
    public static func contextDidNotFit(_ text: String) -> Bool {
        text.contains("SessionCreateFailed") || text.contains("failed to initialize the context: failed to allocate")
            || text.contains("failed to allocate buffer") || text.contains("failed to allocate Metal buffer")
    }

    /// The model was unloaded just as its load finished. Noodle holds the launch lock then, so it is the memory guard's doing.
    static func unloadedWhileLoading(_ body: String) -> Bool { body.contains(#""type":"model_not_loaded""#) }

    /// The engine's own readable reason from a memory refusal JSON body, or nil when absent.
    /// The body may follow curl's own error line, so the JSON is read from the first "{".
    public static func reason(in body: String) -> String? {
        guard matches(body) || loadRefused(body) else { return nil }
        struct Reply: Decodable {
            struct Failure: Decodable { let message: String? }
            let error: Failure?
        }
        let json = body.firstIndex(of: "{").map { String(body[$0...]) } ?? body
        guard let detail = (try? JSONDecoder().decode(Reply.self, from: Data(json.utf8)))?.error?.message?
            .trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty else { return nil }
        return String(detail.prefix(300))
    }

    /// The friendly line plus the engine's own detail, or nil when the body is another error.
    public static func userMessage(for body: String) -> String? {
        if unloadedWhileLoading(body) { return message + "\nThe model was unloaded before it could answer." }
        guard matches(body) || loadRefused(body) else { return nil }
        let detail = reason(in: body) ?? body.trimmingCharacters(in: .whitespacesAndNewlines)
        return message + "\n" + detail
    }
}
