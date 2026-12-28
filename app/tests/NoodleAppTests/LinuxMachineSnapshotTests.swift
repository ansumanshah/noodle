import Foundation
import Synchronization
import Testing
@testable import NoodleApp

/// The app only asks the command line, so these check what it asks, when it refuses to ask, and what it says afterwards.
@MainActor @Suite struct LinuxMachineSnapshotTests {
    private let machine = LinuxMachine(name: "dev", state: "running", distro: "alpine", image: "alpine:3.22",
                                       cpus: 1, memoryMiB: 512, diskGiB: 5)

    /// Answers like the command line and keeps what it was asked.
    private final class Fake: Sendable {
        let asked = Mutex<[[String]]>([])
        let snapshots = Mutex<[(String, String)]>([])
        let answer = Mutex<CLI.Result>(CLI.Result(code: 0, output: "Saved"))
        let listing = Mutex<CLI.Result?>(nil)

        func run(_ args: [String]) -> CLI.Result {
            switch args[1] {
            case "list":
                return CLI.Result(code: 0, output: """
                [{"name":"dev","state":"running","distro":"alpine","image":"alpine:3.22","cpus":1,"memoryMiB":512,"diskGiB":5}]
                """)
            case "status": return CLI.Result(code: 0, output: "name: dev")
            case "snapshots":
                let rows = snapshots.withLock { $0.map { #"{"name":"\#($0.0)","date":"\#($0.1)","ownBytes":4096}"# } }
                return listing.withLock { $0 }
                    ?? CLI.Result(code: 0, output: #"{"schemaVersion":1,"machine":"dev","snapshots":["# + rows.joined(separator: ",") + "]}")
            default:
                asked.withLock { $0.append(args) }
                return answer.withLock { $0 }
            }
        }
    }

    private func store(_ fake: Fake) -> LinuxMachinesStore { LinuxMachinesStore { args, _ in fake.run(args) } }

    @Test func theListIsReadFromTheCommandLine() async throws {
        let fake = Fake()
        fake.snapshots.withLock { $0 = [("clean", "2026-12-25T10:00:00Z")] }
        let store = store(fake)
        await store.loadSnapshots(of: machine)
        let one = try #require(store.snapshots["dev"]?.first)
        #expect(one.name == "clean" && one.ownBytes == 4096)
        #expect(store.snapshotsProblem["dev"] == nil)
    }

    @Test func aListThatCannotBeReadIsNotShownAsEmpty() async {
        let fake = Fake()
        fake.listing.withLock { $0 = CLI.Result(code: 1, output: "noodle: the disk is gone\n") }
        let store = store(fake)
        await store.loadSnapshots(of: machine)
        #expect(store.snapshots["dev"] == nil)
        #expect(store.snapshotsProblem["dev"] == "The disk is gone.")
        fake.listing.withLock { $0 = nil }
        await store.loadSnapshots(of: machine)
        #expect(store.snapshots["dev"] == [] && store.snapshotsProblem["dev"] == nil)
    }

    @Test func eachActionAsksForExactlyThatWithoutATerminalQuestion() async throws {
        let fake = Fake()
        fake.snapshots.withLock { $0 = [("clean", "2026-12-25T10:00:00Z")] }
        let store = store(fake)
        await store.loadSnapshots(of: machine)
        #expect(await store.takeSnapshot("before-upgrade", of: machine))
        let clean = try #require(store.snapshots["dev"]?.first)
        #expect(await store.restore(clean, of: machine, losing: nil))
        #expect(await store.duplicate(machine, as: "dev-2", from: nil))
        #expect(await store.duplicate(machine, as: "dev-3", from: clean))
        #expect(await store.deleteSnapshot(clean, of: machine))
        #expect(fake.asked.withLock { $0 } == [
            ["machine", "snapshot", "dev", "before-upgrade", "--yes"],
            ["machine", "restore", "dev", "clean", "--yes"],
            ["machine", "clone", "dev", "dev-2", "--yes"],
            ["machine", "clone", "dev", "dev-3", "--snapshot", "clean", "--yes"],
            ["machine", "snapshot", "dev", "--delete", "clean", "--yes"],
        ])
        #expect(store.pending.isEmpty && !store.busy && store.error == nil)
    }

    /// Somebody restored in Terminal after the question was shown: the disk that would be lost is not the one it named.
    @Test func aRestoreStopsWhenItWouldLoseAnotherDiskThanTheQuestionNamed() async throws {
        let fake = Fake()
        fake.snapshots.withLock { $0 = [("clean", "2026-12-25T10:00:00Z"), ("before-restore", "2026-12-25T11:00:00Z")] }
        let store = store(fake)
        await store.loadSnapshots(of: machine)
        let clean = try #require(store.snapshots["dev"]?.first)
        let named = try #require(store.keptDiskLost(restoring: "clean", of: machine))
        #expect(store.keptDiskLost(restoring: "before-restore", of: machine) == nil)
        fake.snapshots.withLock { $0[1].1 = "2026-12-25T12:00:00Z" }
        #expect(await store.restore(clean, of: machine, losing: named) == false)
        #expect(fake.asked.withLock { $0 }.isEmpty)
        #expect(store.error?.contains("Nothing was changed") == true)
        let now = store.keptDiskLost(restoring: "clean", of: machine)
        #expect(await store.restore(clean, of: machine, losing: now))
    }

    /// The same name can be another disk by now, and deleting that one would lose what a restore in Terminal just kept.
    @Test func aSnapshotReplacedSinceTheQuestionIsNotTouched() async throws {
        let fake = Fake()
        fake.snapshots.withLock { $0 = [("before-restore", "2026-12-25T11:00:00Z")] }
        let store = store(fake)
        await store.loadSnapshots(of: machine)
        let shown = try #require(store.snapshots["dev"]?.first)
        fake.snapshots.withLock { $0[0].1 = "2026-12-25T12:00:00Z" }
        #expect(await store.deleteSnapshot(shown, of: machine) == false)
        #expect(await store.restore(shown, of: machine, losing: nil) == false)
        #expect(await store.duplicate(machine, as: "dev-2", from: shown) == false)
        #expect(fake.asked.withLock { $0 }.isEmpty)
        #expect(store.error?.contains("Nothing was changed") == true && !store.busy)
        fake.listing.withLock { $0 = CLI.Result(code: 1, output: "noodle: the disk is gone\n") }
        #expect(await store.deleteSnapshot(shown, of: machine) == false)
        #expect(store.error == "Nothing was changed: The disk is gone.")
    }

    @Test func leavingThePageDoesNotStopACommand() async throws {
        let fake = Fake()
        let store = LinuxMachinesStore { args, _ in
            Task.isCancelled ? CLI.Result(code: 130, output: "cancelled") : fake.run(args)
        }
        let page = Task { await store.takeSnapshot("one", of: machine) }
        page.cancel()
        #expect(await page.value)
        #expect(fake.asked.withLock { $0 } == [["machine", "snapshot", "dev", "one", "--yes"]])
    }

    @Test func theRestoreQuestionNamesWhatGoesAndWhatHappens() {
        let kept = Date(timeIntervalSince1970: 1_798_000_000)
        let date = kept.formatted(date: .abbreviated, time: .shortened)
        #expect(LinuxMachineSnapshotsCard.restoreMessage(running: true, losing: kept).contains(date))
        let quiet = LinuxMachineSnapshotsCard.restoreMessage(running: false, losing: nil)
        #expect(!quiet.contains("is deleted") && !quiet.contains("starts again"))
        #expect(LinuxMachineSnapshotsCard.restoreMessage(running: true, losing: nil).contains("starts again"))
    }

    @Test func aFailureSaysTheReasonWithoutTheProgressLines() async {
        let fake = Fake()
        fake.answer.withLock { $0 = CLI.Result(code: 1, output: "Stopping dev\nnoodle: dev did not shut down cleanly, so its disk was left alone. Try again.\nStarting dev\n") }
        let store = store(fake)
        #expect(await store.takeSnapshot("one", of: machine) == false)
        #expect(store.error == "dev did not shut down cleanly, so its disk was left alone. Try again.")
        fake.answer.withLock { $0 = CLI.Result(code: 1, output: "noodle: snapshots and clones need an APFS disk, and this machine is on exfat") }
        #expect(await store.duplicate(machine, as: "dev-2", from: nil) == false)
        #expect(store.error == "Snapshots and clones need an APFS disk, and this machine is on exfat.")
        fake.answer.withLock { $0 = CLI.Result(code: 1, output: "Stopping dev\nnoodle: machine dev did not start\nSaved one of dev\n") }
        #expect(await store.takeSnapshot("one", of: machine) == false)
        #expect(store.error == "Saved one of dev. Machine dev did not start.")
        fake.answer.withLock { $0 = CLI.Result(code: 124, output: "Command timed out. the cluster may still be changing.") }
        #expect(await store.takeSnapshot("one", of: machine) == false)
        #expect(store.error?.contains("cluster") == false && store.error?.contains("dev") == true)
    }

    @Test func suggestedNamesAreFreeAndValid() {
        #expect(LinuxMachineName.snapshot(after: []) == "snapshot-1")
        #expect(LinuxMachineName.snapshot(after: ["snapshot-1", "clean", "snapshot-3"]) == "snapshot-2")
        #expect(LinuxMachineName.copy(of: "dev", taken: ["dev", "dev-2"]) == "dev-3")
        let long = String(repeating: "a", count: 31)
        let copy = LinuxMachineName.copy(of: long, taken: [long])
        #expect(LinuxMachineName.isValid(copy) && copy.hasSuffix("-2"))
        #expect(!LinuxMachineName.isValid("Dev") && !LinuxMachineName.isValid("-a") && !LinuxMachineName.isValid(""))
    }

    @Test func theNameFieldSaysWhatIsWrong() {
        let request = LinuxMachineRequest.snapshot(machine)
        #expect(request.problem("clean", taken: ["clean"]) != nil)
        #expect(request.problem("before-restore", taken: []) != nil)
        #expect(request.problem("Clean One", taken: []) != nil)
        #expect(request.problem("clean", taken: []) == nil)
        #expect(LinuxMachineRequest.duplicate(machine, snapshot: nil).problem("before-restore", taken: []) == nil)
    }
}
