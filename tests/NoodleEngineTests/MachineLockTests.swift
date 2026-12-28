import Foundation
import Testing
@testable import NoodleCLI

/// Who holds a machine's lock: its helper while it runs, or a command that needs it off.
@Suite struct MachineLockTests {
    private func folder() throws -> URL {
        let url = try scratchDir("lock")
        return url
    }

    /// `machine stop` signals the pid in the lock file, so a pid left there must not show while a command holds the lock.
    @Test func aCommandHoldingTheLockIsNotAHelper() throws {
        let machine = try folder()
        defer { try? FileManager.default.removeItem(at: machine) }
        let lock = machine.appendingPathComponent("lock")
        try Data("4242\n".utf8).write(to: lock)
        #expect(machineOwner(machine) == nil)
        try holdingMachineOff(machine) {
            #expect(machineOwner(machine) == .command)
            #expect(helperPID(machine) == nil)
            #expect(throws: CLIError.self) { try holdingMachineOff(machine, seconds: 0.2) {} }
        }
        #expect(machineOwner(machine) == nil)
        try Data("4242\n".utf8).write(to: lock)
        let helper = open(lock.path, O_RDWR)
        defer { close(helper) }
        #expect(flock(helper, LOCK_EX | LOCK_NB) == 0)
        #expect(helperPID(machine) == 4242)
        #expect(throws: CLIError.self) { try holdingMachineOff(machine, seconds: 0.2) {} }
        #expect(try String(contentsOf: lock, encoding: .utf8) == "4242\n")
    }

    /// A program that is being started holds copies of every open file for some milliseconds.
    @Test func theLockIsFreeAfterACommandAlsoWhileAnotherProgramHoldsACopy() throws {
        let machine = try folder()
        defer { try? FileManager.default.removeItem(at: machine) }
        let lock = machine.appendingPathComponent("lock").path
        var copy: Int32 = -1
        defer { close(copy) }
        try holdingMachineOff(machine) {
            var wanted = stat()
            #expect(stat(lock, &wanted) == 0)
            for fd in 3..<Int32(getdtablesize()) where copy < 0 {
                var info = stat()
                if fstat(fd, &info) == 0, info.st_ino == wanted.st_ino, info.st_dev == wanted.st_dev { copy = dup(fd) }
            }
        }
        #expect(copy >= 0)
        #expect(machineOwner(machine) == nil)
    }
}
