import Darwin
import Foundation
import NoodleCore

// `machines/NAME/lock` keeps a machine to one user at a time. The helper holds it for as long as the VM runs, with
// its pid as the content. A command that copies the disk holds it for a moment, with `+` and its own pid.

enum MachineOwner: Equatable {
    /// -1 in the instant before the helper has written its pid.
    case helper(Int32)
    case command
}

func machineOwner(_ dir: URL) -> MachineOwner? {
    let fd = open(dir.appendingPathComponent("lock").path, O_RDWR | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    if flock(fd, LOCK_EX | LOCK_NB) == 0 { flock(fd, LOCK_UN); return nil }
    var buf = [UInt8](repeating: 0, count: 32)
    let n = pread(fd, &buf, buf.count, 0)
    let text = String(decoding: buf.prefix(max(0, n)), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    return text.hasPrefix("+") ? .command : .helper(Int32(text) ?? -1)
}

/// The pid of a running machine's helper, nil when the machine is off.
func helperPID(_ dir: URL) -> Int32? {
    guard case .helper(let pid) = machineOwner(dir) else { return nil }
    return pid
}

/// Runs `work` while nothing else can start the machine or copy its disk.
func holdingMachineOff<T>(_ dir: URL, seconds: Double = 10, _ work: () throws -> T) throws -> T {
    // Close-on-exec: a child that inherited the descriptor would keep the lock.
    let fd = open(dir.appendingPathComponent("lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw CLIError("cannot open the machine's lock: \(String(cString: strerror(errno)))") }
    // Unlocked by name: a program that starts at this moment has a copy of the descriptor, and closing ours would leave its lock.
    defer { flock(fd, LOCK_UN); close(fd) }
    guard waitFor({ flock(fd, LOCK_EX | LOCK_NB) == 0 }, seconds: seconds) else {
        throw CLIError("\(dir.lastPathComponent) is running or another command is using it. Try again.")
    }
    // An older noodle reads `+123` as pid 123, this process. Text it cannot read becomes -1, and kill(-1) reaches every
    // process of the user. Written before the old pid is cut off, so the file is never empty.
    let owner = Array("+\(getpid())\n".utf8)
    guard pwrite(fd, owner, owner.count, 0) == owner.count, ftruncate(fd, off_t(owner.count)) == 0 else {
        throw CLIError("cannot write the machine's lock: \(String(cString: strerror(errno)))")
    }
    return try work()
}

/// Copying a disk takes a moment, so start, stop and delete wait for it.
func waitForMachineCommand(_ dir: URL) {
    guard waitFor({ machineOwner(dir) != .command }, seconds: 30) else {
        die("another command is using \(dir.lastPathComponent). Try again when it has finished.")
    }
}

/// Signals the helper only while it holds the lock and is `noodle-machine`: a pid left in the file may be anyone's by now.
private func signalHelper(_ dir: URL, _ signal: Int32) {
    guard let pid = helperPID(dir), pid > 1 else { return }
    var path = [CChar](repeating: 0, count: 4096)
    guard proc_pidpath(pid, &path, UInt32(path.count)) > 0,
          URL(fileURLWithPath: String(cBuffer: path)).lastPathComponent == "noodle-machine" else { return }
    kill(pid, signal)
}

/// Asks the guest to power off, and stops the VM hard after `seconds`. True when the guest went down by itself.
func powerOff(_ dir: URL, seconds: Double) -> Bool {
    var request = MachineRequest(); request.poweroff = true
    _ = runMachineSession(socket: sock(dir), request: request, forwardInput: false)
    func isOff() -> Bool { helperPID(dir) == nil }
    if waitFor(isOff, seconds: seconds) { return true }
    signalHelper(dir, SIGTERM)
    if !waitFor(isOff, seconds: 10) {
        signalHelper(dir, SIGKILL)
        _ = waitFor(isOff, seconds: 5)
    }
    return false
}
