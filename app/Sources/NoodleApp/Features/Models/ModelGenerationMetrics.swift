import Foundation

/// Durations use a monotonic clock. Token counts are supplied by the runner, never inferred from text.
struct ModelGenerationMetrics: Equatable, Sendable {
    let timeToFirstToken: Double?
    let elapsed: Double
    let outputTokens: Int?
    let cachedTokens: Int?
    let promptTokens: Int?
    /// Text events received so far; one per token on both servers, so it gives a live rate before the server reports usage.
    let streamedChunks: Int?
    /// The last round's prompt plus completion tokens; nil falls back to `promptTokens + outputTokens`.
    let contextTokens: Int?
    /// Seconds the current request round took to its first word; nil falls back to `timeToFirstToken`.
    let prefillSeconds: Double?
    /// llama-server's measured rates (`timings`); mlx-serve reports none.
    let serverPromptPerSecond: Double?
    let serverDecodePerSecond: Double?
    /// Tokens and seconds of writing: each round that showed text, from its first token to its end. Tool runs between
    /// rounds and the next round's prompt read are left out. Nil falls back to the whole request after the first token.
    let decodeTokens: Int?
    let decodeSeconds: Double?

    /// Average output throughput across the whole request, including the initial wait.
    var tokensPerSecond: Double? {
        guard let outputTokens, outputTokens >= 0, elapsed > 0 else { return nil }
        return Double(outputTokens) / elapsed
    }

    // shortcut: about 0.75 words per token; count the reply's words if exact figures matter.
    /// Words per second while writing the reply, after the first word arrived.
    var wordsPerSecond: Double? {
        guard let outputTokens, outputTokens > 0 else { return nil }
        let writing = elapsed - (timeToFirstToken ?? 0)
        return writing > 0 ? Double(outputTokens) * 0.75 / writing : nil
    }

    init(timeToFirstToken: Double? = nil, elapsed: Double, outputTokens: Int? = nil, cachedTokens: Int? = nil,
         promptTokens: Int? = nil, streamedChunks: Int? = nil, contextTokens: Int? = nil, prefillSeconds: Double? = nil,
         serverPromptPerSecond: Double? = nil, serverDecodePerSecond: Double? = nil,
         decodeTokens: Int? = nil, decodeSeconds: Double? = nil) {
        self.decodeTokens = decodeTokens.flatMap { $0 >= 0 ? $0 : nil }
        self.decodeSeconds = decodeSeconds.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        func rate(_ value: Double?) -> Double? { value.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } }
        self.serverPromptPerSecond = rate(serverPromptPerSecond)
        self.serverDecodePerSecond = rate(serverDecodePerSecond)
        self.timeToFirstToken = timeToFirstToken.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        self.elapsed = elapsed.isFinite ? max(0, elapsed) : 0
        self.outputTokens = outputTokens.flatMap { $0 >= 0 ? $0 : nil }
        self.cachedTokens = cachedTokens.flatMap { $0 >= 0 ? $0 : nil }
        self.promptTokens = promptTokens.flatMap { $0 >= 0 ? $0 : nil }
        self.streamedChunks = streamedChunks.flatMap { $0 >= 0 ? $0 : nil }
        self.contextTokens = contextTokens.flatMap { $0 >= 0 ? $0 : nil }
        self.prefillSeconds = prefillSeconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }
}

extension ModelGenerationMetrics {
    /// "12 words/s · 0.3 s to first word · from cache", whichever parts are known.
    var speedLine: String? {
        var parts: [String] = []
        if let rate = wordsPerSecond { parts.append(String(localized: "\(rate.formatted(.number.precision(.fractionLength(0)))) words/s")) }
        if let first = timeToFirstToken {
            parts.append(String(localized: "\(first.formatted(.number.precision(.fractionLength(1)))) s to first word"))
        }
        // A few shared tokens are not worth a mention; say it only when most of the prompt was reused.
        if let cachedTokens, let promptTokens, cachedTokens > 0, cachedTokens * 2 >= promptTokens { parts.append(String(localized: "from cache")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

extension ModelGenerationMetrics {
    /// Writing speed after the first token: the server's own figure, else its token count over the time since the first token.
    /// Never the whole-request average, which counts the wait for the prompt.
    var decodeTokensPerSecond: Double? {
        if let serverDecodePerSecond { return serverDecodePerSecond }
        guard let tokens = decodeTokens ?? outputTokens, tokens > 0 else { return nil }
        let seconds = decodeSeconds ?? timeToFirstToken.map { elapsed - $0 } ?? 0
        // Under a fifth of a second, as for the live rate, a few tokens give a meaningless figure.
        return seconds > 0.2 ? Double(tokens) / seconds : nil
    }

    /// Tokens per second while the reply is still arriving, from the text events seen since the first one.
    var liveTokensPerSecond: Double? {
        guard let streamedChunks, streamedChunks > 1, let first = timeToFirstToken, elapsed - first > 0.2 else { return nil }
        return Double(streamedChunks) / (elapsed - first)
    }

    /// Prompt time the cache saved: cached tokens at this round's measured prefill rate (uncached tokens over time to first word).
    /// nil when nothing is cached, or too few tokens were read fresh for the rate to mean anything.
    var secondsSavedByCache: Double? {
        guard let cachedTokens, cachedTokens > 0, let promptTokens, promptTokens - cachedTokens >= 64,
              let first = prefillSeconds ?? timeToFirstToken, first > 0 else { return nil }
        let saved = Double(cachedTokens) * first / Double(promptTokens - cachedTokens)
        return saved <= 600 ? saved : nil
    }

    /// "3.1k of 32k" with a limit, "3.1k tokens" without. A power-of-two window counts in 1,024s for both numbers, so a
    /// 32,768 window reads 32k and a full one never shows a used figure above it.
    static func contextText(used: Int, limit: Int?) -> String {
        let unit = limit.map { $0 > 0 && $0 % 1024 == 0 } == true ? 1024.0 : 1000.0
        func short(_ n: Int) -> String {
            Double(n) < unit ? "\(n)" : (Double(n) / unit).formatted(.number.precision(.fractionLength(Double(n) < unit * 10 ? 1 : 0))) + "k"
        }
        if let limit, limit > 0 { return String(localized: "\(short(used)) of \(short(limit))") }
        return String(localized: "\(short(used)) tokens")
    }

    /// "Qwen 4 · 38 tok/s · 3.1k of 32k · read from cache, saved 1.2 s", whichever parts are known.
    func statsLine(model: String?, streaming: Bool, contextLimit: Int?) -> String {
        var parts: [String] = []
        if let model { parts.append(model) }
        if streaming, let live = liveTokensPerSecond {
            parts.append(String(localized: "\(live.formatted(.number.precision(.fractionLength(0)))) tok/s"))
        } else if !streaming, let rate = decodeTokensPerSecond {
            parts.append(String(localized: "\(rate.formatted(.number.precision(.fractionLength(0)))) tok/s"))
        }
        if let promptTokens { parts.append(Self.contextText(used: contextTokens ?? promptTokens + (outputTokens ?? 0), limit: contextLimit)) }
        if let cachedTokens, cachedTokens > 0 {
            if let saved = secondsSavedByCache {
                parts.append(String(localized: "read from cache, saved \(saved.formatted(.number.precision(.fractionLength(1)))) s"))
            } else { parts.append(String(localized: "read from cache")) }
        }
        return parts.joined(separator: " · ")
    }
}
