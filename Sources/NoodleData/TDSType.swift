import Foundation
import NIOCore
import NoodleCore

/// How one column's values are written, as the server describes it before the rows.
struct TDSType: Equatable, Sendable {
    enum Layout: Equatable, Sendable {
        case fixed(Int)
        /// A length of one byte first, zero for nothing.
        case byteLength
        /// A length of two bytes first, 0xFFFF for nothing.
        case shortLength
        /// Any size, in pieces.
        case pieces
        /// The old text, ntext and image.
        case pointer
    }
    /// Longer than this is refused, so a wrong length cannot fill the memory.
    static let longest = 64 << 20
    static let tooLong = DataRefusal(String(localized: "One value is larger than 64 MB. Ask for part of it, as in substring(name, 1, 1000)."))

    var code: UInt8
    var layout: Layout
    var scale = 0
    var encoding = TDSEncoding.utf16

    init(_ bytes: inout TDSBytes) throws {
        code = try bytes.integer()
        switch code {
        case 0x1F: layout = .fixed(0)
        case 0x30, 0x32: layout = .fixed(1)
        case 0x34: layout = .fixed(2)
        case 0x38, 0x3A, 0x3B, 0x7A: layout = .fixed(4)
        case 0x3C, 0x3D, 0x3E, 0x7F: layout = .fixed(8)
        case 0x24, 0x26, 0x68, 0x6D, 0x6E, 0x6F, 0x25, 0x2D:
            layout = .byteLength
            try bytes.skip(1)
        case 0x27, 0x2F:
            layout = .byteLength
            try bytes.skip(1)
            encoding = try TDSEncoding(&bytes)
        case 0x6A, 0x6C, 0x37, 0x3F:
            layout = .byteLength
            try bytes.skip(2)
            scale = try bytes.byte()
            guard scale <= 38 else { throw TDSProblem.nonsense }
        case 0x28: layout = .byteLength
        case 0x29, 0x2A, 0x2B:
            layout = .byteLength
            scale = try bytes.byte()
            guard scale <= 7 else { throw TDSProblem.nonsense }
        case 0xA5, 0xAD, 0xA7, 0xAF, 0xE7, 0xEF:
            layout = try bytes.short() == 0xFFFF ? .pieces : .shortLength
            if ![0xA5, 0xAD].contains(code) { encoding = try TDSEncoding(&bytes) }
            if [0xE7, 0xEF].contains(code) { encoding = .utf16 }
        case 0x22, 0x23, 0x63:
            layout = .pointer
            try bytes.skip(4)
            if code != 0x22 { encoding = try TDSEncoding(&bytes) }
            if code == 0x63 { encoding = .utf16 }
        case 0xF1:
            layout = .pieces
            if try bytes.byte() == 1 { _ = (try bytes.name(), try bytes.name(), try bytes.sentence()) }
        case 0xF0:
            layout = .pieces
            try bytes.skip(2)
            _ = (try bytes.name(), try bytes.name(), try bytes.name(), try bytes.sentence())
        case 0x62:
            layout = .pointer
            try bytes.skip(4)
        default: throw TDSProblem.nonsense
        }
    }

    /// Kinds of value without a plain form. The name comes after the type, so the column is refused by whoever reads that.
    var isUnreadable: Bool { code == 0xF0 || code == 0x62 }

    func value(_ bytes: inout TDSBytes) throws -> JSONValue {
        switch layout {
        case .fixed(let size): return size == 0 ? .null : try decoded(bytes.slice(size))
        case .byteLength:
            let size = try bytes.byte()
            return size == 0 ? .null : try decoded(bytes.slice(size))
        case .shortLength:
            let size = try bytes.short()
            return size == 0xFFFF ? .null : try decoded(bytes.slice(size))
        case .pointer:
            let pointer = try bytes.byte()
            if pointer == 0 { return .null }
            try bytes.skip(pointer + 8)
            let size = Int(try bytes.integer(UInt32.self))
            guard size <= Self.longest else { throw Self.tooLong }
            return try decoded(bytes.slice(size))
        case .pieces: return try pieces(&bytes)
        }
    }

    private func pieces(_ bytes: inout TDSBytes) throws -> JSONValue {
        let total = try bytes.integer(UInt64.self)
        if total == .max { return .null }
        let isKnown = total != .max - 1
        guard !isKnown || total <= UInt64(Self.longest) else { throw Self.tooLong }
        // Waits for the whole value at once where its size is known, and copies nothing before all of it is there.
        if isKnown, bytes.buffer.readableBytes < Int(total) + 4 { throw TDSBytes.Short(needed: bytes.used + Int(total) + 4) }
        var look = bytes, size = 0
        while case let next = Int(try look.integer(UInt32.self)), next > 0 {
            size += next
            guard size <= Self.longest else { throw Self.tooLong }
            try look.skip(next)
        }
        guard !isKnown || size == Int(total) else { throw TDSProblem.nonsense }
        var whole = ByteBufferAllocator().buffer(capacity: size)
        while case let next = Int(try bytes.integer(UInt32.self)), next > 0 { whole.writeImmutableBuffer(try bytes.slice(next)) }
        return try decoded(whole)
    }
}
