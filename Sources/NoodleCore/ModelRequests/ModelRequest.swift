import Foundation

/// One request to the local model server: metadata only, never prompt or reply text.
public struct ModelRequest: Codable, Sendable, Identifiable, Equatable {
    public enum Status: String, Codable, Sendable { case running, done, failed }

    public var id: Int
    /// Unix seconds.
    public var started: Double
    public var client: String
    public var userAgent: String?
    public var route: String
    public var model: String?
    public var status: Status
    public var httpStatus: Int?
    public var error: String?
    public var promptTokens: Int?
    public var outputTokens: Int?
    /// Prompt tokens reused from the prefix cache; nil when the server did not say.
    public var cachedTokens: Int?
    public var firstTokenSeconds: Double?
    public var totalSeconds: Double?
    public var tokensPerSecond: Double?

    public init(id: Int = 0, started: Double, client: String, userAgent: String? = nil, route: String, model: String? = nil,
                status: Status = .running) {
        (self.id, self.started, self.client, self.userAgent) = (id, started, client, userAgent)
        (self.route, self.model, self.status) = (route, model, status)
    }
}

/// What `GET /noodle/models/requests` answers, newest first.
public struct ModelRequestList: Codable, Sendable {
    public var requests: [ModelRequest]
    public init(requests: [ModelRequest]) { self.requests = requests }
}

/// The newest requests, in memory only. Empty until the first request, so it costs nothing while idle.
public final class ModelRequestLog: @unchecked Sendable {
    public static let shared = ModelRequestLog()

    private let capacity: Int
    private let lock = NSLock()
    private var items: [ModelRequest] = []  // oldest first
    private var lastID = 0

    public init(capacity: Int = 200) { self.capacity = capacity }

    public func add(_ request: ModelRequest) -> Int {
        lock.withLock {
            lastID += 1
            var request = request
            request.id = lastID
            items.append(request)
            if items.count > capacity { items.removeFirst(items.count - capacity) }
            return lastID
        }
    }

    /// A request already pushed out of the ring is ignored.
    public func update(_ id: Int, _ change: (inout ModelRequest) -> Void) {
        lock.withLock {
            guard let index = items.lastIndex(where: { $0.id == id }) else { return }
            change(&items[index])
        }
    }

    public func snapshot() -> [ModelRequest] { lock.withLock { items.reversed() } }
}
