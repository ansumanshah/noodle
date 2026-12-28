import Foundation
import NIOCore
@testable import NoodleData

/// Answers of SQL Server written byte by byte from Microsoft's MS-TDS document.
enum Made {
    static func le<T: FixedWidthInteger>(_ value: T) -> [UInt8] { withUnsafeBytes(of: value.littleEndian, Array.init) }
    static func wide(_ text: String) -> [UInt8] { text.utf16.flatMap { le($0) } }
    static func name(_ text: String) -> [UInt8] { [UInt8(text.utf16.count)] + wide(text) }
    static func sentence(_ text: String) -> [UInt8] { le(UInt16(text.utf16.count)) + wide(text) }
    static func bytes(_ hex: String) -> [UInt8] { hex.split(separator: " ").compactMap { UInt8($0, radix: 16) } }

    static let latin: [UInt8] = [0x09, 0x04, 0xD0, 0x00, 0x34]
    static let utf8: [UInt8] = [0x09, 0x04, 0x00, 0x04, 0x00]
    /// Each column: its type as bytes, then its name.
    static func columns(_ all: [(type: [UInt8], name: String)]) -> [UInt8] { [0x81] + le(UInt16(all.count)) + all.flatMap { le(UInt32(0)) + le(UInt16(1)) + $0.type + name($0.name) } }
    static let int: [UInt8] = [0x26, 4]
    static let text: [UInt8] = [0xE7] + le(UInt16(8000)) + latin
    static func int(_ value: Int32) -> [UInt8] { [4] + le(value) }
    static func text(_ value: String) -> [UInt8] { le(UInt16(value.utf16.count * 2)) + wide(value) }
    static func pieces(_ parts: [[UInt8]], isKnown: Bool = true) -> [UInt8] {
        le(isKnown ? UInt64(parts.joined().count) : UInt64.max - 1) + parts.flatMap { le(UInt32($0.count)) + $0 } + le(UInt32(0))
    }
    static func done(_ status: UInt16 = 0) -> [UInt8] { [0xFD] + le(status) + le(UInt16(0)) + le(UInt64(0)) }
    static func sized(_ kind: UInt8, _ inside: [UInt8]) -> [UInt8] { [kind] + le(UInt16(inside.count)) + inside }
    static func error(_ number: Int32, _ text: String) -> [UInt8] { sized(0xAA, le(number) + [1, 16] + sentence(text) + name("server") + name("") + le(Int32(1))) }
    static let welcome = sized(0xAD, [1, 0x74, 0, 0, 4] + name("Microsoft SQL Server") + [16, 0, 0, 1])
    static func began(_ id: UInt64) -> [UInt8] { sized(0xE3, [8, 8] + le(id) + [0]) }
    static let ended = sized(0xE3, [10, 0, 8] + le(UInt64(7)))
    static func elsewhere(_ host: String, _ port: UInt16) -> [UInt8] {
        let place = [0] + le(port) + sentence(host)
        return sized(0xE3, [20] + le(UInt16(place.count)) + place + [0, 0])
    }

    /// Reads an answer that arrives `size` bytes at a time.
    static func read(_ answer: [UInt8], _ size: Int = .max) throws -> [TDSToken] {
        var tokens = TDSTokens(), found: [TDSToken] = [], left = answer[...]
        while !left.isEmpty {
            tokens.add(ByteBuffer(bytes: left.prefix(size)))
            left = left.dropFirst(size)
            while let next = try tokens.next() { found.append(next.token) }
        }
        if tokens.isHalfway { throw TDSProblem.closed }
        return found
    }
}
