import Foundation
import NIOCore

/// What can go wrong on a line to SQL Server, before it is put in plain words.
enum TDSProblem: Error, Equatable {
    /// Bytes that are not the protocol. The line is of no use after this.
    case nonsense
    /// The server cannot encrypt, and the address asks for it.
    case cannotEncrypt
    case server([TDSMessage])
    case closed
}

/// An error the server sent, with its number.
struct TDSMessage: Equatable, Sendable {
    var number: Int32
    var text: String
}

/// TDS 7.4, the protocol of SQL Server, written from Microsoft's MS-TDS document. Everything travels in packets with a header of eight bytes.
enum TDSPacket {
    enum Kind: UInt8 { case batch = 0x01, answer = 0x04, stop = 0x06, login = 0x10, hello = 0x12 }
    static let header = 8
    static let firstSize = 4096

    /// A message cut into packets no larger than `size`.
    static func packets(_ kind: Kind, _ message: ByteBuffer, size: Int = firstSize) -> ByteBuffer {
        var (left, made, number) = (message, ByteBufferAllocator().buffer(capacity: message.readableBytes + header), UInt8(1))
        repeat {
            guard let part = left.readSlice(length: min(left.readableBytes, size - header)) else { break }
            made.writeInteger(kind.rawValue)
            made.writeInteger(UInt8(left.readableBytes == 0 ? 1 : 0))
            made.writeInteger(UInt16(part.readableBytes + header))
            made.writeInteger(UInt16(0))
            made.writeInteger(number)
            made.writeInteger(UInt8(0))
            made.writeImmutableBuffer(part)
            number &+= 1
        } while left.readableBytes > 0
        return made
    }

    /// The next packet's kind and content, or nil until all of it is there.
    static func next(_ buffer: inout ByteBuffer) throws -> (kind: UInt8, isLast: Bool, content: ByteBuffer)? {
        let start = buffer.readerIndex
        guard buffer.readableBytes >= header, let kind = buffer.getInteger(at: start, as: UInt8.self), let status = buffer.getInteger(at: start + 1, as: UInt8.self),
              let length = buffer.getInteger(at: start + 2, as: UInt16.self) else { return nil }
        guard length >= header, [Kind.answer.rawValue, Kind.hello.rawValue].contains(kind) else { throw TDSProblem.nonsense }
        guard buffer.readableBytes >= Int(length) else { return nil }
        buffer.moveReaderIndex(forwardBy: header)
        guard let content = buffer.readSlice(length: Int(length) - header) else { return nil }
        return (kind, status & 1 == 1, content)
    }

    /// A statement as text, with the transaction it belongs to.
    static func batch(_ sql: String, transaction: UInt64) -> ByteBuffer {
        var made = ByteBufferAllocator().buffer(capacity: sql.utf16.count * 2 + 22)
        made.writeMultipleIntegers(UInt32(22), UInt32(18), UInt16(2), transaction, UInt32(1), endianness: .little)
        made.writeUTF16(sql)
        return made
    }
}

extension ByteBuffer {
    mutating func writeUTF16(_ text: String) {
        for unit in text.utf16 { writeInteger(unit, endianness: .little) }
    }

    /// All of it as UTF-16, the low byte first. Half a character becomes the sign for one.
    var utf16: String {
        withUnsafeReadableBytes { bytes in
            String(decoding: stride(from: 0, to: bytes.count - 1, by: 2).lazy.map { UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8 }, as: UTF16.self)
        }
    }
}

/// Reads one thing after another from what has arrived. What is not there yet is `Short`, never a crash.
struct TDSBytes {
    struct Short: Error { var needed: Int }
    private(set) var buffer: ByteBuffer
    private let start: Int
    init(_ buffer: ByteBuffer) { (self.buffer, start) = (buffer, buffer.readerIndex) }
    var used: Int { buffer.readerIndex - start }

    mutating func integer<T: FixedWidthInteger>(_: T.Type = T.self) throws -> T {
        guard let value = buffer.readInteger(endianness: .little, as: T.self) else { throw Short(needed: used + MemoryLayout<T>.size) }
        return value
    }
    mutating func slice(_ count: Int) throws -> ByteBuffer {
        guard count >= 0 else { throw TDSProblem.nonsense }
        guard let slice = buffer.readSlice(length: count) else { throw Short(needed: used + count) }
        return slice
    }
    mutating func skip(_ count: Int) throws { _ = try slice(count) }
    mutating func byte() throws -> Int { Int(try integer(UInt8.self)) }
    mutating func short() throws -> Int { Int(try integer(UInt16.self)) }
    /// Text whose length comes first, in characters: one byte for names, two for messages.
    mutating func name() throws -> String { let count = try byte(); return try slice(count * 2).utf16 }
    mutating func sentence() throws -> String { let count = try short(); return try slice(count * 2).utf16 }
}
