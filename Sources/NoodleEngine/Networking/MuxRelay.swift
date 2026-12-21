import Foundation
import NoodleCore

/// Every connection to one published TCP port over one guest `relay_mux` stream, so a new client connection is a
/// frame on an open link. Frames, the 64 KiB per-direction window and limits: docs/architecture/protocol.md.
/// The link opens on the first connection and is reopened after it ends.
final class MuxRelay: @unchecked Sendable {
    enum Kind { static let open: UInt8 = 0, data: UInt8 = 1, eof: UInt8 = 2, close: UInt8 = 3, window: UInt8 = 4 }
    static let window = 64 * 1024
    static let maxPayload = 16 * 1024
    static let headerLength = 9

    private let openLink: @Sendable () async throws -> GuestStream
    private let lock = NSLock()
    private var link: Task<GuestStream, Error>?
    private var conns: [UInt32: Conn] = [:]
    private var nextID: UInt32 = 1
    private var stopped = false

    init(open: @escaping @Sendable () async throws -> GuestStream) { openLink = open }

    static func frame(_ id: UInt32, _ kind: UInt8, _ payload: Data = Data()) -> Data {
        var d = Data(capacity: headerLength + payload.count)
        withUnsafeBytes(of: id.bigEndian) { d.append(contentsOf: $0) }
        d.append(kind)
        withUnsafeBytes(of: UInt32(payload.count).bigEndian) { d.append(contentsOf: $0) }
        d.append(payload)
        return d
    }

    /// One accepted client, until both directions finish or either side drops it.
    func serve(_ client: FDChannel) async {
        let stream: GuestStream
        do { stream = try await currentLink() } catch { client.close(); return }
        let registered: (UInt32, Conn)? = lock.withLock {
            if stopped { return nil }
            let id = nextID; nextID &+= 1
            let conn = Conn(id: id)
            conns[id] = conn
            return (id, conn)
        }
        guard let (id, conn) = registered else { client.close(); return }
        defer { lock.withLock { conns[id] = nil }; client.close() }
        do { try await stream.write(Self.frame(id, Kind.open)) } catch { return }
        await withTaskGroup(of: Void.self) { group in
            group.addTask {   // client -> guest, within the guest's window
                while let d = try? await client.read() {
                    var off = 0
                    while off < d.count {
                        let n = min(Self.maxPayload, d.count - off)
                        guard await conn.take(n) else { return }
                        guard (try? await stream.write(Self.frame(id, Kind.data, d.subdata(in: off..<off + n)))) != nil else { return }
                        off += n
                    }
                }
                if !conn.isClosed { try? await stream.write(Self.frame(id, Kind.eof)) }
            }
            group.addTask {   // guest -> client, returning window as bytes reach the client
                for await event in conn.events {
                    switch event {
                    case .data(let d):
                        do { try await client.write(d) } catch {
                            conn.close()
                            try? await stream.write(Self.frame(id, Kind.close))
                            client.close()
                            return
                        }
                        var n = UInt32(d.count).bigEndian
                        try? await stream.write(Self.frame(id, Kind.window, Data(bytes: &n, count: 4)))
                    case .eof: client.shutdownWrite()
                    }
                }
                client.close()   // guest closed: ends the other direction's read too
            }
        }
    }

    func stop() {
        let l: Task<GuestStream, Error>? = lock.withLock { stopped = true; defer { link = nil }; return link }
        l?.cancel()
        Task { (try? await l?.value)?.close() }
        closeAll()
    }

    private func closeAll() {
        let all = lock.withLock { Array(conns.values) }
        for c in all { c.close() }
    }

    private func currentLink() async throws -> GuestStream {
        let t: Task<GuestStream, Error> = lock.withLock {
            if let l = link { return l }
            let t = Task { () async throws -> GuestStream in
                let s = try await openLink()
                Task.detached { await self.read(s) }
                return s
            }
            link = t
            return t
        }
        do { return try await t.value } catch {
            lock.withLock { if link == t { link = nil } }
            throw error
        }
    }

    /// Dispatch guest frames to their connections; never waits on a client, so one slow client stalls nothing.
    private func read(_ s: GuestStream) async {
        var buf = Data()
        while let chunk = try? await s.readChunk() {
            buf.append(chunk)
            var off = buf.startIndex
            while buf.endIndex - off >= Self.headerLength {
                let id = buf[off..<off + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
                let kind = buf[off + 4]
                let len = Int(buf[off + 5..<off + 9].reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
                guard len <= Self.maxPayload else { buf = Data(); off = buf.startIndex; s.close(); break }
                guard buf.endIndex - off >= Self.headerLength + len else { break }
                let payload = buf.subdata(in: off + Self.headerLength..<off + Self.headerLength + len)
                off += Self.headerLength + len
                let conn = lock.withLock { conns[id] }
                guard let conn else { continue }
                switch kind {
                case Kind.data: conn.deliver(.data(payload))
                case Kind.eof: conn.deliver(.eof)
                case Kind.close: conn.close()
                case Kind.window where payload.count == 4: conn.grant(Int(payload.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }))
                default: break
                }
            }
            buf = buf.subdata(in: off..<buf.endIndex)
        }
        s.close()
        let current = lock.withLock { link }
        if let current, (try? await current.value) === s { lock.withLock { if link == current { link = nil } } }
        closeAll()
    }

    final class Conn: @unchecked Sendable {
        enum Event { case data(Data), eof }
        let id: UInt32
        let events: AsyncStream<Event>
        private let sink: AsyncStream<Event>.Continuation
        private let lock = NSLock()
        private var credit = MuxRelay.window
        private var waiter: (need: Int, cont: CheckedContinuation<Bool, Never>)?
        private var closed = false

        init(id: UInt32) {
            self.id = id
            (events, sink) = AsyncStream.makeStream(of: Event.self)
        }

        var isClosed: Bool { lock.withLock { closed } }
        func deliver(_ e: Event) { sink.yield(e) }

        /// Wait until the guest will take `n` more bytes. False once the connection is gone.
        func take(_ n: Int) async -> Bool {
            await withCheckedContinuation { cont in
                let now: Bool? = lock.withLock {
                    if closed { return false }
                    if credit >= n { credit -= n; return true }
                    waiter = (n, cont)
                    return nil
                }
                if let now { cont.resume(returning: now) }
            }
        }

        func grant(_ n: Int) {
            let ready: CheckedContinuation<Bool, Never>? = lock.withLock {
                credit += n
                guard let w = waiter, credit >= w.need else { return nil }
                credit -= w.need; waiter = nil
                return w.cont
            }
            ready?.resume(returning: true)
        }

        func close() {
            let w = lock.withLock { closed = true; defer { waiter = nil }; return waiter }
            w?.cont.resume(returning: false)
            sink.finish()
        }
    }
}
