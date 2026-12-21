import Foundation
import Testing
@testable import NoodleApp

@MainActor @Suite struct QuickAskTests {
    @Test func askNoodleTrimsAndRejectsEmptyPrompts() throws {
        #expect(try AskNoodle.cleaned("  hi there \n") == "hi there")
        #expect(throws: AskNoodleError.self) { try AskNoodle.cleaned(" \n") }
    }

    @Test func relaunchDropsFocusFlagButKeepsOthers() {
        let args = Relaunch.arguments(from: ["Noodle", QuickAsk.focusArgument, "--demo"], menuBarOnly: true)
        #expect(args == ["--demo", "--menubar-only"])
    }
}
