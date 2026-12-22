import Foundation

/// Stops and starts whatever writes into the data folder. The CLI drives `noodle stop` / `noodle start`; tests fake it.
public protocol EngineControl {
    func stop() throws
    func start() throws
    /// Processes that still have files open in `folder` after `stop()` (Linux machines, model servers, runners).
    func othersUsing(_ folder: URL) -> [Int32]
    /// Points the LaunchAgents (log paths, `NOODLE_HOME`) at the new folder. Called after the location is switched
    /// and before `start()`; a throw undoes the move.
    func repoint(from old: URL, to new: URL) throws
}

/// `noodle storage move`: move the whole data folder to another local disk. Order: check, stop the engine, copy
/// (cloned where the disks allow), verify, switch the stored location, start, and only then delete the old folder.
/// Any failure before the delete leaves the original folder in place, selected and running. From the stop until the
/// switch the move holds the daemon's lock in the old folder, so no engine can start there and write during the copy.
public struct DataFolderMove {
    public struct Volume: Equatable, Sendable {
        public var type: String, local: Bool, free: Int64, device: Int32
        public init(type: String, local: Bool, free: Int64, device: Int32) { self.type = type; self.local = local; self.free = free; self.device = device }
    }

    public var source: URL
    public var target: URL
    public var locationFile: URL
    public var control: any EngineControl
    public var copy: (URL, URL) throws -> Void = DataFolderCopy.copy
    public var volume: (URL) -> Volume? = DataFolderCopy.volume
    public var progress: (String) -> Void = { _ in }

    public init(source: URL, target: URL, locationFile: URL, control: any EngineControl) {
        self.source = source.standardizedFileURL; self.target = target.standardizedFileURL
        self.locationFile = locationFile; self.control = control
    }

    /// Starts the line that says the old folder is still there; the app looks for it.
    public static let runsFrom = "Noodle now runs from"

    /// Symlinks resolved on the deepest existing ancestor, with the missing rest appended.
    static func resolved(_ url: URL) -> URL {
        var existing = url.standardizedFileURL, rest: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path), existing.path != "/" {
            rest.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        return rest.reduce(existing.resolvingSymlinksInPath()) { $0.appendingPathComponent($1) }
    }

    /// Unix socket paths are limited to 104 bytes; the daemon listens at `<folder>/run/docker.sock`.
    static let socketLimit = 104
    /// Room left on the disk after the copy, so the engine can still write.
    static let headroom: Int64 = 256 << 20

    /// Checks that change nothing. Returns the bytes the copy needs.
    @discardableResult
    public func preflight() throws -> Int64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: source.path) else { throw Failure.sourceMissing(source.path) }
        // Through links and ignoring case, or a target inside the source would pass and the final delete would remove the copy.
        let from = Self.resolved(source).path.lowercased(), to = Self.resolved(target).path.lowercased()
        guard to != from else { throw Failure.sameFolder }
        guard !(to + "/").hasPrefix(from + "/") else { throw Failure.insideSource }
        if fm.fileExists(atPath: target.path) {
            let entries = (try? fm.contentsOfDirectory(atPath: target.path)) ?? ["?"]
            guard entries.allSatisfy({ $0 == ".DS_Store" }) else { throw Failure.targetNotEmpty(target.path) }
        }
        let socket = target.appendingPathComponent("run/docker.sock").path
        guard socket.utf8.count < Self.socketLimit else { throw Failure.pathTooLong(socket) }
        guard let disk = volume(DataFolderCopy.nearestExisting(target)) else { throw Failure.unsupportedVolume("its disk was not found") }
        guard disk.local else { throw Failure.unsupportedVolume("it is a network disk") }
        // APFS only: the VM disk is a sparse file, and HFS+ would write out every empty byte of it.
        guard disk.type == "apfs" else { throw Failure.unsupportedVolume("it is formatted as \(disk.type)") }
        // On the same disk the copy is a clone and takes almost no space.
        let sameDisk = volume(source)?.device == disk.device
        let need = (sameDisk ? 0 : StorageUsage.allocatedBytes(of: source)) + Self.headroom
        guard disk.free >= need else { throw Failure.notEnoughSpace(need: need, free: disk.free) }
        return need
    }

    /// Runs the whole move. On success the old folder is gone and Noodle runs from `target`.
    public func run() throws {
        try preflight()
        DataFolderCopy.cancelled.store(false, ordering: .relaxed)
        progress("Stopping Noodle")
        try control.stop()
        let users = control.othersUsing(source)
        guard users.isEmpty, let fd = DataFolderCopy.lock(source) else { try? control.start(); throw Failure.inUse(users) }
        var held: Int32? = fd
        func release() { if let h = held { DataFolderCopy.unlock(h); held = nil } }
        defer { release() }
        let createdTarget = !FileManager.default.fileExists(atPath: target.path)
        func undo(_ failure: Failure, restoreLocation: Bool = false, repointed: Bool = false) -> Failure {
            if repointed { try? control.repoint(from: target, to: source) }
            if restoreLocation { try? DataLocation.write(source, to: locationFile) }
            DataFolderCopy.removeCopy(target, wholeFolder: createdTarget)
            release()
            try? control.start()
            return failure
        }
        var stopped: Bool { DataFolderCopy.cancelled.load(ordering: .relaxed) }
        progress("Copying \(source.path) to \(target.path)")
        let checked: [String: String]
        do { checked = try DataFolderCopy.stamps(source) } catch { throw undo(.copyFailed(error.localizedDescription)) }
        do { try copy(source, target) } catch { throw undo(stopped ? .cancelled : .copyFailed(error.localizedDescription)) }
        // copyfile does not flush: without this a drive unplugged right after the move could lose the new copy.
        do { try DataFolderCopy.flush(target) } catch { throw undo(.copyFailed(error.localizedDescription)) }
        progress("Checking the copy")
        if let mismatch = DataFolderCopy.mismatch(source, target) { throw undo(.verifyFailed(mismatch)) }
        let late = control.othersUsing(source)
        guard late.isEmpty else { throw undo(.changedDuringCopy(late)) }
        if let file = DataFolderCopy.changed(source, since: checked) { throw undo(.verifyFailed("\(file) was saved during the copy. Try again when nothing is saving there")) }
        if stopped { throw undo(.cancelled) }
        do { try DataLocation.write(target, to: locationFile) } catch { throw undo(.switchFailed(error.localizedDescription), restoreLocation: true) }
        do { try control.repoint(from: source, to: target) } catch {
            throw undo(.switchFailed(error.localizedDescription), restoreLocation: true, repointed: true)
        }
        release()
        progress("Starting Noodle from \(target.path)")
        do { try control.start() } catch { throw startFailed(error.localizedDescription, createdTarget: createdTarget) }
        // The app saves chats without holding a file open, so nothing above would have seen it.
        if let file = DataFolderCopy.changed(source, since: checked) {
            progress("\(Self.runsFrom) \(target.path). The old folder was kept, because \(file) was saved there during the move. Copy what you need from \(source.path), then delete it yourself.")
            return
        }
        progress("Removing the old folder")
        do { try FileManager.default.removeItem(at: source) } catch {
            progress("\(Self.runsFrom) \(target.path), but the old folder could not be removed: \(error.localizedDescription). Delete \(source.path) yourself.")
        }
    }

    /// Back to the old folder. The copy is removed only once a stop is confirmed and nothing has it open.
    private func startFailed(_ why: String, createdTarget: Bool) -> Failure {
        // Stop first: `noodle stop` reads the stored location, which still names the folder that is running.
        let stoppedCleanly = (try? control.stop()) != nil
        try? DataLocation.write(source, to: locationFile)
        try? control.repoint(from: target, to: source)
        if stoppedCleanly, control.othersUsing(target).isEmpty, let fd = DataFolderCopy.lock(target) {
            DataFolderCopy.unlock(fd)
            DataFolderCopy.removeCopy(target, wholeFolder: createdTarget)
        } else {
            progress("The copy at \(target.path) was kept because something may still use it. Delete it once Noodle is stopped.")
        }
        try? control.start()
        return .startFailed(why)
    }
}
