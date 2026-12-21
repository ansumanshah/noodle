import Foundation
import Network

final class ProxyConnection: @unchecked Sendable {
    let client: NWConnection
    var upstream: NWConnection?
    let gate: LinkAuthGate?, upstreamPort: UInt16, queue: DispatchQueue
    var onClose: (() -> Void)?
    private var buffer = Data()
    private var request: (first: String, headers: [(name: String, value: String)])?
    private var bodyNeeded = 0
    private var closed = false
    private var decided = false
    private var responseHead = Data()
    private var responseHeadDone = false
    private var upgrade = false
    private var relaying = false
    private var timeout: DispatchWorkItem?
    static let maxHead = 16 << 10, maxBody = 4 << 10

    init(client: NWConnection, gate: LinkAuthGate?, upstreamPort: UInt16, queue: DispatchQueue) {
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
        // No password: relay bytes untouched, with no head parsing.
        guard gate != nil else { decided = true; responseHeadDone = true; upgrade = true; connect(sending: Data()); return }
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
        // The request is answered: nothing more is read or parsed while the reply goes out.
        decided = true
        buffer = Data()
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
        guard let gate else { close(); return }
        gate.check(req) { [weak self, queue] decision in
            queue.async { self?.apply(decision, first: parsed.first, leftover: leftover) }
        }
    }

    private func apply(_ decision: LinkDecision, first: String, leftover: Data) {
        guard !closed else { return }
        switch decision {
        case .respond(let status, let headers, let body): reply(status, headers: headers, body: body)
        case .pass(let headers):
            upgrade = LinkHead.isUpgrade(headers)
            connect(sending: LinkHead.serialize(first, upgrade ? headers : LinkHead.forcingClose(headers)) + leftover)
        }
    }

    private func connect(sending sent: Data) {
        let up = NWConnection(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: upstreamPort) ?? .any, using: .tcp)
        upstream = up
        up.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.relaying = true
                if sent.isEmpty { self.pumpClient(); self.pumpUpstream(); return }
                up.send(content: sent, completion: .contentProcessed { [weak self] error in
                    guard let self else { return }
                    if error != nil { self.close(); return }
                    self.pumpClient(); self.pumpUpstream()
                })
            // Once both sides have ended, Network reports the upstream as failed, sometimes before the reply has
            // reached the client; from then on the pumps close the connection when their reads end.
            case .failed, .cancelled: if !self.relaying { self.close() }
            default: break
            }
        }
        up.start(queue: queue)
    }

    private func pumpClient() {
        client.receive(minimumIncompleteLength: 1, maximumLength: 64 << 10) { [weak self] data, _, complete, error in
            guard let self, !self.closed, let up = self.upstream else { return }
            if error != nil { self.close(); return }
            // A client that half-closes still gets the reply: pass the end on and let `pumpUpstream` close.
            let body = data?.isEmpty == false ? data : nil
            if body == nil && !complete { self.pumpClient(); return }
            // The end goes on its own message: data sent inside the final message never produced a FIN upstream.
            let finish = { [weak self] in
                up.send(content: nil, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { error in if error != nil { self?.close() } })
            }
            guard let body else { finish(); return }
            // The next read waits for this write, so a slow service slows the client instead of filling memory.
            up.send(content: body, completion: .contentProcessed { [weak self] error in
                if error != nil { self?.close() } else if complete { finish() } else { self?.pumpClient() }
            })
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
