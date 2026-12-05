@testable import NoodleCLI
import Testing

@Suite struct DoctorStaleCopyTests {
    @Test func flagsAnOlderCopyAheadOnPath() {
        let stale = doctorStaleFirstCopy([("/Users/a/.local/bin/noodle", "26.11.8"), ("/opt/homebrew/bin/noodle", "26.12.1")],
                                         running: "26.12.1")
        #expect(stale?.path == "/Users/a/.local/bin/noodle")
        #expect(stale?.newest == "26.12.1")
    }

    @Test func flagsACopyOlderThanTheRunningApp() {
        #expect(doctorStaleFirstCopy([("/opt/homebrew/bin/noodle", "26.12.2")], running: "26.12.10")?.newest == "26.12.10")
    }

    @Test func leavesCurrentCopiesAlone() {
        #expect(doctorStaleFirstCopy([("/a/noodle", "26.12.2"), ("/b/noodle", "26.11.9")], running: "26.12.2") == nil)
        #expect(doctorStaleFirstCopy([], running: "26.12.2") == nil)
    }
}
