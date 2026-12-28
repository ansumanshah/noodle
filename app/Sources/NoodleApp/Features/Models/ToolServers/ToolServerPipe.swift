import Foundation
import NoodleCore
import Synchronization

/// Docker's multiplexed stream, frame by frame: an 8-byte header (stream, size), then the bytes.
struct DockerFrames {
    struct Frame: Equatable, Sendable { let isError: Bool; let payload: Data }
    private var buffer = Data()

    mutating func add(_ data: Data) { buffer.append(data) }

    mutating func next() -> Frame? {
        guard buffer.count >= 8 else { return nil }
        let start = buffer.startIndex
        let size = buffer[start + 4 ..< start + 8].reduce(0) { $0 << 8 | Int($1) }
        guard buffer.count >= 8 + size else { return nil }
        let frame = Frame(isError: buffer[start] == 2, payload: Data(buffer[start + 8 ..< start + 8 + size]))
        buffer.removeFirst(8 + size)
        // Data keeps its old start index after removeFirst; a fresh copy keeps the arithmetic above honest.
        buffer = Data(buffer)
        return frame
    }
}

/// Joins pieces into lines. A line past `limit` is dropped whole: half a message is worse than none.
struct LineBuffer {
    private var partial = Data()
    private var skipping = false
    let limit: Int

    init(limit: Int = .max) { self.limit = limit }

    mutating func add(_ data: Data) -> [Data] {
        var lines: [Data] = []
        for (index, piece) in data.split(separator: 10, omittingEmptySubsequences: false).enumerated() {
            if index > 0 {
                if !skipping, !partial.isEmpty { lines.append(partial) }
                partial = Data()
                skipping = false
            }
            if skipping { continue }
            partial.append(piece)
            if partial.count > limit { partial = Data(); skipping = true }
        }
        return lines
    }
}

/// The last lines a container printed, for when it fails.
final class LineLog: @unchecked Sendable {
    private let lock = NSLock()
    private var text = Data()
    func add(_ data: Data) { lock.withLock { text.append(data); if text.count > 64_000 { text = Data(text.suffix(32_000)) } } }
    func last(_ count: Int) -> String {
        let all = lock.withLock { String(decoding: text, as: UTF8.self) }
        return all.split(whereSeparator: \.isNewline).suffix(count).joined(separator: "\n")
    }
}

/// Lines on their way to the page. Keeps the newest `limit` and asks for a look at most ten times a second, so a server that
/// prints without end costs neither memory nor a frozen window.
final class LineQueue: Sendable {
    private let state = Mutex((lines: [String](), waiting: false))
    private let limit: Int
    private let show: @MainActor @Sendable () -> Void

    init(limit: Int, show: @escaping @MainActor @Sendable () -> Void) { self.limit = limit; self.show = show }

    func add(_ line: String) {
        let first = state.withLock { state in
            state.lines.append(line)
            if state.lines.count > limit * 2 { state.lines.removeFirst(limit) }
            defer { state.waiting = true }
            return !state.waiting
        }
        guard first else { return }
        Task { @MainActor [show] in
            try? await Task.sleep(for: .milliseconds(100))
            show()
        }
    }

    func take() -> [String] {
        state.withLock { state in
            defer { state = ([], false) }
            return state.lines.suffix(limit)
        }
    }
}

/// A container and the connection attached to it.
final class AttachedContainer: @unchecked Sendable {
    let id: String
    let stream: DockerDuplex
    private var frames = DockerFrames()

    init(id: String, stream: DockerDuplex) { self.id = id; self.stream = stream }

    /// The next frame, or nil at the end. One reader at a time.
    func receive() async throws -> DockerFrames.Frame? {
        while true {
            if let frame = frames.next() { return frame }
            guard let data = try await stream.receive() else { return nil }
            frames.add(data)
        }
    }
}

/// MCP over a container: messages on its input and output, everything it prints as an error goes to the log.
final class ToolServerPipe: MCPTransport, @unchecked Sendable {
    static let maximumLine = 16_000_000
    private let container: AttachedContainer
    private let api: DockerAPI
    private let log: @Sendable (String) -> Void
    /// Touched only by the one reader (`MCPConnection`'s loop).
    private var output = LineBuffer(limit: ToolServerPipe.maximumLine), errors = LineBuffer(limit: 8_000), ready: [Data] = []

    init(_ container: AttachedContainer, api: DockerAPI, log: @escaping @Sendable (String) -> Void) {
        self.container = container
        self.api = api
        self.log = log
    }

    func send(_ line: Data) async throws { try await container.stream.send(line + [10]) }

    func receive() async throws -> Data? {
        while ready.isEmpty {
            guard let frame = try await container.receive() else { return nil }
            if frame.isError {
                for line in errors.add(frame.payload) { log(String(decoding: line, as: UTF8.self)) }
            } else {
                let lines = output.add(frame.payload)
                // Banners and stray prints belong in the log too: they often say why a server does not answer.
                for line in lines where line.first != UInt8(ascii: "{") { log(String(decoding: line.prefix(8_000), as: UTF8.self)) }
                ready = lines.filter { $0.first == UInt8(ascii: "{") }
            }
        }
        return ready.removeFirst()
    }

    /// Closing the input ends a well-behaved server; the removal ends the others.
    func close() async {
        container.stream.close()
        await api.discardContainer(container.id)
    }
}
