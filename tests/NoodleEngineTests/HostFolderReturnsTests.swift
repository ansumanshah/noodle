import Foundation
import NoodleCore
import os
import Testing
@testable import NoodleEngine

@Suite struct HostFolderReturnsTests {
    @Test func onlyFoldersWithAMountInsideAreWatched() {
        let mounts = [GuestMount(kind: "bind", source: "/src", target: "/app"), GuestMount(kind: "bind", source: "/other", target: "/app2"),
                      GuestMount(kind: "volume", source: "deps", target: "/app/node_modules")]
        #expect(HostFolderReturns.foldersWithMountsInside(mounts) == ["/src"])
        #expect(HostFolderReturns.foldersWithMountsInside(Array(mounts.dropLast())).isEmpty)
    }

    @Test func aFolderBackAtItsPathIsReportedAndAnotherOneThereIsNot() async throws {
        let fm = FileManager.default, root = testFolder.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let project = root.appendingPathComponent("project"), src = project.appendingPathComponent("src"), away = root.appendingPathComponent("away")
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
        let reported = OSAllocatedUnfairLock(initialState: 0)
        let returns = HostFolderReturns { _ in reported.withLock { $0 += 1 } }
        returns.add(containerID: "c", mounts: [GuestMount(kind: "bind", source: src.path, target: "/m"), GuestMount(kind: "tmpfs", target: "/m/t")])
        try await Task.sleep(for: .milliseconds(500))
        try fm.moveItem(at: project, to: away)
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
        try await Task.sleep(for: .milliseconds(800))
        #expect(reported.withLock { $0 } == 0)
        try fm.removeItem(at: project)
        try fm.moveItem(at: away, to: project)
        for _ in 0..<50 where reported.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(100)) }
        #expect(reported.withLock { $0 } > 0)
        returns.remove(containerID: "c")
    }
}
