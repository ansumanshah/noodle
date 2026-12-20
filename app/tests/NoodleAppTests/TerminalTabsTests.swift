import Foundation
import Testing
@testable import NoodleApp

@MainActor @Suite struct TerminalTabsTests {
    private func workspace(tabs: Int) -> TerminalWorkspace {
        let w = TerminalWorkspace(socketPath: "/tmp/noodle-test.sock", docker: URL(fileURLWithPath: "/usr/bin/true"), demo: true)
        for _ in 0..<tabs { w.open() }
        return w
    }

    @Test func openSelectsNewTab() {
        let w = workspace(tabs: 2)
        #expect(w.isOpen && w.tabs.count == 2 && w.selectedTab == w.tabs[1].id)
        w.closePanel()
    }

    @Test func closingSelectedTabSelectsLastAndLastCloseClosesPanel() {
        let w = workspace(tabs: 2)
        let first = w.tabs[0].id, second = w.tabs[1].id
        w.closeTab(second)
        #expect(w.selectedTab == first && w.isOpen)
        w.closeTab(first)
        #expect(w.tabs.isEmpty && !w.isOpen && w.selectedTab == nil)
    }

    @Test func reorderKeepsSelectionAndClamps() {
        let w = workspace(tabs: 3)
        let ids = w.tabs.map(\.id)
        w.moveTab(ids[0], to: 99)
        #expect(w.tabs.map(\.id) == [ids[1], ids[2], ids[0]] && w.selectedTab == ids[2])
        w.moveTab(ids[0], to: -5)
        #expect(w.tabs.map(\.id) == ids)
        w.closePanel()
    }

    @Test func cyclingWraps() {
        let w = workspace(tabs: 3)
        let ids = w.tabs.map(\.id)
        w.selectNext()
        #expect(w.selectedTab == ids[0])
        w.selectNext(by: -1)
        #expect(w.selectedTab == ids[2])
        w.closePanel()
    }
}

/// A docker lookup that waits for the test to release it, standing in for a slow `docker --version`.
private final class SlowLookup: @unchecked Sendable {
    private let gate = DispatchSemaphore(value: 0)
    func release() { gate.signal() }
    func find() -> URL { gate.wait(); return URL(fileURLWithPath: "/usr/bin/true") }
}

@MainActor @Suite struct TerminalSlowLookupTests {
    private func settle(_ done: () -> Bool) async {
        for _ in 0..<500 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func tabAppearsBeforeTheLookupReturnsAndSplitsWork() async {
        let slow = SlowLookup()
        let w = TerminalWorkspace(socketPath: "/tmp/n.sock", docker: slow.find(), demo: false)
        w.open()
        w.open()
        let ids = w.tabs.map(\.id)
        #expect(w.isOpen && ids.count == 2 && w.selectedTab == ids[1] && w.tabs.allSatisfy { $0.launch == nil })
        w.tabs[0].split(.horizontal, demo: false)
        #expect(w.tabs[0].layout.panes.count == 2)
        slow.release(); slow.release()
        await settle { w.tabs.allSatisfy { $0.launch != nil } }
        #expect(w.tabs.map(\.id) == ids && w.selectedTab == ids[1])
        #expect(w.tabs[0].sessions.values.allSatisfy { $0.launch != nil })
        let tokens = Set(w.tabs[0].sessions.values.map(\.launch?.executable))
        #expect(tokens.count == 1)
        w.closePanel()
    }

    @Test func closingBeforeTheLookupReturnsStartsNothing() async {
        let slow = SlowLookup()
        let w = TerminalWorkspace(socketPath: "/tmp/n.sock", docker: slow.find(), demo: false)
        w.open()
        let tab = w.tabs[0]
        let session = tab.sessions.values.first!
        w.closeTab(tab.id)
        slow.release()
        try? await Task.sleep(for: .milliseconds(300))
        #expect(tab.launch == nil && session.launch == nil && session.terminal == nil && w.tabs.isEmpty)

        let slow2 = SlowLookup()
        let w2 = TerminalWorkspace(socketPath: "/tmp/n.sock", docker: slow2.find(), demo: false)
        w2.toggle()
        let tab2 = w2.tabs[0]
        w2.toggle()
        slow2.release()
        try? await Task.sleep(for: .milliseconds(300))
        #expect(tab2.launch == nil && w2.tabs.isEmpty && !w2.isOpen)
    }
}
