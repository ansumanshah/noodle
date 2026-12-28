import Foundation

/// Docker's multiplexed stream: `[stream, 0, 0, 0, size u32 BE]` then `size` bytes, split anywhere by the socket.
/// Payload is passed on as it arrives, so a large frame is never held whole.
struct MuxDecoder {
    private var header: [UInt8] = []
    private var remaining = 0

    mutating func feed(_ data: Data, _ emit: (UInt8, Data) throws -> Void) rethrows {
        var index = data.startIndex
        while index < data.endIndex {
            if remaining == 0 {
                header.append(data[index])
                index += 1
                guard header.count == 8 else { continue }
                remaining = header[4...].reduce(0) { $0 << 8 | Int($1) }
                if remaining == 0 { header = [] }
            } else {
                let end = index + min(remaining, data.endIndex - index)
                try emit(header[0], data[index..<end])
                remaining -= end - index
                index = end
                if remaining == 0 { header = [] }
            }
        }
    }
}

/// Keeps the last `limit` bytes of what is appended, and says when the start was cut.
struct TailBuffer {
    let limit: Int
    private var bytes = Data()
    private var total = 0

    init(limit: Int = 65_536) { self.limit = limit }

    mutating func append(_ data: Data) {
        total += data.count
        bytes.append(data)
        if bytes.count > limit * 2 { bytes = Data(bytes.suffix(limit)) }
    }

    var isEmpty: Bool { total == 0 }

    var text: String {
        // Do not start in the middle of a UTF-8 character.
        let kept = total > limit ? bytes.suffix(limit).drop { $0 & 0xC0 == 0x80 } : bytes[...]
        var text = String(decoding: kept, as: UTF8.self)
        // Each byte that is not text becomes three, so binary output can grow past the limit again.
        let grew = text.utf8.count > limit
        if grew { text = String(decoding: text.utf8.suffix(limit).drop { $0 & 0xC0 == 0x80 }, as: UTF8.self) }
        return total > limit || grew ? "[Cut: only the last \(limit / 1024) KB of \(total) bytes is shown.]\n" + text : text
    }
}
