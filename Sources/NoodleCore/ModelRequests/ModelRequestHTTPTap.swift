import Foundation

/// Watches both directions of one kept-alive connection to the model server and logs each inference call on it.
public final class ModelRequestHTTPTap: @unchecked Sendable {
    private struct Exchange {
        var head: Bool
        var tracker: ModelRequestTracker?
    }

    private let log: ModelRequestLog
    private let lock = NSLock()
    private var client = HTTPMessageReader(isResponse: false)
    private var server = HTTPMessageReader(isResponse: true)
    private var waiting: [Exchange] = []  // requests not yet answered, oldest first
    private var sending: Int?  // index of the request whose body is still arriving

    public init(log: ModelRequestLog = .shared) { self.log = log }

    public func fromClient(_ data: Data) {
        lock.withLock {
            client.feed(data) { event in
                switch event {
                case .head(let lines):
                    let parts = lines.first?.split(separator: " ") ?? []
                    let method = parts.first.map(String.init) ?? ""
                    let path = parts.count > 1 ? String(parts[1].prefix { $0 != "?" }) : ""
                    let tracker = ModelRequestTracker.tracks(method: method, path: path)
                        ? ModelRequestTracker(path: path, userAgent: HTTPMessageReader.header("user-agent", lines), log: log) : nil
                    waiting.append(Exchange(head: method == "HEAD", tracker: tracker))
                    sending = waiting.count - 1
                case .body(let piece):
                    if let sending { waiting[sending].tracker?.request(piece) }
                case .end:
                    sending = nil
                }
                return false
            }
        }
    }

    public func fromServer(_ data: Data) {
        lock.withLock {
            server.feed(data) { event in
                guard !waiting.isEmpty else { return false }
                switch event {
                case .head(let lines):
                    waiting[0].tracker?.response(status: HTTPMessageReader.status(lines),
                                                 contentType: HTTPMessageReader.header("content-type", lines) ?? "")
                    return waiting[0].head
                case .body(let piece):
                    waiting[0].tracker?.body(piece)
                case .end:
                    complete()
                }
                return false
            }
            guard server.upgraded else { return }
            client.stop()
            for var exchange in waiting { exchange.tracker?.finish(status: 101) }
            waiting = []
            sending = nil
        }
    }

    /// The connection is over: anything unanswered failed.
    public func close(failure: String = "The connection closed before the reply finished.", status: Int? = nil) {
        lock.withLock {
            if server.close(), !waiting.isEmpty { complete() }
            for var exchange in waiting { exchange.tracker?.finish(failure: failure, status: status) }
            waiting = []
            sending = nil
        }
    }

    private func complete() {
        waiting[0].tracker?.finish()
        waiting.removeFirst()
        sending = sending.flatMap { $0 > 0 ? $0 - 1 : nil }
    }
}
