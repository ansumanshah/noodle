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
    }

    static func response(status: Int, headers: [(String, String)], body: Data) -> Data {
        let reason = [303: "See Other", 401: "Unauthorized", 429: "Too Many Requests", 400: "Bad Request", 431: "Request Header Fields Too Large"][status] ?? "OK"
        let all = headers.map { (name: $0.0, value: $0.1) } + [(name: "Content-Length", value: String(body.count)), (name: "Connection", value: "close")]
        return serialize("HTTP/1.1 \(status) \(reason)", all) + body
    }
}

/// A loopback authenticating reverse proxy for one link: cloudflared connects here, allowed requests go on to the relay.
/// Event driven on one dispatch queue; the PBKDF2 check hops to a global queue. It exists only while the link does.
final class PublicLinkProxy: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.noodle.link-proxy")
    private let listener: NWListener
    private let gate: LinkAuthGate
    private let upstreamPort: UInt16
    private var connections: [ObjectIdentifier: ProxyConnection] = [:]
    private var stopped = false
    private(set) var port = 0

    init(gate: LinkAuthGate, upstreamPort: Int) throws {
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
        guard !stopped else { raw.cancel(); return }
        let connection = ProxyConnection(client: raw, gate: gate, upstreamPort: upstreamPort, queue: queue)
        let key = ObjectIdentifier(connection)
        connections[key] = connection
        connection.onClose = { [weak self] in self?.connections[key] = nil }
        connection.start()
    }
}

private final class ProxyConnection: @unchecked Sendable {
    let client: NWConnection
    var upstream: NWConnection?
    let gate: LinkAuthGate, upstreamPort: UInt16, queue: DispatchQueue
    var onClose: (() -> Void)?
    private var buffer = Data()
    private var request: (first: String, headers: [(name: String, value: String)])?
    private var bodyNeeded = 0
    private var closed = false
    private var decided = false
    private var responseHead = Data()
    private var responseHeadDone = false
    private var upgrade = false
    private var timeout: DispatchWorkItem?
    static let maxHead = 16 << 10, maxBody = 4 << 10

    init(client: NWConnection, gate: LinkAuthGate, upstreamPort: UInt16, queue: DispatchQueue) {
        self.client = client; self.gate = gate; self.upstreamPort = upstreamPort; self.queue = queue
    }

    func start() {
        client.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.close() }
            if case .cancelled = state { self?.close() }
        }
        client.start(queue: queue)
        // A visitor that never finishes its head must not hold a connection.
        let item = DispatchWorkItem { [weak self] in if self?.upstream == nil { self?.close() } }
        timeout = item
        queue.asyncAfter(deadline: .now() + 30, execute: item)
        receiveHead()
    }

    func close() {
        guard !closed else { return }
        closed = true
        timeout?.cancel()
        client.cancel(); upstream?.cancel()
        onClose?()
    }

    private func reply(_ status: Int, headers: [(String, String)] = [], body: Data = Data()) {
        client.send(content: LinkHead.response(status: status, headers: headers, body: body), completion: .contentProcessed { [weak self] _ in self?.close() })
    }

    private func receiveHead() {
        client.receive(minimumIncompleteLength: 1, maximumLength: 16 << 10) { [weak self] data, _, complete, error in
            guard let self, !self.closed else { return }
            if let data { self.buffer.append(data) }
            if error != nil || (complete && data == nil) { self.close(); return }
            self.advance()
            if !self.closed, !self.decided { self.receiveHead() }
        }
    }

    private func advance() {
        if request == nil {
            guard let end = buffer.range(of: LinkHead.terminator) else {
                if buffer.count > Self.maxHead { reply(431) }
                return
            }
            guard end.lowerBound <= Self.maxHead, let parsed = LinkHead.parse(buffer[..<end.lowerBound]) else { reply(400); return }
            buffer.removeSubrange(..<end.upperBound)
            request = parsed
            let words = parsed.first.split(separator: " ")
            guard words.count == 3, words[2].hasPrefix("HTTP/1.") else { reply(400); return }
            let isLogin = words[0] == "POST" && words[1].split(separator: "?").first.map(String.init) == LinkAuthGate.loginPath
            if isLogin {
                let lengths = parsed.headers.filter { $0.name.caseInsensitiveCompare("Content-Length") == .orderedSame }
                guard lengths.count == 1, let n = Int(lengths[0].value), (0...Self.maxBody).contains(n) else { reply(400); return }
                bodyNeeded = n
            }
        }
        guard buffer.count >= bodyNeeded, let parsed = request else { return }
        let words = parsed.first.split(separator: " ").map(String.init)
        let req = LinkRequest(method: words[0], target: words[1], headers: parsed.headers, body: buffer.prefix(bodyNeeded))
        let leftover = Data(buffer.dropFirst(bodyNeeded))
        decided = true
        buffer = Data()
        DispatchQueue.global().async { [gate] in
            let decision = gate.decide(req)
            self.queue.async { [weak self] in self?.apply(decision, first: parsed.first, leftover: leftover) }
        }
    }

    private func apply(_ decision: LinkDecision, first: String, leftover: Data) {
        guard !closed else { return }
        switch decision {
        case .respond(let status, let headers, let body): reply(status, headers: headers, body: body)
        case .pass(let headers):
            upgrade = LinkHead.isUpgrade(headers)
            let sent = LinkHead.serialize(first, upgrade ? headers : LinkHead.forcingClose(headers)) + leftover
            let up = NWConnection(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: upstreamPort) ?? .any, using: .tcp)
            upstream = up
            up.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    up.send(content: sent, completion: .contentProcessed { [weak self] error in
                        guard let self else { return }
                        if error != nil { self.close(); return }
                        self.pumpClient(); self.pumpUpstream()
                    })
                case .failed, .cancelled: self.close()
                default: break
                }
            }
            up.start(queue: queue)
        }
    }

    private func pumpClient() {
        client.receive(minimumIncompleteLength: 1, maximumLength: 64 << 10) { [weak self] data, _, complete, error in
            guard let self, !self.closed, let up = self.upstream else { return }
            if let data, !data.isEmpty {
                up.send(content: data, completion: .contentProcessed { [weak self] error in
                    if error != nil { self?.close() } else if !complete { self?.pumpClient() } else { self?.close() }
                })
            } else if error != nil || complete { self.close() } else { self.pumpClient() }
        }
    }

    private func pumpUpstream() {
        upstream?.receive(minimumIncompleteLength: 1, maximumLength: 64 << 10) { [weak self] data, _, complete, error in
            guard let self, !self.closed else { return }
            var out = Data()
            if let data, !data.isEmpty { out = self.rewriteResponse(data) }
            let last = complete || error != nil
            if out.isEmpty { if last { self.close() } else { self.pumpUpstream() }; return }
            self.client.send(content: out, completion: .contentProcessed { [weak self] error in
                if error != nil || last { self?.close() } else { self?.pumpUpstream() }
            })
        }
    }

    /// The response head also gets `Connection: close` (except 101), so the client never reuses this connection.
    /// Interim 1xx heads pass unchanged. A head that never ends within 64 KiB is cut off.
    private func rewriteResponse(_ data: Data) -> Data {
        if responseHeadDone { return data }
        var out = Data()
        responseHead.append(data)
        while let end = responseHead.range(of: LinkHead.terminator) {
            let raw = Data(responseHead[..<end.lowerBound]), rest = Data(responseHead[end.upperBound...])
            guard let parsed = LinkHead.parse(raw) else { responseHead = Data(); close(); return out }
            let status = parsed.first.split(separator: " ").dropFirst().first.flatMap { Int($0) } ?? 0
            if status == 101 || (100..<200).contains(status) {
                out += LinkHead.serialize(parsed.first, parsed.headers)
                responseHead = rest
                if status == 101 { responseHeadDone = true; out += rest; responseHead = Data(); return out }
                continue
            }
            out += LinkHead.serialize(parsed.first, LinkHead.forcingClose(parsed.headers)) + rest
            responseHead = Data(); responseHeadDone = true
            return out
        }
        if responseHead.count > 64 << 10 { close() }
        return out
    }
}
