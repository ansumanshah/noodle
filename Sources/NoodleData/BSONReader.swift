import Foundation

/// Reads the bytes MongoDB sends. Only what a question can use: a list is noted and skipped.
struct BSONReader {
    struct Broken: Error {}
    private let bytes: UnsafeRawBufferPointer
    private var at: Int
    private var depth = 0

    private init(_ bytes: UnsafeRawBufferPointer, at: Int) { self.bytes = bytes; self.at = at }

    static func document(_ data: [UInt8]) throws -> DocumentValue {
        try data.withUnsafeBytes { var reader = BSONReader($0, at: 0); return try reader.fields() }
    }

    /// The documents in `cursor.firstBatch` or `cursor.nextBatch`, made one by one so that a big batch is not held twice.
    static func batch<T>(_ data: [UInt8], _ make: (DocumentValue) -> T) throws -> [T] {
        try data.withUnsafeBytes { bytes in
            var reader = BSONReader(bytes, at: 0), made: [T] = []
            try reader.each { name, type, reader in
                guard name == "cursor", type == 3 else { return try reader.skip(type) }
                try reader.each { name, type, reader in
                    guard name == "firstBatch" || name == "nextBatch", type == 4 else { return try reader.skip(type) }
                    try reader.each { _, type, reader in
                        guard type == 3 else { return try reader.skip(type) }
                        made.append(make(try reader.fields()))
                    }
                }
            }
            return made
        }
    }

    private mutating func each(_ element: (String, UInt8, inout BSONReader) throws -> Void) throws {
        let end = at + Int(try int32())
        guard end <= bytes.count, end > at else { throw Broken() }
        while at < end - 1 {
            let type = try take(1)[0], name = try word()
            try element(name, type, &self)
        }
        at = end
    }

    private mutating func fields() throws -> DocumentValue {
        // Columns come from four levels. What is below is stepped over, so a reply cannot go deeper than this Mac can follow.
        guard depth < 6 else { try skip(0x03); return .other }
        depth += 1
        defer { depth -= 1 }
        var fields: [DocumentValue.Field] = []
        try each { name, type, reader in fields.append(.init(name: name, value: try reader.value(type))) }
        return .fields(fields)
    }

    private mutating func value(_ type: UInt8) throws -> DocumentValue {
        switch type {
        case 0x01: return .double(try number(Double.self))
        case 0x02, 0x0E: return .text(try text())
        case 0x03: return try fields()
        case 0x07: return .text(try take(12).map { Self.hex[Int($0)] }.joined())
        case 0x08: return .bool(try take(1)[0] != 0)
        case 0x09: return .time(try number(Int64.self))
        case 0x10: return .int(Int64(try int32()))
        case 0x11: return .time(Int64(UInt64(bitPattern: try number(Int64.self)) >> 32) * 1000)
        case 0x12: return .int(try number(Int64.self))
        case 0x13:
            let (low, high) = (try number(UInt64.self), try number(UInt64.self))
            return Self.decimal(low, high).map { .double($0) } ?? .null
        case 0x06, 0x0A: return .null
        case 0x05:
            // A UUID is an id like any other.
            let length = Int(try int32()), kind = try take(1)[0], data = try take(length)
            guard kind == 4, length == 16 else { return .other }
            let all = data.map { Self.hex[Int($0)] }.joined(), marks = [8, 12, 16, 20]
            return .text(all.enumerated().map { (marks.contains($0.offset) ? "-" : "") + String($0.element) }.joined())
        default: try skip(type); return .other
        }
    }

    private mutating func skip(_ type: UInt8) throws {
        switch type {
        case 0x03, 0x04, 0x0F: let length = Int(try int32()); guard length >= 4 else { throw Broken() }; _ = try take(length - 4)
        case 0x02, 0x0D, 0x0E: _ = try take(Int(try int32()))
        case 0x05: _ = try take(Int(try int32()) + 1)
        case 0x07: _ = try take(12)
        case 0x08: _ = try take(1)
        case 0x10: _ = try take(4)
        case 0x01, 0x09, 0x11, 0x12: _ = try take(8)
        case 0x13: _ = try take(16)
        case 0x0B: _ = try word(); _ = try word()
        case 0x0C: _ = try take(Int(try int32())); _ = try take(12)
        case 0x06, 0x0A, 0x7F, 0xFF: break
        default: throw Broken()
        }
    }

    private static let hex = (0...255).map { String(format: "%02x", $0) }

    /// Digits times a power of ten. Prices are kept this way; 15 digits of one survive in a Double.
    static func decimal(_ low: UInt64, _ high: UInt64) -> Double? {
        // Infinity, not a number, and a form no driver writes.
        guard (high >> 61) & 3 != 3 else { return nil }
        let exponent = Int((high >> 49) & 0x3FFF) - 6176, digits = UInt128(high & 0x1_FFFF_FFFF_FFFF) << 64 | UInt128(low)
        return Double("\(high >> 63 == 1 ? "-" : "")\(digits)e\(exponent)")
    }

    private mutating func take(_ count: Int) throws -> UnsafeRawBufferPointer.SubSequence {
        guard count >= 0, at + count <= bytes.count else { throw Broken() }
        defer { at += count }
        return UnsafeRawBufferPointer(rebasing: bytes[at..<at + count])[...]
    }
    private mutating func number<T: BitwiseCopyable>(_: T.Type) throws -> T {
        let place = at
        _ = try take(MemoryLayout<T>.size)
        return bytes.loadUnaligned(fromByteOffset: place, as: T.self)
    }
    private mutating func int32() throws -> Int32 { try number(Int32.self) }
    private mutating func text() throws -> String { let length = Int(try int32()); return String(decoding: try take(length).dropLast(), as: UTF8.self) }
    private mutating func word() throws -> String {
        guard let end = bytes[at...].firstIndex(of: 0) else { throw Broken() }
        defer { at = end + 1 }
        return String(decoding: bytes[at..<end], as: UTF8.self)
    }
}
