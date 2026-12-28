import Darwin
import Foundation
import NoodleCore

/// Throwaway macOS VMs for macOS jobs (ADR 0036). Off unless `noodle runners macos-vm <machine>` wrote the setting.
public struct RunnerVMSettings: Codable, Equatable, Sendable {
    /// The base `.noodlemac` folder every job clones.
    public var base: String
    /// The Xcode major installed in the base, offered as the `xcode-N` label. Nil offers none.
    public var xcode: String?
    public init(base: String, xcode: String? = nil) { self.base = base; self.xcode = xcode }
    public var baseURL: URL { URL(fileURLWithPath: base, isDirectory: true) }
}

public enum RunnerVMError: Error, LocalizedError, Equatable {
    case missing(String), suspended(String), inUse(String), tooLarge(String), clone(String)
    public var errorDescription: String? {
        switch self {
        case .missing(let p): "The macOS runner base machine \(p) is missing or incomplete, so macOS jobs wait. Connect its drive, or run `noodle runners macos-vm --reset`."
        case .suspended(let p): "The macOS runner base machine \(p) is suspended, so macOS jobs wait. Start it and shut it down."
        case .inUse(let p): "The macOS runner base machine \(p) is running, so macOS jobs wait until it shuts down."
        case .tooLarge(let p): "The macOS runner base machine \(p) wants more than half of this Mac's memory, so macOS jobs wait."
        case .clone(let why): "Cannot clone the macOS runner base machine: \(why). It must be on an APFS drive."
        }
    }
}

public enum RunnerVM {
    public static let port: UInt32 = 4747
    private static let files = ["Disk.img", "AuxiliaryStorage"]

    /// Next to the base, because an APFS clone cannot cross volumes.
    public static func clones(of base: URL) -> URL {
        base.deletingLastPathComponent().appendingPathComponent("Noodle Runner VMs", isDirectory: true)
    }

    public static func machine(_ directory: URL) throws -> MacGuestProfile {
        let fm = FileManager.default
        guard files.allSatisfy({ fm.fileExists(atPath: directory.appendingPathComponent($0).path) }),
              let machine = try? MacGuestProfile.load(directory) else { throw RunnerVMError.missing(directory.path) }
        return machine
    }

    /// The same `Lock` file the app holds while a machine runs. Release it with `DataFolderCopy.unlock`. Nil when someone else holds it or it cannot be opened.
    public static func lock(_ directory: URL) -> Int32? {
        let fd = open(directory.appendingPathComponent("Lock").path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { return fd }
        close(fd)
        return nil
    }

    /// Throws why no clone can be taken now: missing, suspended (its disk is mid-write) or running.
    public static func check(base: URL) throws {
        if try machine(base).memory > ProcessInfo.processInfo.physicalMemory / 2 { throw RunnerVMError.tooLarge(base.path) }
        if FileManager.default.fileExists(atPath: base.appendingPathComponent("SavedState.vzvmsave").path) {
            throw RunnerVMError.suspended(base.path)
        }
        guard let fd = lock(base) else { throw RunnerVMError.inUse(base.path) }
        DataFolderCopy.unlock(fd)
    }

    /// Clones the disks into the new folder `directory` and returns its lock, held for as long as the clone is in use.
    public static func clone(base: URL, to directory: URL) throws -> Int32 {
        try check(base: base)
        guard let baseLock = lock(base) else { throw RunnerVMError.inUse(base.path) }
        defer { DataFolderCopy.unlock(baseLock) }
        try FileManager.default.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard mkdir(directory.path, 0o700) == 0 else { throw RunnerVMError.clone(String(cString: strerror(errno))) }
        var held: Int32?
        do {
            held = lock(directory)
            guard let held else { throw RunnerVMError.clone("cannot lock the new folder") }
            for file in files {
                guard clonefile(base.appendingPathComponent(file).path, directory.appendingPathComponent(file).path, UInt32(CLONE_NOFOLLOW)) == 0
                else { throw RunnerVMError.clone(String(cString: strerror(errno))) }
            }
            return held
        } catch {
            if let held { DataFolderCopy.unlock(held) }
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    /// Removes clones nobody holds: what a killed VM host or a restart left behind.
    public static func sweep(base: URL) {
        let folders = (try? FileManager.default.contentsOfDirectory(at: clones(of: base), includingPropertiesForKeys: [.isSymbolicLinkKey])) ?? []
        for folder in folders where folder.lastPathComponent.hasPrefix(RunnerKind.macos.prefix) {
            if (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { continue }
            guard let fd = lock(folder) else { continue }
            try? FileManager.default.removeItem(at: folder)
            DataFolderCopy.unlock(fd)
        }
    }
}

/// Host and guest talk over one socket: the host sends a per-run token and the JIT config on one line, the guest streams
/// the runner's output and ends with its exit status, marked with the token so a job's output cannot fake it. The config is only ever in memory and in the runner's environment.
public enum RunnerVMWire {
    static func trailer(_ token: String) -> String { "\nnoodle-exit-\(token) " }
    static let tail = 96

    /// Guest side. Runs `runner` with the config it receives and reports how it ended.
    public static func serve(fd: Int32, runner: URL, environment: [String: String]) {
        var line = [UInt8](), byte: UInt8 = 0
        while line.count < 1 << 16, read(fd, &byte, 1) == 1, byte != UInt8(ascii: "\n") { line.append(byte) }
        let parts = String(decoding: line, as: UTF8.self).split(separator: " ", maxSplits: 1).map(String.init)
        guard byte == UInt8(ascii: "\n"), parts.count == 2 else { return }
        let process = Process()
        process.executableURL = runner
        process.currentDirectoryURL = runner.deletingLastPathComponent()
        process.environment = environment.merging(["ACTIONS_RUNNER_INPUT_JITCONFIG": parts[1]]) { $1 }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        process.standardInput = FileHandle.nullDevice; process.standardOutput = output; process.standardError = output
        var status: Int32 = 127
        do {
            try process.run()
            process.waitUntilExit()
            status = process.terminationStatus
        } catch { writeAll(fd, Data("cannot start \(runner.path): \(error.localizedDescription)".utf8)) }
        writeAll(fd, Data("\(trailer(parts[0]))\(status)\n".utf8))
    }

    /// Host side. Copies the guest's output to `output` and returns the runner's exit status, nil if the guest vanished.
    public static func relay(fd: Int32, jit: String, output: Int32) -> Int32? {
        let token = UUID().uuidString, mark = Data(trailer(token).utf8)
        writeAll(fd, Data("\(token) \(jit)\n".utf8))
        var held = Data(), buffer = [UInt8](repeating: 0, count: 16 << 10)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n < 0, errno == EINTR { continue }
            if n <= 0 { break }
            held.append(contentsOf: buffer[0..<n])
            // The last bytes are held back until the end, so the trailer never reaches the log.
            if held.count > tail { writeAll(output, Data(held.dropLast(tail))); held = Data(held.suffix(tail)) }
            if held.last == UInt8(ascii: "\n"), let found = held.range(of: mark, options: .backwards),
               let status = Int32(String(decoding: held[found.upperBound...].dropLast(), as: UTF8.self)) {
                writeAll(output, Data(held[..<found.lowerBound]) + Data("\n".utf8))
                return status
            }
        }
        writeAll(output, held)
        return nil
    }

    private static func writeAll(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard let start = bytes.baseAddress else { return }
            var at = 0
            while at < bytes.count {
                let n = write(fd, start + at, bytes.count - at)
                if n < 0, errno == EINTR { continue }
                if n <= 0 { return }
                at += n
            }
        }
    }
}

extension RunnerStore {
    private var vmFile: URL { directory.appendingPathComponent("macos-vm.json") }

    /// Nil, the default, runs macOS jobs on the host. An unreadable file throws, so a job never falls back to the host.
    public func vmSettings() throws -> RunnerVMSettings? {
        let data: Data
        do { data = try Data(contentsOf: vmFile) } catch CocoaError.fileReadNoSuchFile { return nil } catch {
            throw RunnerStoreError.unreadable(vmFile.path, error.localizedDescription)
        }
        guard let value = try? JSONDecoder().decode(RunnerVMSettings.self, from: data) else {
            throw RunnerStoreError.unreadable(vmFile.path, "not a valid setting")
        }
        return value
    }

    public func setVMSettings(_ value: RunnerVMSettings?) throws {
        guard let value else {
            do { try FileManager.default.removeItem(at: vmFile) } catch CocoaError.fileNoSuchFile {}
            return
        }
        try ensure()
        try JSONEncoder().encode(value).write(to: vmFile, options: .atomic)
    }
}
