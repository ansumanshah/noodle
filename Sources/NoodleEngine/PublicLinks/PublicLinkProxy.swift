import Foundation
import Network
import NoodleCore

/// Request and response head helpers. The proxy reads only heads; bodies pass through untouched.
enum LinkHead {
    static let terminator = Data("\r\n\r\n".utf8)

    /// Splits a head (without the blank line) into its first line and headers. Nil for anything malformed.
    static func parse(_ head: Data) -> (first: String, headers: [(name: String, value: String)])? {
        guard !head.contains(0), let text = String(data: head, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        guard let first = lines.first, !first.isEmpty, !text.replacingOccurrences(of: "\r\n", with: "").contains("\n") else { return nil }
        var headers: [(name: String, value: String)] = []
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex else { return nil }
            headers.append((name: String(line[..<colon]), value: line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)))
        }
        return (first, headers)
    }

    static func serialize(_ first: String, _ headers: [(name: String, value: String)]) -> Data {
        Data((([first] + headers.map { "\($0.name): \($0.value)" }).joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }

    /// One request per connection: cloudflared pools origin connections across visitors, so a kept-alive
    /// connection would carry later requests past the check. An upgrade keeps its own Connection header.
    static func forcingClose(_ headers: [(name: String, value: String)]) -> [(name: String, value: String)] {
        headers.filter { $0.name.caseInsensitiveCompare("Connection") != .orderedSame } + [(name: "Connection", value: "close")]
    }

    static func isUpgrade(_ headers: [(name: String, value: String)]) -> Bool {
        headers.contains { $0.name.caseInsensitiveCompare("Upgrade") == .orderedSame }
            && headers.contains { $0.name.caseInsensitiveCompare("Connection") == .orderedSame && $0.value.lowercased().contains("upgrade") }
    }

    static func response(status: Int, headers: [(String, String)], body: Data) -> Data {
        let reason = [303: "See Other", 401: "Unauthorized", 429: "Too Many Requests", 400: "Bad Request", 431: "Request Header Fields Too Large"][status] ?? "OK"
        let all = headers.map { (name: $0.0, value: $0.1) } + [(name: "Content-Length", value: String(body.count)), (name: "Connection", value: "close")]
        return serialize("HTTP/1.1 \(status) \(reason)", all) + body
    }
}

/// A loopback authenticating reverse proxy for one link: cloudflared connects here, allowed requests go on to the relay.
/// Event driven on one dispatch queue; the PBKDF2 check hops to a global queue. Every link has one, so a password can be
/// turned on, rotated or off without a new tunnel URL. With no gate it relays bytes untouched.
final class PublicLinkProxy: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.noodle.link-proxy")
    private let listener: NWListener
    private var gate: LinkAuthGate?
    private let upstreamPort: UInt16
    private var connections: [ObjectIdentifier: ProxyConnection] = [:]
    private var stopped = false, quiet = false
    private(set) var port = 0

    init(gate: LinkAuthGate?, upstreamPort: Int) throws {
        self.gate = gate; self.upstreamPort = UInt16(upstreamPort)
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    /// Blocks until the port is bound. Call from detached work, never an event loop or actor.
    func start() throws {
        let ready = DispatchSemaphore(value: 0)
        let failure = FailureBox()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: ready.signal()
            case .failed(let error): failure.error = error; ready.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, failure.error == nil, let bound = listener.port?.rawValue else {
            listener.cancel()
            throw EngineError.unavailable("cannot start the password proxy: \(failure.error.map(String.init(describing:)) ?? "timed out")")
        }
        port = Int(bound)
        NoodleOwnedPorts.shared.claim(port)
    }

    private final class FailureBox: @unchecked Sendable { var error: NWError? }

    /// Swaps the check for later requests. Open connections close, because cloudflared pools them across visitors and a
    /// relayed connection would otherwise keep skipping a password that was just turned on. Returns once the new check
    /// is in effect, so no connection is accepted under the old one afterwards. Never call it on the proxy queue.
    func setGate(_ new: LinkAuthGate?) {
        queue.sync {
            self.gate = new
            for connection in self.connections.values { connection.close() }
        }
    }

    /// Refuses every connection but keeps the port bound, so a helper that outlived its supervisor never points at a port
    /// another Mac service could take. `stop` releases it once the helper is confirmed dead.
    func quiesce() {
        queue.async {
            self.quiet = true; self.gate = nil
            for connection in self.connections.values { connection.close() }
        }
    }

    func stop() {
        queue.async {
            guard !self.stopped else { return }
            self.stopped = true
            if self.port != 0 { NoodleOwnedPorts.shared.release(self.port) }
            self.listener.cancel()
            for connection in self.connections.values { connection.close() }
            self.connections = [:]
        }
    }

    private func accept(_ raw: NWConnection) {
        guard !stopped, !quiet else { raw.cancel(); return }
        let connection = ProxyConnection(client: raw, gate: gate, upstreamPort: upstreamPort, queue: queue)
        let key = ObjectIdentifier(connection)
        connections[key] = connection
        connection.onClose = { [weak self] in self?.connections[key] = nil }
        connection.start()
    }
}
