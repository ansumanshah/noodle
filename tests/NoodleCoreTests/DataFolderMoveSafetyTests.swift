import Foundation
import Testing
@testable import NoodleCore

/// The lock, the late in-use check, the LaunchAgent rewrite, the location file and the start-failed undo.
@Suite struct DataFolderMoveSafetyTests {
    @Test func aRunningDaemonHoldingTheLockStopsTheMove() throws {
        let f = try MoveFixture(); defer { f.cleanup() }
        let daemon = try #require(DataFolderCopy.lock(f.source))
        #expect(throws: DataFolderMove.Failure.inUse([])) { try f.move().run() }
        DataFolderCopy.unlock(daemon)
        #expect(f.engine.calls == ["stop", "start"])
        #expect(!FileManager.default.fileExists(atPath: f.target.path))
        f.expectOriginalKept()
    }

    @Test func somethingOpeningTheFolderDuringTheCopyKeepsTheOriginal() throws {
        let f = try MoveFixture(); defer { f.cleanup() }
        f.engine.users = [[], [5150]]
        #expect(throws: DataFolderMove.Failure.changedDuringCopy([5150])) { try f.move().run() }
        #expect(f.engine.calls == ["stop", "start"])
        #expect(!FileManager.default.fileExists(atPath: f.target.path))
        f.expectOriginalKept()
    }

    @Test func agentRewriteFailureUndoesTheMove() throws {
        let f = try MoveFixture(); defer { f.cleanup() }
        f.engine.failRepoint = true
        #expect(throws: DataFolderMove.Failure.switchFailed("plist locked")) { try f.move().run() }
        #expect(f.engine.calls == ["stop", "repoint home->moved", "repoint moved->home", "start"])
        #expect(DataLocation.read(f.location)?.path == f.source.path)
        #expect(!FileManager.default.fileExists(atPath: f.target.path))
        f.expectOriginalKept()
    }

    @Test func agentPlistPathsFollowTheFolder() throws {
        let f = try MoveFixture(); defer { f.cleanup() }
        let plist = f.base.appendingPathComponent("agent.plist")
        let original: [String: Any] = ["ProgramArguments": ["/Applications/Noodle.app/Contents/MacOS/noodled"],
                                       "StandardErrorPath": f.source.appendingPathComponent("noodled.log").path,
                                       "EnvironmentVariables": ["NOODLE_HOME": f.source.path, "PATH": "/usr/bin"]]
        try PropertyListSerialization.data(fromPropertyList: original, format: .xml, options: 0).write(to: plist)
        #expect(try DataLocation.repointAgent(plist, from: f.source, to: f.target))
        let read = try #require(NSDictionary(contentsOf: plist) as? [String: Any])
        #expect(read["StandardErrorPath"] as? String == f.target.appendingPathComponent("noodled.log").path)
        #expect((read["EnvironmentVariables"] as? [String: String])?["NOODLE_HOME"] == f.target.path)
        #expect((read["ProgramArguments"] as? [String])?.first == "/Applications/Noodle.app/Contents/MacOS/noodled")
        #expect(try !DataLocation.repointAgent(f.base.appendingPathComponent("missing.plist"), from: f.source, to: f.target))
    }

    @Test func unusableLocationFileRefusesToStartInsteadOfFallingBack() throws {
        let f = try MoveFixture(); defer { f.cleanup() }
        try Data("not a path".utf8).write(to: f.location)
        let paths = NoodlePaths.resolve(environment: ["NOODLE_LOCATION_FILE": f.location.path])
        #expect(paths.invalidLocation != nil && paths.locationProblem != nil)
        #expect(throws: (any Error).self) { try NoodlePaths(root: f.base.appendingPathComponent("fresh"), invalidLocation: "bad").ensureDirectories() }
        #expect(!FileManager.default.fileExists(atPath: f.base.appendingPathComponent("fresh").path))
        // A folder under /Volumes whose disk is not mounted is missing, never created.
        #expect(DataLocation.unavailable(URL(fileURLWithPath: "/Volumes/NoSuchDisk-\(UUID().uuidString.prefix(6))/noodle")) != nil)
    }

    @Test func copyIsKeptWhenNothingConfirmsItStopped() throws {
        let f = try MoveFixture(); defer { f.cleanup() }
        f.engine.failStart = true
        f.engine.failStop = true
        #expect(throws: DataFolderMove.Failure.startFailed("no start")) { try f.move().run() }
        #expect(FileManager.default.fileExists(atPath: f.target.appendingPathComponent("images.json").path))
        #expect(DataLocation.read(f.location)?.path == f.source.path)
        f.expectOriginalKept()
    }

    @Test func aTargetInsideTheSourceIsRefusedThroughCaseAndLinks() throws {
        let f = try MoveFixture(); defer { f.cleanup() }
        let fm = FileManager.default
        try fm.createSymbolicLink(at: f.base.appendingPathComponent("alias"), withDestinationURL: f.source)
        let cases = [f.base.appendingPathComponent("HOME/inside"), f.base.appendingPathComponent("alias/inside")]
        for target in cases {
            let move = DataFolderMove(source: f.source, target: target, locationFile: f.location, control: f.engine)
            #expect(throws: DataFolderMove.Failure.insideSource) { try move.preflight() }
        }
        let same = DataFolderMove(source: f.source, target: f.base.appendingPathComponent("alias"), locationFile: f.location, control: f.engine)
        #expect(throws: DataFolderMove.Failure.sameFolder) { try same.preflight() }
    }

    @Test func aStrayDSStoreInTheTargetDoesNotFailVerification() throws {
        let f = try MoveFixture(); defer { f.cleanup() }
        try FileManager.default.createDirectory(at: f.target, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: f.target.appendingPathComponent(".DS_Store"))
        #expect(DataFolderCopy.mismatch(f.source, f.target) != nil)
        try DataFolderCopy.copy(f.source, f.target)
        #expect(DataFolderCopy.mismatch(f.source, f.target) == nil)
    }
}

@Suite struct DataFolderLockTests {
    /// Programs start all the time in the app; closing alone left the lock held about once in 70 tries.
    @Test func theLockIsFreeAtOnceWhileOtherProgramsStart() async throws {
        let f = try MoveFixture(); defer { f.cleanup() }
        let starting = Task.detached {
            while !Task.isCancelled {
                let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/true")
                try p.run(); p.waitUntilExit()
            }
        }
        var refused = 0
        for _ in 0..<20_000 {
            if let fd = DataFolderCopy.lock(f.source) { DataFolderCopy.unlock(fd) } else { refused += 1 }
        }
        starting.cancel()
        try await starting.value
        #expect(refused == 0)
    }
}
