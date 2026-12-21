import Foundation

/// Splits one direction of an HTTP/1.1 connection into heads and body pieces, for observing only: it never changes
/// what is relayed, and on anything it cannot follow it goes quiet.
struct HTTPMessageReader {
    enum Event {
        case head([String])
        case body(Data)
        case end
    }

    private enum State { case head, fixed(Int), chunkSize, chunk(Int), chunkEnd, trailer, untilClose, lost }

    let isResponse: Bool
    /// The connection switched protocols; nothing after it is HTTP.
    private(set) var upgraded = false
    private var state = State.head
    private var buffer = Data()
    private var offset = 0  // consumed bytes of `buffer`, dropped once per feed
    private var unread: Range<Data.Index> { buffer.startIndex + offset..<buffer.endIndex }

    init(isResponse: Bool) { self.isResponse = isResponse }

    /// `onEvent` returns true for a head that has no body whatever its headers say (the reply to a HEAD request).
    mutating func feed(_ data: Data, _ onEvent: (Event) -> Bool) {
        if case .lost = state { return }
        buffer.append(data)
        while step(onEvent) {}
        buffer = Data(buffer[unread])
        offset = 0
    }

    mutating func stop() {
        state = .lost
        (buffer, offset) = (Data(), 0)
    }

    /// The connection ended. True when that completes the message in progress.
    mutating func close() -> Bool {
        if case .untilClose = state { state = .lost; return true }
        return false
    }

    private mutating func take(_ count: Int) -> Data {
        let piece = Data(buffer[unread].prefix(count))
        offset += piece.count
        return piece
    }

    private mutating func line() -> String? {
        guard let end = buffer.range(of: Data("\r\n".utf8), in: unread) else {
            if unread.count > 8192 { state = .lost }
            return nil
        }
        let text = String(decoding: buffer[unread.lowerBound..<end.lowerBound], as: UTF8.self)
        offset = end.upperBound - buffer.startIndex
        return text
    }

    private mutating func step(_ onEvent: (Event) -> Bool) -> Bool {
        switch state {
        case .head:
            guard let end = buffer.range(of: Data("\r\n\r\n".utf8), in: unread) else {
                if unread.count > 64 << 10 { stop() }
                return false
            }
            let lines = String(decoding: buffer[unread.lowerBound..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            offset = end.upperBound - buffer.startIndex
            start(lines, onEvent)
        case .fixed(let left), .chunk(let left):
            guard !unread.isEmpty else { return false }
            let piece = take(left)
            _ = onEvent(.body(piece))
            let rest = left - piece.count
            if case .chunk = state {
                state = rest == 0 ? .chunkEnd : .chunk(rest)
            } else if rest == 0 {
                state = .head
                _ = onEvent(.end)
            } else {
                state = .fixed(rest)
            }
        case .chunkSize:
            guard let text = line() else { return false }
            guard let size = Int(text.prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces), radix: 16), size >= 0 else {
                state = .lost
                return false
            }
            state = size == 0 ? .trailer : .chunk(size)
        case .chunkEnd:
            guard line() != nil else { return false }
            state = .chunkSize
        case .trailer:
            guard let text = line() else { return false }
            if text.isEmpty { state = .head; _ = onEvent(.end) }
        case .untilClose:
            guard !unread.isEmpty else { return false }
            _ = onEvent(.body(take(unread.count)))
        case .lost:
            offset = buffer.count
            return false
        }
        return true
    }

    private mutating func start(_ lines: [String], _ onEvent: (Event) -> Bool) {
        let code = isResponse ? Self.status(lines) : 0
        if code == 101 {
            (state, upgraded) = (.lost, true)
            return
        }
        if isResponse, (100..<200).contains(code) { return }  // interim: the real reply follows
        let bodiless = onEvent(.head(lines)) || code == 204 || code == 304
        let length = Self.header("content-length", lines).flatMap { Int($0) }
        if bodiless {
            state = .head
        } else if Self.header("transfer-encoding", lines)?.lowercased().contains("chunked") == true {
            state = .chunkSize
            return
        } else if let length, length > 0 {
            state = .fixed(length)
            return
        } else if isResponse, length == nil {
            state = .untilClose
            return
        } else {
            state = .head
        }
        _ = onEvent(.end)
    }

    static func status(_ lines: [String]) -> Int {
        let parts = lines.first?.split(separator: " ") ?? []
        return parts.count > 1 ? Int(parts[1]) ?? 0 : 0
    }

    static func header(_ name: String, _ lines: [String]) -> String? {
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), line[..<colon].lowercased() == name else { continue }
            return line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return nil
    }
}
