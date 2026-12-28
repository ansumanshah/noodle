import Foundation
import Testing
@testable import NoodleCLI

@Suite struct MuxStreamTests {
    private func decode(_ pieces: [Data]) -> [UInt8: String] {
        var decoder = MuxDecoder(), seen: [UInt8: String] = [:]
        for piece in pieces { decoder.feed(piece) { seen[$0, default: ""] += String(decoding: $1, as: UTF8.self) } }
        return seen
    }

    @Test func framesSplitAtEveryByteDecodeTheSame() {
        let stream = FakeDockerEngine.frame(1, "hello ") + FakeDockerEngine.frame(2, "warn") + FakeDockerEngine.frame(1, "")
            + FakeDockerEngine.frame(1, String(repeating: "x", count: 300))
        let whole: [UInt8: String] = [1: "hello " + String(repeating: "x", count: 300), 2: "warn"]
        #expect(decode([stream]) == whole)
        for cut in 0...stream.count {
            #expect(decode([Data(stream.prefix(cut)), Data(stream.suffix(from: cut))]) == whole, "cut at \(cut)")
        }
        #expect(decode(stream.map { Data([$0]) }) == whole)
    }

    @Test func theTailIsKeptAndTheCutIsSaid() {
        var short = TailBuffer(limit: 8)
        short.append(Data("abc".utf8))
        #expect(short.text == "abc")
        var long = TailBuffer(limit: 8)
        for index in 0..<10 { long.append(Data("line\(index)\n".utf8)) }
        #expect(long.text.hasPrefix("[Cut: ") && long.text.hasSuffix("\n8\nline9\n"))
        var accented = TailBuffer(limit: 1025)
        accented.append(Data(String(repeating: "é", count: 4_000).utf8))
        var binary = TailBuffer()
        binary.append(Data(repeating: 0xFF, count: 70_000))
        #expect(binary.text.utf8.count < 65_536 + 100 && binary.text.hasPrefix("[Cut: "))
        var small = TailBuffer()
        small.append(Data(repeating: 0xFF, count: 40_000))
        #expect(small.text.utf8.count < 65_536 + 100 && small.text.hasPrefix("[Cut: "))
        #expect(!accented.text.contains("\u{FFFD}") && accented.text.hasSuffix("é"))
    }
}
