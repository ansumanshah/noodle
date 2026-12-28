import Foundation
import NIOCore
import NoodleCore
import Testing
@testable import NoodleData

/// The protocol of SQL Server, on bytes and without a server.
@Suite struct TDSTests {
    @Test func theDocumentsOwnExamplesAreReadAndWritten() throws {
        let answer = Made.bytes("81 01 00 00 00 00 00 20 00 A7 03 00 09 04 D0 00 34 03 62 00 61 00 72 00 D1 03 00 66 6F 6F FD 10 00 C1 00 01 00 00 00 00 00 00 00")
        #expect(try Made.read(answer) == [.columns(["bar"]), .row([.string("foo")]), .done(isLast: true, isStopped: false)])
        let batch = TDSPacket.packets(.batch, TDSPacket.batch("\nselect 'foo' as 'bar'\n        ", transaction: 1 << 56))
        // The example counts no open request. The text beside it asks for one, so that byte differs.
        let start = Made.bytes("01 01 00 5C 00 00 01 00 16 00 00 00 12 00 00 00 02 00 00 00 00 00 00 00 00 01 01 00 00 00 0A 00 73 00 65 00")
        #expect(batch.readableBytes == 0x5C && Array(batch.readableBytesView.prefix(start.count)) == start)
        #expect(TDSLogin.hidden("a") == [0xB3, 0xA5])
    }

    /// One of each type, whole and in every pair of halves, and one byte at a time.
    @Test func everyTypeIsReadHoweverItArrives() throws {
        let day = Made.bytes("07 24 0B"), noon = Made.bytes("00 E0 34 95 64")
        let all: [(type: [UInt8], value: [UInt8], wanted: JSONValue)] = [
            (Made.int, Made.int(-7), .int(-7)), ([0x26, 8], [8] + Made.le(Int64.max), .int(.max)), ([0x26, 1], [1, 255], .int(255)), ([0x26, 2], [2] + Made.le(Int16(-2)), .int(-2)), ([0x38], Made.le(Int32(5)), .int(5)),
            (Made.int, [0], .null), ([0x68, 1], [1, 1], .bool(true)), ([0x6D, 8], [8] + Made.le((1.5).bitPattern), .double(1.5)), ([0x6D, 4], [4] + Made.le(Float(0.25).bitPattern), .double(0.25)),
            ([0x6C, 9, 10, 2], [5, 0] + Made.le(UInt32(1234)), .double(-12.34)), ([0x6A, 17, 38, 0], [9, 1] + Made.le(UInt64(1_234_567_890_123_456_789)), .int(1_234_567_890_123_456_789)),
            ([0x6E, 8], [8] + Made.le(Int32(0)) + Made.le(UInt32(12_3400)), .double(12.34)), ([0x6E, 4], [4] + Made.le(Int32(-5000)), .double(-0.5)),
            (Made.text, Made.text("Zoë 🍜"), .string("Zoë 🍜")), (Made.text, [0xFF, 0xFF], .null), ([0xA7, 9, 0] + Made.latin, [3, 0, 0x80, 0x65, 0xE9], .string("€eé")),
            ([0xA7, 9, 0] + Made.utf8, [3, 0] + Array("né".utf8), .string("né")),
            ([0xE7, 0xFF, 0xFF] + Made.latin, Made.pieces([[0x61], [0x00, 0x62, 0x00]]), .string("ab")), ([0xE7, 0xFF, 0xFF] + Made.latin, Made.pieces([Made.wide("x")], isKnown: false), .string("x")),
            ([0xE7, 0xFF, 0xFF] + Made.latin, Made.le(UInt64.max), .null), ([0xF1, 0], Made.pieces([Made.wide("<a/>")]), .string("<a/>")),
            ([0xA5, 9, 0], [2, 0, 0xAB, 0x01], .string("0xab01")), ([0x24, 16], [16] + Made.bytes("33 22 11 00 55 44 77 66 88 99 AA BB CC DD EE FF"), .string("00112233-4455-6677-8899-aabbccddeeff")),
            ([0x6F, 8], [8] + Made.le(Int32(-1)) + Made.le(UInt32(300)), .string("1899-12-31 00:00:01")), ([0x6F, 4], [4] + Made.le(UInt16(1)) + Made.le(UInt16(90)), .string("1900-01-02 01:30:00")),
            ([0x28], [3, 0, 0, 0], .string("0001-01-01")), ([0x28], [0], .null), ([0x2A, 7], [8] + noon + day, .string("2000-01-01 12:00:00")), ([0x29, 0], [3] + Made.bytes("3C 00 00"), .string("00:01:00")),
        ]
        let answer = Made.columns(all.enumerated().map { ($1.type, "c\($0)") }) + [0xD1] + all.flatMap(\.value) + Made.done()
        let whole = try Made.read(answer)
        guard whole.count == 3, case .row(let row) = whole[1] else { Issue.record("\(whole)"); return }
        for (i, one) in all.enumerated() { #expect(row[i] == one.wanted, "column \(i): \(row[i]), wanted \(one.wanted)") }
        #expect(try Made.read(answer, 1) == whole)
        for cut in 1..<answer.count {
            var tokens = TDSTokens(), found: [TDSToken] = []
            for half in [answer[..<cut], answer[cut...]] { tokens.add(ByteBuffer(bytes: half)); while let next = try tokens.next() { found.append(next.token) } }
            #expect(found == whole, "cut at \(cut)")
        }
    }

    @Test func aTimeWithItsZoneKeepsBoth() throws {
        // 2000-01-01 12:00 UTC, five and a half hours ahead.
        let row = Made.columns([([0x2B, 7], "t")]) + [0xD1, 10] + Made.bytes("00 E0 34 95 64 07 24 0B") + Made.le(Int16(330)) + Made.done()
        #expect(try Made.read(row)[1] == .row([.string("2000-01-01 17:30:00 +05:30")]))
    }

    @Test func emptyOnesAreMarkedByABit() throws {
        let columns = Made.columns((0..<9).map { (Made.int, "c\($0)") })
        #expect(try Made.read(columns + [0xD2, 0b1111_1110, 0b1] + Made.int(3) + Made.done())[1] == .row([.int(3)] + Array(repeating: .null, count: 8)))
    }

    @Test func whatTheServerSaysOnTheSideIsHeard() throws {
        #expect(try Made.read(Made.began(7) + Made.ended + Made.elsewhere("db.example.test", 11_000) + Made.sized(0xE3, [4] + Made.name("8000") + Made.name("4096")))
            == [.transaction(7), .transaction(0), .elsewhere(host: "db.example.test", port: 11_000), .packetSize(8000)])
        #expect(try Made.read(Made.error(208, "Invalid object name 'x'.") + Made.welcome + [0x79, 0, 0, 0, 0] + Made.sized(0xA9, [1, 0]) + [0xAE, 0x0A] + Made.le(UInt32(1)) + [1, 0xFF] + Made.done(0x20))
            == [.error(TDSMessage(number: 208, text: "Invalid object name 'x'.")), .welcome, .nothing, .nothing, .nothing, .done(isLast: true, isStopped: true)])
    }

    @Test func columnsWithoutAPlainFormAreNamed() throws {
        let anything = Made.columns([([0x62] + Made.le(UInt32(8009)), "extra")])
        #expect(throws: DataRefusal("extra can hold values of any type, which Noodle cannot show. Write cast(extra as nvarchar(4000)) instead.")) { try Made.read(anything) }
        let place = Made.columns([([0xF0, 0xFF, 0xFF] + Made.name("db") + Made.name("sys") + Made.name("geography") + Made.sentence("x"), "spot")])
        #expect(throws: DataRefusal("spot is a place, a tree or a type of your own, which Noodle cannot show. Write spot.ToString() instead.")) { try Made.read(place) }
    }

    /// Whatever comes, it ends in an error or in values, and nothing is set aside for a size that was only claimed.
    @Test func aWrongServerGivesAnErrorAndNeverACrash() throws {
        for wrong in [[0x00], [0xD1, 1], [0x81, 0xFF, 0x7F], Made.sized(0xE3, [20, 1, 0, 0]), Made.sized(0xAA, [1]), Made.sized(0xE3, [4] + Made.name("9")), Made.columns([([0x6C, 5, 10, 200], "a")]),
                      Made.columns([([0xE7, 0xFF, 0xFF] + Made.latin, "a")]) + [0xD1] + Made.le(UInt64(1) << 40), Made.columns([([0x23] + Made.le(UInt32.max) + Made.latin + [0], "a")]) + [0xD1, 1, 0] + Made.le(UInt64(0)) + Made.le(UInt32.max),
                      Made.columns([([0xE7, 0xFF, 0xFF] + Made.latin, "a")]) + [0xD1] + Made.le(UInt64(2)) + Made.le(UInt32(4)) + [1, 2, 3, 4, 0, 0, 0, 0]] as [[UInt8]] {
            #expect(throws: (any Error).self, "\(wrong)") { try Made.read(wrong) }
        }
        var chance = SystemRandomNumberGenerator()
        let good = Made.columns([(Made.int, "a"), (Made.text, "b"), ([0xE7, 0xFF, 0xFF] + Made.latin, "c"), ([0x2B, 7], "d"), ([0x6C, 9, 10, 2], "e")]) + [0xD1] + Made.int(1) + Made.text("two") + Made.pieces([Made.wide("three")]) + [0] + [5, 1, 1, 0, 0, 0] + Made.done()
        for _ in 0..<20_000 {
            var bad = good
            for _ in 0..<Int.random(in: 1...4, using: &chance) { bad[Int.random(in: 0..<bad.count, using: &chance)] = UInt8.random(in: 0...255, using: &chance) }
            _ = try? Made.read(bad)
        }
    }

    @Test func aLoginSaysThatItOnlyReads() throws {
        let made = Array(try TDSLogin.login(user: "sa", password: "pw", server: "host", database: "shop").readableBytesView)
        func number(_ at: Int) -> Int { Int(made[at]) | Int(made[at + 1]) << 8 }
        func text(_ place: Int) -> String { ByteBuffer(bytes: made[number(place)..<number(place) + number(place + 2) * 2]).utf16 }
        #expect(number(0) == made.count && Array(made[4..<8]) == [4, 0, 0, 0x74] && made[26] & 0x20 != 0)
        #expect(text(40) == "sa" && text(48) == "Noodle" && text(52) == "host" && text(68) == "shop" && Array(made[number(44)..<number(44) + 4]) == TDSLogin.hidden("pw"))
        #expect(throws: DataRefusal.self) { try TDSLogin.login(user: String(repeating: "a", count: 200), password: "", server: "", database: "") }
        #expect(throws: TDSProblem.nonsense) { try TDSLogin.encryption(ByteBuffer(bytes: [1, 0xFF, 0xFF, 0, 1, 0xFF])) }
        #expect(try TDSLogin.encryption(TDSLogin.hello(.required)) == .required)
    }
}
