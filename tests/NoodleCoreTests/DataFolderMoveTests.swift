import Foundation
import Testing
@testable import NoodleCore

/// Records what the move asked the engine to do.
final class MoveFakeEngine: EngineControl {
    var calls: [String] = []
    var failStart = false
    var failStop = false
    var failRepoint = false
    /// One answer per `othersUsing` call; the last one repeats.
    var users: [[Int32]] = [[]]
    func stop() throws {
        calls.append("stop")
        if failStop, calls.filter({ $0 == "stop" }).count > 1 { throw NSError(domain: "fake", code: 2, userInfo: [NSLocalizedDescriptionKey: "no stop"]) }
    }
    var onStart: () -> Void = {}
    func start() throws {
        calls.append("start")
        onStart()
        if failStart { failStart = false; throw NSError(domain: "fake", code: 1, userInfo: [NSLocalizedDescriptionKey: "no start"]) }
    }
    func othersUsing(_ folder: URL) -> [Int32] { users.count > 1 ? users.removeFirst() : users[0] }
    func repoint(from old: URL, to new: URL) throws {
        calls.append("repoint \(old.lastPathComponent)->\(new.lastPathComponent)")
        if failRepoint { failRepoint = false; throw NSError(domain: "fake", code: 3, userInfo: [NSLocalizedDescriptionKey: "plist locked"]) }
    }
}

/// A small home under /tmp, so `<target>/run/docker.sock` stays under the socket path limit.
struct MoveFixture {
    let base = testFolder.appendingPathComponent("nmv-\(UUID().uuidString.prefix(8))", isDirectory: true)
    var source: URL { base.appendingPathComponent("home", isDirectory: true) }
    var target: URL { base.appendingPathComponent("moved", isDirectory: true) }
    var location: URL { base.appendingPathComponent("data-folder") }
    let engine = MoveFakeEngine()

    init() throws {
        let fm = FileManager.default
        for dir in ["blobs/sha256", "run", "models"] { try fm.createDirectory(at: source.appendingPathComponent(dir), withIntermediateDirectories: true) }
        try Data("{\"images\":[]}".utf8).write(to: source.appendingPathComponent("images.json"))
        try Data(count: 64 << 10).write(to: source.appendingPathComponent("blobs/sha256/abc"))
        try Data("lock".utf8).write(to: source.appendingPathComponent("run/noodled.lock"))
        try fm.createSymbolicLink(atPath: source.appendingPathComponent("link").path, withDestinationPath: "images.json")
    }

    func move(_ edit: (inout DataFolderMove) -> Void = { _ in }) -> DataFolderMove {
        var m = DataFolderMove(source: source, target: target, locationFile: location, control: engine)
        edit(&m)
        return m
    }

    /// The original is untouched, still selected, and the engine was left running.
    func expectOriginalKept() {
        #expect(FileManager.default.fileExists(atPath: source.appendingPathComponent("images.json").path))
        #expect(DataLocation.read(location) == nil || DataLocation.read(location)?.path == source.path)
        #expect(engine.calls.last == "start" || engine.calls.isEmpty)
        // The move let go of the daemon's lock, so the old folder's engine can start again.
        let fd = DataFolderCopy.lock(source)
        #expect(fd != nil)
        if let fd { DataFolderCopy.unlock(fd) }
    }
    func cleanup() { try? FileManager.default.removeItem(at: base) }
}

@Suite struct DataFolderMoveTests {
    @Test func movesVerifiesSwitchesThenRemovesTheOld() throws {
        let f = try MoveFixture(); defer { f.cleanup() }
        try f.move().run()
        #expect(f.engine.calls == ["stop", "repoint home->moved", "start"])
        #expect(DataLocation.read(f.location)?.path == f.target.path)
        #expect(!FileManager.default.fileExists(atPath: f.source.path))
        #expect(try Data(contentsOf: f.target.appendingPathComponent("images.json")) == Data("{\"images\":[]}".utf8))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: f.target.appendingPathComponent("link").path) == "images.json")
        // The stopped daemon's run folder is not carried over.
        #expect(!FileManager.default.fileExists(atPath: f.target.appendingPathComponent("run").path))
    }

    @Test func aFileSavedInTheOldFolderDuringTheMoveIsNeverDeleted() throws {
        let f = try MoveFixture(); defer { f.cleanup() }
        let chats = f.source.appendingPathComponent("models/chat-history.json")
        f.engine.onStart = { try? Data("newer".utf8).write(to: chats, options: .atomic) }
        var said: [String] = []
        try f.move { $0.progress = { said.append($0) } }.run()
        #expect(DataLocation.read(f.location)?.path == f.target.path)
        #expect(try String(contentsOf: chats, encoding: .utf8) == "newer")
        #expect(said.last?.contains("models/chat-history.json") == true)
    }

    @Test func notEnoughSpaceChangesNothing() throws {
        let f = try MoveFixture(); defer { f.cleanup() }
        let m = f.move { $0.volume = { _ in .init(type: "apfs", local: true, free: 1024, device: 99) } }
        #expect(throws: DataFolderMove.Failure.self) { try m.run() }
        #expect(f.engine.calls.isEmpty)
        f.expectOriginalKept()
    }

    @Test func targetThatIsNotEmptyIsRefused() throws {
        let f = try MoveFixture(); defer { f.cleanup() }
        try FileManager.default.createDirectory(at: f.target, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: f.target.appendingPathComponent("notes.txt"))
        #expect(throws: DataFolderMove.Failure.targetNotEmpty(f.target.path)) { try f.move().run() }
        #expect(f.engine.calls.isEmpty)
        #expect(FileManager.default.fileExists(atPath: f.target.appendingPathComponent("notes.txt").path))
    }

    @Test func networkAndUnsupportedDisksAreRefused() throws {
        let f = try MoveFixture(); defer { f.cleanup() }
        for disk in [DataFolderMove.Volume(type: "smbfs", local: false, free: 1 << 40, device: 1),
                     DataFolderMove.Volume(type: "exfat", local: true, free: 1 << 40, device: 1)] {
            #expect(throws: DataFolderMove.Failure.self) { try f.move { $0.volume = { _ in disk } }.preflight() }
        }
        #expect(throws: DataFolderMove.Failure.insideSource) {
            try DataFolderMove(source: f.source, target: f.source.appendingPathComponent("x"), locationFile: f.location, control: f.engine).preflight()
        }
    }

    @Test func copyFailureRemovesThePartialCopyAndRestarts() throws {
        let f = try MoveFixture(); defer { f.cleanup() }
        let m = f.move { $0.copy = { _, to in
            try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
            throw NSError(domain: "fake", code: 28, userInfo: [NSLocalizedDescriptionKey: "disk full"])
        } }
        #expect(throws: DataFolderMove.Failure.copyFailed("disk full")) { try m.run() }
        #expect(f.engine.calls == ["stop", "start"])
        #expect(!FileManager.default.fileExists(atPath: f.target.path))
        f.expectOriginalKept()
    }

    @Test func verifyFailureKeepsTheOriginal() throws {
        let f = try MoveFixture(); defer { f.cleanup() }
        let m = f.move { $0.copy = { from, to in
            try DataFolderCopy.copy(from, to)
            try Data("{}".utf8).write(to: to.appendingPathComponent("images.json"))
        } }
        #expect(throws: DataFolderMove.Failure.self) { try m.run() }
        #expect(f.engine.calls == ["stop", "start"])
        #expect(!FileManager.default.fileExists(atPath: f.target.path))
        f.expectOriginalKept()
    }

    @Test func startFailureGoesBackToTheOldFolder() throws {
        let f = try MoveFixture(); defer { f.cleanup() }
        f.engine.failStart = true
        #expect(throws: DataFolderMove.Failure.startFailed("no start")) { try f.move().run() }
        #expect(f.engine.calls == ["stop", "repoint home->moved", "start", "stop", "repoint moved->home", "start"])
        #expect(DataLocation.read(f.location)?.path == f.source.path)
        #expect(!FileManager.default.fileExists(atPath: f.target.path))
        f.expectOriginalKept()
    }

    @Test func otherProgramsUsingTheFolderStopTheMove() throws {
        let f = try MoveFixture(); defer { f.cleanup() }
        f.engine.users = [[4242]]
        #expect(throws: DataFolderMove.Failure.inUse([4242])) { try f.move().run() }
        #expect(f.engine.calls == ["stop", "start"])
        f.expectOriginalKept()
    }

    @Test func missingDiskAtStartIsReportedAndNothingIsCreated() throws {
        let f = try MoveFixture(); defer { f.cleanup() }
        let gone = f.base.appendingPathComponent("Volumes/Unplugged/noodle", isDirectory: true)
        try DataLocation.write(gone, to: f.location)
        let paths = NoodlePaths.resolve(environment: ["NOODLE_LOCATION_FILE": f.location.path])
        #expect(paths.root.path == gone.path && paths.locationProblem != nil)
        #expect(throws: (any Error).self) { try paths.ensureDirectories() }
        #expect(!FileManager.default.fileExists(atPath: gone.path))
        // NOODLE_HOME still wins over the stored location.
        #expect(NoodlePaths.resolve(environment: ["NOODLE_HOME": f.source.path, "NOODLE_LOCATION_FILE": f.location.path]).root.path == f.source.path)
        #expect(throws: DataFolderMove.Failure.sourceMissing(gone.path)) {
            try DataFolderMove(source: gone, target: f.target, locationFile: f.location, control: f.engine).preflight()
        }
    }
}
