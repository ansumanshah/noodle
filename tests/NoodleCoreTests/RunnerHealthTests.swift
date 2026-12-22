import Foundation
import Testing
@testable import NoodleRunners

private let gb = RunnerHealth.gigabyte

@Suite struct RunnerHealthTests {
    @Test func belowThresholdHolds() {
        let hold = RunnerHealth.decide(freeBytes: 6 * gb, pressure: .normal, previous: nil)
        #expect(hold == .disk(freeBytes: 6 * gb, needsBytes: 10 * gb))
        #expect(hold?.text == "Holding new jobs: 6 GB free on the Noodle volume, needs 10 GB")
    }

    @Test func boundaryTakesAtExactlyThreshold() {
        #expect(RunnerHealth.decide(freeBytes: 10 * gb, pressure: .normal, previous: nil) == nil)
        #expect(RunnerHealth.decide(freeBytes: 10 * gb - 1, pressure: .normal, previous: nil) != nil)
    }

    @Test func hysteresisOnRecovery() {
        let held = RunnerHold.disk(freeBytes: 6 * gb, needsBytes: 10 * gb)
        #expect(RunnerHealth.decide(freeBytes: 12 * gb, pressure: .normal, previous: held) != nil)
        #expect(RunnerHealth.decide(freeBytes: 15 * gb - 1, pressure: .normal, previous: held) != nil)
        #expect(RunnerHealth.decide(freeBytes: 15 * gb, pressure: .normal, previous: held) == nil)
        // Not held before: 12 GB is fine.
        #expect(RunnerHealth.decide(freeBytes: 12 * gb, pressure: .normal, previous: nil) == nil)
    }

    @Test func criticalMemoryPressureAloneHolds() {
        #expect(RunnerHealth.decide(freeBytes: 500 * gb, pressure: .critical, previous: nil) == .memory(.critical))
        #expect(RunnerHealth.decide(freeBytes: 500 * gb, pressure: .warning, previous: nil) == nil)
        #expect(RunnerHealth.decide(freeBytes: 500 * gb, pressure: .warning, previous: .memory(.critical)) == nil)
        #expect(RunnerHealth.decide(freeBytes: 500 * gb, pressure: .normal, previous: .memory(.critical)) == nil)
    }

    @Test func aHoldAloneChangesThePublishedState() {
        let state = RunnerState()
        let held = state.publishing(message: nil, running: [], runningRepos: [], awake: false, hold: "Holding new jobs: low")
        #expect(held != state && held.hold == "Holding new jobs: low")
        let recovered = held.publishing(message: nil, running: [], runningRepos: [], awake: false, hold: nil)
        #expect(recovered != held && recovered.hold == nil)
    }

    @Test func memoryHoldDoesNotRaiseTheDiskBar() {
        #expect(RunnerHealth.decide(freeBytes: 12 * gb, pressure: .normal, previous: .memory(.critical)) == nil)
    }

    @Test func diskHoldSurvivesAMemoryHold() {
        let held = RunnerHealth.decide(freeBytes: 9 * gb, pressure: .normal, previous: nil)
        let during = RunnerHealth.decide(freeBytes: 12 * gb, pressure: .critical, previous: held)
        #expect(during != nil)
        #expect(RunnerHealth.decide(freeBytes: 12 * gb, pressure: .normal, previous: during) != nil)
        #expect(RunnerHealth.decide(freeBytes: 15 * gb, pressure: .normal, previous: during) == nil)
    }

    @Test func unreadableDiskDoesNotHold() {
        #expect(RunnerHealth.decide(freeBytes: nil, pressure: .normal, previous: nil) == nil)
    }

    @Test func freeBytesWalksUpToAFolderThatExists() {
        let missing = NSTemporaryDirectory() + "noodle-missing-\(UUID().uuidString)/a/b"
        let free = RunnerHealth.freeBytes(near: missing)
        #expect((free ?? 0) > 0)
        #expect(RunnerHealth.freeBytes(near: missing) != nil)
    }

    @Test func lowLinuxDiskHoldsLinuxJobsWithItsOwnReason() {
        // 64 GB disk: the bar is an eighth, 8 GB, so 9 GB free runs and 7 GB holds. A 200 GB disk keeps the 10 GB cap.
        #expect(RunnerHealth.decideLinux(guestFreeBytes: 9 * gb, guestTotalBytes: 64 * gb, previous: nil) == nil)
        let hold = RunnerHealth.decideLinux(guestFreeBytes: 7 * gb, guestTotalBytes: 64 * gb, previous: nil)
        #expect(hold == .guestDisk(freeBytes: 7 * gb, needsBytes: 8 * gb))
        #expect(hold?.text == "Holding new Linux jobs: 7 GB free on the Linux disk, needs 8 GB")
        #expect(RunnerHealth.decideLinux(guestFreeBytes: 9 * gb, guestTotalBytes: 200 * gb, previous: nil)
                == .guestDisk(freeBytes: 9 * gb, needsBytes: 10 * gb))
    }

    @Test func limitsScaleDownForASmallLinuxDisk() {
        #expect(RunnerHealth.decideLinux(guestFreeBytes: 5 * gb, guestTotalBytes: 16 * gb, previous: nil) == nil)
        let hold = RunnerHealth.decideLinux(guestFreeBytes: 1 * gb, guestTotalBytes: 16 * gb, previous: nil)
        #expect(hold == .guestDisk(freeBytes: 1 * gb, needsBytes: 2 * gb))
        #expect(hold?.text == "Holding new Linux jobs: 1 GB free on the Linux disk, needs 2 GB")
        // Resume at 3/16 of 16 GB = 3 GB.
        let held = RunnerHold.guestDisk(freeBytes: 1 * gb, needsBytes: 2 * gb)
        #expect(RunnerHealth.decideLinux(guestFreeBytes: 2 * gb, guestTotalBytes: 16 * gb, previous: held) != nil)
        #expect(RunnerHealth.decideLinux(guestFreeBytes: 3 * gb, guestTotalBytes: 16 * gb, previous: held) == nil)
    }

    @Test func linuxDiskRecoversOnlyAtTheResumeMargin() {
        let held = RunnerHold.guestDisk(freeBytes: 6 * gb, needsBytes: 8 * gb)
        // 64 GB disk resumes at 3/16, 12 GB.
        #expect(RunnerHealth.decideLinux(guestFreeBytes: 11 * gb, guestTotalBytes: 64 * gb, previous: held) != nil)
        #expect(RunnerHealth.decideLinux(guestFreeBytes: 12 * gb, guestTotalBytes: 64 * gb, previous: held) == nil)
        #expect(RunnerHealth.decideLinux(guestFreeBytes: 14 * gb, guestTotalBytes: 200 * gb, previous: held) != nil)
        #expect(RunnerHealth.decideLinux(guestFreeBytes: 15 * gb, guestTotalBytes: 200 * gb, previous: held) == nil)
    }

    @Test func unknownLinuxDiskNeverHolds() {
        #expect(RunnerHealth.decideLinux(guestFreeBytes: nil, guestTotalBytes: 64 * gb, previous: nil) == nil)
        #expect(RunnerHealth.decideLinux(guestFreeBytes: 1, guestTotalBytes: nil, previous: nil) == nil)
        #expect(RunnerHealth.decideLinux(guestFreeBytes: 1, guestTotalBytes: 0, previous: nil) == nil)
        #expect(RunnerHealth.decideLinux(guestFreeBytes: nil, guestTotalBytes: nil, previous: .guestDisk(freeBytes: 1, needsBytes: 10 * gb)) == nil)
    }

    @Test func statusTextReadsSensiblyUnderAGigabyte() {
        #expect(RunnerHealth.gigabytes(1_500_000_000) == "1.5 GB")
        #expect(RunnerHealth.gigabytes(300_000_000) == "0.3 GB")
        #expect(RunnerHealth.gigabytes(0) == "0 GB")
        #expect(RunnerHold.guestDisk(freeBytes: 500_000_000, needsBytes: 1_500_000_000).text
                == "Holding new Linux jobs: 0.5 GB free on the Linux disk, needs 1.5 GB")
    }

    @Test func aLinuxHoldLeavesMacOSJobsAlone() {
        let linux = RunnerHold.guestDisk(freeBytes: 1, needsBytes: 2)
        #expect(linux.blocks(.linux) && !linux.blocks(.macos))
        let mac = RunnerHold.disk(freeBytes: 1, needsBytes: 2)
        #expect(mac.blocks(.linux) && mac.blocks(.macos))
        #expect(RunnerHold.memory(.critical).blocks(.macos))
    }

    @Test func macDiskHoldStaysAboutTheMacAndIgnoresTheLinuxDisk() {
        // A low Mac disk is the Mac hold whatever the Linux disk says; a low Linux disk alone never makes the Mac hold.
        #expect(RunnerHealth.decide(freeBytes: 6 * gb, pressure: .normal, previous: nil) == .disk(freeBytes: 6 * gb, needsBytes: 10 * gb))
        #expect(RunnerHealth.decide(freeBytes: 500 * gb, pressure: .normal, previous: nil) == nil)
    }

    @Test func linuxDiskHoldIsItsOwnDoctorFinding() {
        var p = RunnerDoctorProbes()
        p.helperRunning = true
        p.hold = RunnerHold.guestDisk(freeBytes: 2 * gb, needsBytes: 10 * gb).text
        p.freeDiskBytes = 100 * gb
        let findings = RunnerDoctor.findings(p)
        #expect(findings.first { $0.id == "linux-disk" }?.level == .problem)
        #expect(findings.first { $0.id == "disk" }?.level == .ok)
    }
}
