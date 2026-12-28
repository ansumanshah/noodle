import Foundation
import NIOCore
import NoodleCore

extension TDSType {
    /// One value's bytes as JSON. A length that does not go with the type is an error.
    func decoded(_ data: ByteBuffer) throws -> JSONValue {
        var bytes = TDSBytes(data)
        let size = data.readableBytes
        switch code {
        case 0x30, 0x34, 0x38, 0x7F, 0x26:
            switch size {
            case 1: return .int(Int64(try bytes.integer(UInt8.self)))
            case 2: return .int(Int64(try bytes.integer(Int16.self)))
            case 4: return .int(Int64(try bytes.integer(Int32.self)))
            case 8: return .int(try bytes.integer(Int64.self))
            default: throw TDSProblem.nonsense
            }
        case 0x32, 0x68:
            guard size == 1 else { throw TDSProblem.nonsense }
            return .bool(try bytes.integer(UInt8.self) != 0)
        case 0x3B, 0x3E, 0x6D:
            guard size == 4 || size == 8 else { throw TDSProblem.nonsense }
            // A short number as it is written, not with the digits it gains on the way to a long one.
            let number = size == 8 ? Double(bitPattern: try bytes.integer(UInt64.self)) : Double(Float(bitPattern: try bytes.integer(UInt32.self)).description) ?? .nan
            return number.isFinite ? .double(number) : .null
        case 0x3C, 0x7A, 0x6E:
            guard size == 4 || size == 8 else { throw TDSProblem.nonsense }
            if size == 4 { return Self.number(Int64(try bytes.integer(Int32.self)), scale: 4) }
            let (high, low) = (try bytes.integer(Int32.self), try bytes.integer(UInt32.self))
            return Self.number(Int64(high) << 32 | Int64(low), scale: 4)
        case 0x6A, 0x6C, 0x37, 0x3F:
            guard [5, 9, 13, 17].contains(size) else { throw TDSProblem.nonsense }
            let isNegative = try bytes.byte() == 0
            var digits: UInt128 = 0
            for i in 0..<(size - 1) / 4 { digits |= UInt128(try bytes.integer(UInt32.self)) << (32 * i) }
            return Self.number(digits, isNegative: isNegative, scale: scale)
        case 0x3A, 0x3D, 0x6F, 0x28, 0x29, 0x2A, 0x2B: return .string(try time(&bytes, size))
        case 0x24:
            guard size == 16 else { throw TDSProblem.nonsense }
            let (a, b, c) = (try bytes.integer(UInt32.self), try bytes.integer(UInt16.self), try bytes.integer(UInt16.self))
            let rest = try bytes.slice(8).readableBytesView.map { String(format: "%02x", $0) }.joined()
            return .string(String(format: "%08x-%04x-%04x-", a, b, c) + rest.prefix(4) + "-" + rest.dropFirst(4))
        case 0x25, 0x2D, 0xA5, 0xAD, 0x22:
            // The start is enough to tell files apart, and nobody reads the rest here.
            return .string("0x" + data.readableBytesView.prefix(1000).map { String(format: "%02x", $0) }.joined() + (size > 1000 ? "…" : ""))
        default: return .string(encoding.text(data))
        }
    }

    private static func number(_ value: Int64, scale: Int) -> JSONValue { number(UInt128(value.magnitude), isNegative: value < 0, scale: scale) }

    /// Exact digits. Whole numbers stay whole, and one too long for a number here stays text, as with MySQL.
    static func number(_ digits: UInt128, isNegative: Bool, scale: Int) -> JSONValue {
        var text = String(digits)
        if scale > 0 {
            text = String(repeating: "0", count: max(0, scale + 1 - text.count)) + text
            text.insert(".", at: text.index(text.endIndex, offsetBy: -scale))
        }
        if isNegative, digits != 0 { text = "-" + text }
        return Int64(text).map(JSONValue.int) ?? Double(text).map(JSONValue.double) ?? .string(text)
    }

    // MARK: Times

    private func time(_ bytes: inout TDSBytes, _ size: Int) throws -> String {
        switch code {
        case 0x3A, 0x3D, 0x6F:
            guard size == 4 || size == 8 else { throw TDSProblem.nonsense }
            // Counted from 1900, in minutes, or in parts of 300 to a second.
            if size == 4 {
                let (day, minutes) = (try bytes.short(), try bytes.short())
                return try Self.day(Self.from1900 + day) + " " + Self.clock(UInt64(minutes) * 60, scale: 0)
            }
            let (day, parts) = (Int(try bytes.integer(Int32.self)), UInt64(try bytes.integer(UInt32.self)))
            return try Self.day(Self.from1900 + day) + " " + Self.clock((parts * 1000 + 150) / 300, scale: 3)
        case 0x28:
            guard size == 3 else { throw TDSProblem.nonsense }
            return try Self.day(Self.days(&bytes))
        case 0x29: return try Self.clock(count(&bytes, size), scale: scale)
        case 0x2A:
            let clock = try count(&bytes, size - 3)
            return try Self.day(Self.days(&bytes)) + " " + Self.clock(clock, scale: scale)
        default:
            // Kept as UTC beside how far the clock was from it. Shown as that clock.
            let (clock, day, minutes) = (try count(&bytes, size - 5), try Self.days(&bytes), Int(try bytes.integer(Int16.self)))
            guard abs(minutes) <= 14 * 60 else { throw TDSProblem.nonsense }
            let unit = Int64(Self.power(scale)), whole = 86400 * unit
            let moved = Int64(clock) + Int64(minutes * 60) * unit, over = moved < 0 ? -1 : moved >= whole ? 1 : 0
            let zone = String(format: "%02d:%02d", abs(minutes) / 60, abs(minutes) % 60)
            return try Self.day(day + over) + " " + Self.clock(UInt64(max(0, moved - Int64(over) * whole)), scale: scale) + (minutes < 0 ? " -" : " +") + zone
        }
    }

    private static let from1900 = 693_595
    private static func power(_ scale: Int) -> UInt64 { (0..<scale).reduce(1) { made, _ in made * 10 } }
    private static func days(_ bytes: inout TDSBytes) throws -> Int { let low = try bytes.short(); return try low | bytes.byte() << 16 }

    private func count(_ bytes: inout TDSBytes, _ size: Int) throws -> UInt64 {
        guard size == (scale <= 2 ? 3 : scale <= 4 ? 4 : 5) else { throw TDSProblem.nonsense }
        var made: UInt64 = 0
        for i in 0..<size { made |= UInt64(try bytes.byte()) << (8 * i) }
        return made
    }

    /// Seconds since midnight with `scale` digits after the point. Zeros at the end say nothing.
    private static func clock(_ count: UInt64, scale: Int) throws -> String {
        let unit = power(scale), seconds = count / unit
        guard seconds < 86400 else { throw TDSProblem.nonsense }
        var text = String(format: "%02d:%02d:%02d", Int(seconds / 3600), Int(seconds / 60 % 60), Int(seconds % 60))
        let part = String(count % unit)
        if part != "0" {
            text += "." + String(repeating: "0", count: scale - part.count) + part
            while text.hasSuffix("0") { text.removeLast() }
        }
        return text
    }

    /// Days since 1 January of year 1, as `2026-12-14`.
    static func day(_ days: Int) throws -> String {
        guard (0...3_652_058).contains(days) else { throw TDSProblem.nonsense }
        // Whole spans of 400, 100, 4 and 1 years. The last day of a span belongs to it, not to the next.
        let centuries = min(3, days % 146_097 / 36_524), inCentury = days % 146_097 - centuries * 36_524
        let years = min(3, inCentury % 1461 / 365), year = days / 146_097 * 400 + centuries * 100 + inCentury / 1461 * 4 + years + 1
        var left = inCentury % 1461 - years * 365, month = 0
        let isLeap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let lengths = [31, isLeap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        while left >= lengths[month] { left -= lengths[month]; month += 1 }
        return String(format: "%04d-%02d-%02d", year, month + 1, left + 1)
    }
}
