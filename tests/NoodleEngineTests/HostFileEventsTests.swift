import Testing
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
}
