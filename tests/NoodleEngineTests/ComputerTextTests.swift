import CoreGraphics
import Foundation
import Testing
@testable import NoodleComputer

/// The guest helper's pure parts: key names, tree lines and request parsing.
@Suite struct ComputerTextTests {
    @Test func keysParseWithModifiers() {
        #expect(ComputerText.key("return") == .init(code: 36, flags: []))
        #expect(ComputerText.key("cmd+shift+T") == .init(code: 17, flags: [.maskCommand, .maskShift]))
        #expect(ComputerText.key("ctrl+alt+f5") == .init(code: 96, flags: [.maskControl, .maskAlternate]))
        #expect(ComputerText.key("cmd+,")?.code == 43)
        #expect(ComputerText.key("hyper+a") == nil)
        #expect(ComputerText.key("cmd+") == nil)
        #expect(ComputerText.key("nosuchkey") == nil)
    }

    @Test func treeLinesAreCompact() {
        let frame = CGRect(x: 10.6, y: 20, width: 80, height: 22)
        #expect(ComputerText.line(ref: 3, depth: 1, role: "AXButton", title: "Open", value: nil, frame: frame) == #"  [3] button "Open" 10,20 80x22"#)
        #expect(ComputerText.line(ref: 4, depth: 0, role: "AXTextField", title: nil, value: "say \"hi\"\nthere", frame: .zero)
            == #"[4] textfield = "say 'hi' there""#)
        #expect(ComputerText.line(ref: 5, depth: 0, role: "AXStaticText", title: "Same", value: "Same", frame: nil) == #"[5] statictext "Same""#)
        let long = ComputerText.clean(String(repeating: "a", count: 300))
        #expect(long?.count == 120 && long?.hasSuffix("…") == true)
    }

    @Test func onlyUnnamedContainersAreFolded() {
        #expect(ComputerText.isPlainContainer(role: "AXGroup", title: nil, value: nil))
        #expect(ComputerText.isPlainContainer(role: "AXScrollArea", title: "  ", value: nil))
        #expect(!ComputerText.isPlainContainer(role: "AXGroup", title: "Sidebar", value: nil))
        #expect(!ComputerText.isPlainContainer(role: "AXButton", title: nil, value: nil))
    }

    @Test func requestsNameATarget() throws {
        func request(_ json: String) throws -> ComputerText.Request { try ComputerText.Request(line: Data(json.utf8)) }
        #expect(try request(#"{"op":"click","ref":12}"#).target() == .ref(12))
        #expect(try request(#"{"op":"click","ref":"[7]"}"#).target() == .ref(7))
        #expect(try request(#"{"op":"click","x":10.5,"y":4}"#).target() == .point(CGPoint(x: 10.5, y: 4)))
        #expect(throws: ComputerError.self) { try request(#"{"op":"click","x":1}"#).target() }
        #expect(throws: ComputerError.self) { try request(#"{"no":"op"}"#) }
        #expect(throws: ComputerError.self) { try request("not json") }
        let huge = Data(#"{"op":"type","text":""#.utf8) + Data(repeating: 0x61, count: ComputerText.maximumRequestBytes) + Data(#""}"#.utf8)
        #expect(throws: ComputerError.self) { try ComputerText.Request(line: huge) }
    }
}
