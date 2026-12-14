import Foundation
import OSLog
import NoodleCore
import NoodleVM

/// Host side of the NoodleGuest protocol: one persistent control connection plus one connection per stream.
public actor GuestClient {
    private let vm: VMController
    private let log = Logger(subsystem: "app.noodle", category: "guest")
    private var channel: FDChannel?
    private var readerTask: Task<Void, Never>?
    private var nextID: UInt64 = 1
    private var pending: [UInt64: CheckedContinuation<[String: JSONValue], Error>] = [:]
    /// `remove` requests sent by `post` and not yet answered, by request id.
    private var postedRemoves: [UInt64: String] = [:]
    private var samplingUsage = false
    private var connecting: Task<Void, Error>?
    private var eventHandler: (@Sendable (GuestEvent) -> Void)?
    private var streamCount = 0
    private var streamHandler: (@Sendable (Int) -> Void)?
    /// Connected stream sockets for `relay_tcp` and `exec`, each a guest child already forked and waiting for its op,
    /// so the next one skips the vsock connect and the fork. Filled only after such a stream opens, so an idle daemon
    /// holds none; closed when the VM stops.
    private var spares: [Int32] = []
    private var refillingSpares = false
    /// An `exec` child sees the container table as it was when it was forked, so anything that changes that table
    /// drops the spares. `spareEpoch` also discards a connect that was in flight meanwhile.
    private var spareEpoch = 0
    private var pendingStateCalls = 0
    static let spareRelayCount = 4, spareExecCount = 2
    static let containerStateOps: Set<String> = [
        GuestOp.create, GuestOp.start, GuestOp.kill, GuestOp.pause, GuestOp.unpause, GuestOp.remove, GuestOp.update,
    ]
    private struct DeadStream: Error {}

    public init(vm: VMController) { self.vm = vm }

    public func setEventHandler(_ h: @escaping @Sendable (GuestEvent) -> Void) { eventHandler = h }

    /// Called with the number of open streams whenever it changes.
    public func setStreamCountHandler(_ h: @escaping @Sendable (Int) -> Void) { streamHandler = h }

    public var isConnected: Bool { channel != nil }

    // MARK: control

    private func ensureConnected() async throws {
        if channel != nil { return }
        if let t = connecting { try await t.value; return }
        let t = Task { [self] in
            let fd = try await vm.connect(port: NoodleWire.controlPort)
            adopt(fd)
        }
        connecting = t
        defer { connecting = nil }
        try await t.value
    }

    func adopt(_ fd: Int32) {
        let ch = FDChannel(fd: fd, label: "app.noodle.control")
        channel = ch
        readerTask = Task { [weak self] in
            var decoder = ControlFrameDecoder()
            do {
                while let d = try await ch.read() {
                    decoder.append(d)
                    while let payload = try decoder.next() { await self?.handle(payload) }
                }
                await self?.connectionLost(ch)
            } catch {
                await self?.connectionLost(ch)
            }
        }
    }

    private func handle(_ payload: Data) {
        do {
            switch try GuestMessage.parse(payload) {
            case .response(let id, let result):
                if let container = postedRemoves.removeValue(forKey: id) {
                    if case .failure(let e) = result { removeFailed(container, e.description) }
                    return
                }
                guard let cont = pending.removeValue(forKey: id) else { return }
                switch result {
                case .success(let v): cont.resume(returning: v)
                case .failure(let e): cont.resume(throwing: e)
                }
            case .event(let ev):
                switch ev {
                case .exit, .oom: dropSpares()
                default: break
                }
                eventHandler?(ev)
            }
        } catch {
            log.error("bad control frame: \(String(describing: error))")
        }
    }

    private func connectionLost(_ ch: FDChannel) {
        guard channel === ch else { return }
        channel = nil
        ch.close()
        dropSpares()
        let unanswered = postedRemoves; postedRemoves = [:]
        for container in unanswered.values { removeFailed(container, "Linux connection lost") }
        let waiting = pending; pending = [:]
        for (_, c) in waiting { c.resume(throwing: GuestError("Linux connection lost")) }
    }

    /// Drop the control connection (VM stopped).
    public func disconnect() {
        dropSpares()
        readerTask?.cancel(); readerTask = nil
        if let ch = channel { connectionLost(ch) }
    }

    /// `activity: false` leaves the idle and reclaim clocks alone, for the controller's own housekeeping calls.
    @discardableResult
    public func call(
        _ op: String, _ args: [String: JSONValue] = [:], boot: Bool = true, activity: Bool = true
    ) async throws -> [String: JSONValue] {
        if boot { try await vm.ensureRunning() }
        if activity { await vm.noteActivity() }
        // Non-booting operations (especially shutdown) only use an existing control
        // connection. Reconnecting while .stopping would wait, then boot a new VM.
        if boot { try await ensureConnected() }
        guard let ch = channel else { throw GuestError("Linux connection is not ready") }
        let id = nextID; nextID += 1
        let frame = try GuestRequest(id: id, op: op, args: args).encodedFrame()
        // Spares are dropped both ways: one connected before the guest acted on this would be stale.
        let changesState = Self.containerStateOps.contains(op)
        if changesState { dropSpares(); pendingStateCalls += 1 }
        defer { if changesState { pendingStateCalls -= 1; dropSpares() } }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[String: JSONValue], Error>) in
            pending[id] = cont
            if ch.writeNow(frame) { return }
            Task {
                do {
                    try await ch.write(frame)
                } catch {
                    if let c = self.takePending(id) { c.resume(throwing: GuestError("write failed: \(error)")) }
                }
            }
        }
    }

    /// Send an op without waiting for its answer. The control connection is ordered, so every later op is handled
    /// after this one. Nothing is sent without a connection. A `remove` that fails reaches the event handler.
    func post(_ op: String, _ args: [String: JSONValue]) async {
        let removing = op == GuestOp.remove ? args["container"]?.string : nil
        guard let ch = channel else {
            if let removing { removeFailed(removing, "no Linux connection") }
            return
        }
        await vm.noteActivity()
        let id = nextID; nextID += 1
        guard let frame = try? GuestRequest(id: id, op: op, args: args).encodedFrame() else { return }
        let stateOp = Self.containerStateOps.contains(op)
        if stateOp { dropSpares() }
        if let removing { postedRemoves[id] = removing }
        if !ch.writeNow(frame) {
            do { try await ch.write(frame) } catch {
                if postedRemoves.removeValue(forKey: id) != nil, let removing { removeFailed(removing, "write failed: \(error)") }
            }
        }
        // A refill during the write could fork a spare that still holds the old container table.
        if stateOp { dropSpares() }
    }

    private func removeFailed(_ container: String, _ reason: String) {
        log.error("remove of \(container, privacy: .public) failed, retrying at the next VM start: \(reason, privacy: .public)")
        eventHandler?(.removeFailed(container: container, reason: reason))
    }

    private func takePending(_ id: UInt64) -> CheckedContinuation<[String: JSONValue], Error>? { pending.removeValue(forKey: id) }

    /// A status read must leave sleep and reclaim deadlines alone. Skip it when the wire is busy.
    func sampleUsage() async throws -> [String: JSONValue]? {
        guard !samplingUsage, let ch = channel else { return nil }
        let id = nextID; nextID += 1
        let frame = try GuestRequest(id: id, op: GuestOp.vmUsage).encodedFrame()
        guard ch.writeNow(frame) else { return nil }
        samplingUsage = true
        let deadline = Task {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            takePending(id)?.resume(throwing: GuestError("VM usage sample timed out"))
        }
        defer { deadline.cancel(); samplingUsage = false }
        return try await withCheckedThrowingContinuation { pending[id] = $0 }
    }

    public func call<T: Decodable>(_ op: String, _ args: [String: JSONValue] = [:], as type: T.Type) async throws -> T {
        let r = try await call(op, args)
        return try JSONValue.object(r).decode()
    }

    // MARK: streams

    /// Open a stream: connect to the stream port, send the op, wait for the `{"ok":true}` acknowledgement.
    /// A burst of new streams can overflow the guest's accept queue. Nothing has reached the guest yet, so retrying is safe.
    private func connectStream() async throws -> Int32 {
        for delay in [2, 4, 8, 16, 32, 64] {
            do { return try await vm.connect(port: NoodleWire.streamPort) } catch VMError.connectFailed {
                try await Task.sleep(for: .milliseconds(delay))
            }
        }
        return try await vm.connect(port: NoodleWire.streamPort)
    }

    /// `pipelined`: return once the op is sent. The first `readChunk` then waits for the acknowledgement and throws
    /// the guest's refusal, so a relay can forward its first bytes without waiting a guest round trip. A spare
    /// stream that turns out dead then fails that one connection instead of being retried.
    public func openStream(_ op: String, _ args: [String: JSONValue] = [:], pipelined: Bool = false) async throws -> GuestStream {
        try Task.checkCancellation()
        try await vm.ensureRunning()
        await vm.noteActivity()
        let exec = op == StreamOp.exec
        let pooled = exec || op == StreamOp.relayTCP
        let spare = pooled ? spares.popLast() : nil
        // Refill after the stream is open, so the new guest child's fork does not compete with this one.
        defer { if pooled { refillSpares(exec ? Self.spareExecCount : Self.spareRelayCount) } }
        if let spare {
            do {
                return try await handshake(spare, op, args, pipelined)
            } catch is DeadStream {   // left over from a stopped VM; nothing reached a guest, so a fresh one is safe
            } catch is GuestError where exec {}   // refused before anything ran; a fresh child has the current table
        }
        do {
            return try await handshake(try await connectStream(), op, args, pipelined)
        } catch is DeadStream { throw GuestError("stream closed during handshake") }
    }

    private func dropSpares() {
        spareEpoch += 1
        for fd in spares { Darwin.close(fd) }
        spares = []
    }

    private func refillSpares(_ target: Int) {
        guard !refillingSpares, pendingStateCalls == 0, spares.count < target else { return }
        refillingSpares = true
        Task {
            defer { refillingSpares = false }
            while spares.count < target {
                let epoch = spareEpoch
                guard let fd = try? await vm.connect(port: NoodleWire.streamPort) else { return }
                guard epoch == spareEpoch, pendingStateCalls == 0 else { Darwin.close(fd); return }
                spares.append(fd)
            }
        }
    }

    /// Send the op on a connected stream socket and wait for the `{"ok":true}` acknowledgement.
    private func handshake(_ fd: Int32, _ op: String, _ args: [String: JSONValue], _ pipelined: Bool) async throws -> GuestStream {
        let ch = FDChannel(fd: fd, label: "app.noodle.stream")
        streamCount += 1
        streamHandler?(streamCount)
        let counter = StreamCounter(client: self)
        do {
            return try await withTaskCancellationHandler {
                try Task.checkCancellation()
                var req = args
                req["op"] = .string(op)
                let frame = try LengthPrefixed.encode(JSONValue.object(req).jsonData())
                if !ch.writeNow(frame) {
                    do { try await ch.write(frame) } catch { throw DeadStream() }
                }
                if pipelined { return GuestStream(channel: ch, leftover: Data(), ackPending: true, onClose: { counter.release() }) }
                var decoder = ControlFrameDecoder()
                var ack: Data?
                while ack == nil {
                    guard let d = try await ch.read() else { throw DeadStream() }
                    decoder.append(d)
                    ack = try decoder.next()
                }
                guard let ackFrame = ack else { throw DeadStream() }
                let v = try JSONValue(json: ackFrame)
                if v["ok"]?.bool != true {
                    throw GuestError(v["error"]?.string ?? "stream refused", errno: Int32(truncatingIfNeeded: v["errno"]?.int ?? 0))
                }
                let leftover = decoder.takeRemainder()
                try Task.checkCancellation()
                return GuestStream(channel: ch, leftover: leftover, onClose: { counter.release() })
            } onCancel: { ch.close() }
        } catch {
            ch.close()
            counter.release()
            throw error
        }
    }

    fileprivate func streamClosed() { streamCount = max(0, streamCount - 1); streamHandler?(streamCount) }
}

/// Decrements the stream counter exactly once, from any thread.
final class StreamCounter: @unchecked Sendable {
    private let client: GuestClient
    private let lock = NSLock()
    private var released = false
    init(client: GuestClient) { self.client = client }
    func release() {
        lock.lock(); let r = released; released = true; lock.unlock()
        if !r { Task { await client.streamClosed() } }
    }
}
