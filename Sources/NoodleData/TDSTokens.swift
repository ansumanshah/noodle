import Foundation
import NIOCore
import NoodleCore

/// One piece of an answer.
enum TDSToken: Equatable, Sendable {
    case columns([String])
    case row([JSONValue])
    case error(TDSMessage)
    /// The login was taken.
    case welcome
    case packetSize(Int)
    /// The transaction that is open now, 0 for none.
    case transaction(UInt64)
    /// Ask this server instead, as Azure does.
    case elsewhere(host: String, port: Int)
    /// `isLast`: nothing follows. `isStopped`: the server heard the request to stop.
    case done(isLast: Bool, isStopped: Bool)
    case nothing
}

/// Reads an answer as it arrives. Only the piece that is still incomplete is kept as bytes.
struct TDSTokens {
    /// More than SQL Server gives, so a wrong count cannot make rows of nothing without end.
    static let mostColumns = 4096
    private static let longest = 2 * TDSType.longest
    private var waiting = ByteBuffer()
    /// How many bytes the incomplete piece needs, so a long value is not read again for each packet.
    private var needed = 1
    private var columns: [TDSType] = []

    mutating func add(_ content: ByteBuffer) {
        if waiting.readableBytes == 0 { waiting = content } else {
            waiting.discardReadBytes()
            waiting.writeImmutableBuffer(content)
        }
    }

    /// Whether an answer ended in the middle of a piece.
    var isHalfway: Bool { waiting.readableBytes > 0 }

    /// The next piece and how many bytes it took, or nil until all of it is there.
    mutating func next() throws -> (token: TDSToken, size: Int)? {
        guard waiting.readableBytes >= needed else { return nil }
        do {
            var bytes = TDSBytes(waiting)
            let token = try read(&bytes)
            waiting.moveReaderIndex(forwardBy: bytes.used)
            needed = 1
            return (token, bytes.used)
        } catch let short as TDSBytes.Short {
            guard short.needed <= Self.longest else { throw TDSProblem.nonsense }
            needed = max(short.needed, waiting.readableBytes + 1)
            return nil
        }
    }

    private mutating func read(_ bytes: inout TDSBytes) throws -> TDSToken {
        let kind = try bytes.byte()
        switch kind {
        case 0x81: return try described(&bytes)
        case 0xD1:
            guard !columns.isEmpty else { throw TDSProblem.nonsense }
            return .row(try columns.map { try $0.value(&bytes) })
        case 0xD2:
            guard !columns.isEmpty else { throw TDSProblem.nonsense }
            // One bit for each column that has nothing.
            let empty = Array(try bytes.slice((columns.count + 7) / 8).readableBytesView)
            return .row(try columns.enumerated().map { i, column in empty[i / 8] >> (i % 8) & 1 == 1 ? .null : try column.value(&bytes) })
        case 0xFD, 0xFE, 0xFF:
            let status = try bytes.short()
            try bytes.skip(10)
            // Inside a procedure more always follows.
            return .done(isLast: kind != 0xFF && status & 0x01 == 0, isStopped: status & 0x20 != 0)
        case 0xAA, 0xAB: return try inside(&bytes) { part in
            let number = try part.integer(Int32.self)
            try part.skip(2)
            let text = try part.sentence()
            return kind == 0xAA ? .error(TDSMessage(number: number, text: text)) : .nothing
        }
        case 0xE3: return try inside(&bytes, Self.changed)
        case 0xAD: return try inside(&bytes) { _ in .welcome }
        case 0xA9: return try inside(&bytes) { _ in .nothing }
        case 0x79:
            try bytes.skip(4)
            return .nothing
        case 0xAE:
            while try bytes.byte() != 0xFF {
                let size = Int(try bytes.integer(UInt32.self))
                guard size < 1 << 16 else { throw TDSProblem.nonsense }
                try bytes.skip(size)
            }
            return .nothing
        default: throw TDSProblem.nonsense
        }
    }

    /// A piece that says its length. Once it is all there, something missing inside is a wrong length and not a reason to wait.
    private func inside(_ bytes: inout TDSBytes, _ read: (inout TDSBytes) throws -> TDSToken) throws -> TDSToken {
        let size = try bytes.short()
        var part = TDSBytes(try bytes.slice(size))
        do { return try read(&part) } catch is TDSBytes.Short { throw TDSProblem.nonsense }
    }

    private mutating func described(_ bytes: inout TDSBytes) throws -> TDSToken {
        let count = try bytes.short()
        guard count != 0xFFFF else { return .nothing }
        guard (1...Self.mostColumns).contains(count) else { throw TDSProblem.nonsense }
        var names: [String] = [], types: [TDSType] = []
        for number in 1...count {
            try bytes.skip(6)
            let type = try TDSType(&bytes)
            if [0x22, 0x23, 0x63].contains(type.code) { for _ in 0..<(try bytes.byte()) { _ = try bytes.sentence() } }
            let name = try bytes.name()
            guard !type.isUnreadable else {
                let shown = name.isEmpty ? String(localized: "Column \(number)") : name
                throw DataRefusal(type.code == 0x62 ? String(localized: "\(shown) can hold values of any type, which Noodle cannot show. Write cast(\(shown) as nvarchar(4000)) instead.")
                    : String(localized: "\(shown) is a place, a tree or a type of your own, which Noodle cannot show. Write \(shown).ToString() instead."))
            }
            names.append(name)
            types.append(type)
        }
        columns = types
        return .columns(names)
    }

    private static func changed(_ part: inout TDSBytes) throws -> TDSToken {
        switch try part.byte() {
        case 4:
            guard let size = Int(try part.name()), (512...32767).contains(size) else { throw TDSProblem.nonsense }
            return .packetSize(size)
        case 8:
            guard try part.byte() == 8 else { throw TDSProblem.nonsense }
            return .transaction(try part.integer())
        case 9, 10, 12, 17: return .transaction(0)
        case 20:
            try part.skip(2)
            guard try part.byte() == 0, case let port = try part.short(), port > 0, case let host = try part.sentence(), !host.isEmpty else { throw TDSProblem.nonsense }
            return .elsewhere(host: host, port: port)
        default: return .nothing
        }
    }
}
