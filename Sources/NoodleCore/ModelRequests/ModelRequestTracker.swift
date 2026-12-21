import Foundation

/// Follows one request from its first byte to its last and keeps its row in the log current.
public struct ModelRequestTracker {
    private static let routes = ["/chat/completions", "/completions", "/messages", "/responses", "/embeddings",
                                 "/audio/speech", "/audio/transcriptions", "/images/generations", "/video/generations",
                                 "/api/chat", "/api/generate", "/api/embed"]

    /// Only inference calls get a row; model lists, health checks and management calls would drown them.
    public static func tracks(method: String, path: String) -> Bool {
        method == "POST" && routes.contains { path.hasSuffix($0) }
    }

    private let log: ModelRequestLog
    private let id: Int
    private let start: ContinuousClock.Instant
    private var reader: ModelResponseReader?
    private var status: Int?
    private var firstToken: Double?
    private var modelScan = Data()
    private var named = false

    public init(path: String, userAgent: String?, container: Bool = false, log: ModelRequestLog = .shared, now: ContinuousClock.Instant = .now) {
        self.log = log
        start = now
        id = log.add(ModelRequest(started: Date().timeIntervalSince1970,
                                  client: ModelRequestClient.name(userAgent: userAgent, container: container),
                                  userAgent: userAgent.map { String($0.prefix(200)) }, route: String(path.prefix(100))))
    }

    /// Finds `"model": "…"` in the request as it passes, without keeping the body. A quote inside prompt text is
    /// escaped, so only a real key matches.
    public mutating func request(_ data: Data) {
        guard !named else { return }
        modelScan.append(data)
        let text = String(decoding: modelScan, as: UTF8.self)
        if let match = text.firstMatch(of: /"model"\s*:\s*"([^"\\]{1,200})"/) {
            let name = String(match.1)
            log.update(id) { $0.model = name }
            named = true
            modelScan = Data()
        } else {
            modelScan = Data(modelScan.suffix(256))
        }
    }

    public mutating func response(status: Int, contentType: String) {
        self.status = status
        reader = ModelResponseReader(contentType: contentType)
        log.update(id) { $0.httpStatus = status }
    }

    public mutating func body(_ data: Data, now: ContinuousClock.Instant = .now) {
        reader?.feed(data)
        guard firstToken == nil, reader?.sawToken == true else { return }
        let seconds = seconds(until: now)
        firstToken = seconds
        log.update(id) { $0.firstTokenSeconds = seconds }
    }

    /// `failure` is set when the reply never arrived whole.
    public mutating func finish(failure: String? = nil, status failureStatus: Int? = nil, now: ContinuousClock.Instant = .now) {
        reader?.finish()
        let total = seconds(until: now)
        let (reader, status, firstToken) = (reader, failureStatus ?? status, firstToken)
        log.update(id) { row in
            row.httpStatus = status
            row.totalSeconds = total
            row.promptTokens = reader?.promptTokens
            row.outputTokens = reader?.outputTokens
            row.cachedTokens = reader?.cachedTokens
            row.model = row.model ?? reader?.model
            row.tokensPerSecond = reader?.tokensPerSecond
            if row.tokensPerSecond == nil, let output = reader?.outputTokens, let firstToken, total > firstToken {
                row.tokensPerSecond = Double(output) / (total - firstToken)
            }
            row.error = reader?.error ?? failure
            row.status = row.error != nil || (status ?? 0) >= 400 ? .failed : .done
        }
    }

    private func seconds(until now: ContinuousClock.Instant) -> Double {
        let parts = start.duration(to: now).components
        return Double(parts.seconds) + Double(parts.attoseconds) * 1e-18
    }
}
