import Foundation
import Testing
import NoodleCore
@testable import NoodleEngine

@Suite struct HostFileEventsTests {
    @Test func aBigBatchCollapsesToFolders() {
        let few = HostFileEvents.batch(files: ["k/a/x"], folders: ["k/a"])
        #expect(few == ["k/a/x", "k/a"])
        let many = Set((0...HostFileEvents.fileLimit).map { "k/b/f\($0)" })
        #expect(HostFileEvents.batch(files: many, folders: ["k/a"]) == ["k/a", "k/b"])
    }

    @Test func changesArrivingDuringAPokeLeaveAsOneBatch() async {
        let (batches, sent) = AsyncStream.makeStream(of: [String].self)
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let events = HostFileEvents { paths in
            sent.yield(paths)
            var waiting = gate.makeAsyncIterator()
            _ = await waiting.next()
        }
        var received = batches.makeAsyncIterator()
        events.forward(files: ["a"])
        #expect(await received.next() == ["a"])
        events.forward(files: ["b"])
        events.forward(files: ["c"], folders: ["d"])
        open.yield()
        #expect(await received.next() == ["b", "c", "d"])
        open.yield()
    }

    @Test func aReplayPointIsNeverMoreThanTheMarginBehind() {
        let current = FSEventsGetCurrentEventId()
        #expect(HostFileEvents.behind(0) >= current - 100_000)
        #expect(HostFileEvents.behind(current) >= current)
    }

    // A temp folder bound twice with a Mac-side change in between: the second add replays it through the sink.
    private func bind(_ dir: String, readOnly: Bool = false) -> ([GuestMount], [GuestMount]) {
        ([GuestMount(kind: "bind", source: dir, target: "/m", readOnly: readOnly)],
         [GuestMount(kind: "bind", source: "/mnt/host/k0123456789abcdef01234567\(readOnly ? "r" : "w")", target: "/m", readOnly: readOnly)])
    }

    // macOS may report the folder's own creation after `add`, as a poke of the folder: assert on "/f", never on "no poke".
    private func tempDir() throws -> String {
        let dir = NSTemporaryDirectory() + "hfe-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func aSinkThatNeverReturnsDoesNotHoldAStartBeyondTheCap() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(atPath: dir) }
        let (batches, sent) = AsyncStream.makeStream(of: [String].self)
        let events = HostFileEvents(cap: .milliseconds(400)) { paths in
            sent.yield(paths)
            if paths.contains(where: { $0.hasSuffix("/f") }) { try? await Task.sleep(for: .seconds(60)) }
        }
        let (m, g) = bind(dir)
        await events.add(containerID: "a", mounts: m, mapped: g)
        events.remove(containerID: "a")
        try "x".write(toFile: dir + "/f", atomically: false, encoding: .utf8)
        let start = ContinuousClock.now
        await events.add(containerID: "b", mounts: m, mapped: g)
        #expect(ContinuousClock.now - start < .seconds(3))
        var received = batches.makeAsyncIterator()
        while let batch = await received.next(), !batch.contains(where: { $0.hasSuffix("/f") }) {}
        events.removeAll()
    }

    @Test func aStartAfterTheWindowDoesNotReplay() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(atPath: dir) }
        let poked = Poked()
        let events = HostFileEvents(window: .milliseconds(100)) { poked.add($0) }
        let (m, g) = bind(dir)
        await events.add(containerID: "a", mounts: m, mapped: g)
        events.remove(containerID: "a")
        try "x".write(toFile: dir + "/f", atomically: false, encoding: .utf8)
        try await Task.sleep(for: .milliseconds(300))
        await events.add(containerID: "b", mounts: m, mapped: g)
        try await Task.sleep(for: .milliseconds(300))
        #expect(!poked.all.contains { $0.hasSuffix("/f") })
        events.removeAll()
    }

    @Test func aStartWaitsForThePokeOfWhatItReplayed() async throws {
        let dir = try tempDir(); defer { try? FileManager.default.removeItem(atPath: dir) }
        let poked = Poked()
        let events = HostFileEvents { paths in try? await Task.sleep(for: .milliseconds(150)); poked.add(paths) }
        let (m, g) = bind(dir)
        await events.add(containerID: "a", mounts: m, mapped: g)
        events.remove(containerID: "a")
        try "x".write(toFile: dir + "/f", atomically: false, encoding: .utf8)
        try await Task.sleep(for: .milliseconds(200))   // a busy Mac journals the write late; a replay only sees what is journaled
        await events.add(containerID: "b", mounts: m, mapped: g)
        #expect(poked.all.contains { $0.hasSuffix("/f") })   // add returned only after the sink did
        events.removeAll()
    }
}

private final class Poked: @unchecked Sendable {
    private let lock = NSLock(); private var paths: [String] = []
    func add(_ p: [String]) { lock.lock(); paths += p; lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return paths }
}
