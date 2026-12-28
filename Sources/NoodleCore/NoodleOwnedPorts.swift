import Foundation

/// Loopback ports Noodle itself listens on (Finder server, public-link fronts, local names, model servers). Listeners
/// claim their port before they listen; every relay refuses claimed ports. Claims are files in one per-user directory,
/// `<dir>/<port>/<pid>`, so a daemon with another `NOODLE_HOME`, or a model server started from any home, protects its
/// port from every other daemon's relay too. A claim holds the start time of its process: macOS hands old process numbers
/// out again, and an unrelated program must not keep a port refused. Stale claims are pruned. In-process claims are counted, because two listeners may share a port over time.
public final class NoodleOwnedPorts: @unchecked Sendable {
    /// `~/Library/Application Support/Noodle/loopback-claims`, the same for every daemon of this user.
    public static let shared = NoodleOwnedPorts(directory: defaultDirectory)
    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Noodle/loopback-claims", isDirectory: true)
    }

    public let directory: URL
    private let pid: Int32
    private let lock = NSLock()
    private var counts: [UInt16: Int] = [:]

    public init(directory: URL, pid: Int32 = getpid()) {
        self.directory = directory
        self.pid = pid
    }

    private func file(_ port: UInt16, _ owner: Int32) -> URL {
        directory.appendingPathComponent(String(port), isDirectory: true).appendingPathComponent(String(owner))
    }

    public func claim(_ port: Int) {
        guard let p = UInt16(exactly: port), p != 0 else { return }
        lock.lock(); defer { lock.unlock() }
        counts[p, default: 0] += 1
        guard counts[p] == 1 else { return }
        write(file(p, pid))
    }

    /// Claim on behalf of another live process (the model server execs from the CLI with this pid).
    public func claim(_ port: Int, forProcess owner: Int32) {
        guard let p = UInt16(exactly: port), p != 0 else { return }
        write(file(p, owner))
    }

    private func write(_ url: URL) {
        let started = Int32(url.lastPathComponent).flatMap(Self.startTime) ?? ""
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let lock = lockClaims()
        defer { if lock >= 0 { close(lock) } }
        // Again when another daemon's `prune` removed the empty folder in between.
        for _ in 0..<3 {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            if FileManager.default.createFile(atPath: url.path, contents: Data(started.utf8), attributes: [.posixPermissions: 0o600]) { return }
        }
    }

    /// One lock for all daemons around writing a claim and around checking and deleting one, so a claim made in between is
    /// never deleted. Close the descriptor to unlock; -1 when it cannot be taken.
    private func lockClaims() -> Int32 {
        let fd = open(directory.path + "/.lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return -1 }
        while flock(fd, LOCK_EX) != 0 {
            guard errno == EINTR else { close(fd); return -1 }
        }
        return fd
    }

    /// When the process started, as "seconds.microseconds"; nil when there is none. It survives `exec`.
    static func startTime(_ pid: Int32) -> String? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return "\(start.tv_sec).\(start.tv_usec)"
    }

    /// The process that made this claim still runs. A claim without a start time, from an older version, counts while its
    /// file is not older than the process that has the number now.
    private static func isLive(_ url: URL) -> Bool {
        guard let owner = Int32(url.lastPathComponent), owner > 0 else { return false }
        // Gone only when the system says so: any other failure keeps the port refused.
        guard let started = startTime(owner) else { return kill(owner, 0) == 0 || errno != ESRCH }
        if let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty { return text == started }
        guard let made = try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date,
              let seconds = Double(started) else { return true }
        return made.timeIntervalSince1970 >= seconds - 2
    }

    /// Removes the claims of processes that are gone. A daemon does it once at start: a killed one leaves its claims behind.
    public func prune() {
        let files = FileManager.default
        for port in (try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] where UInt16(port.lastPathComponent) != nil {
            // A name that is no process number is a file being written.
            removeStale(((try? files.contentsOfDirectory(at: port, includingPropertiesForKeys: nil)) ?? []).filter { Int32($0.lastPathComponent) != nil })
            rmdir(port.path) // only when empty
        }
    }

    private func removeStale(_ claims: [URL]) {
        guard !claims.isEmpty else { return }
        let lock = lockClaims()
        guard lock >= 0 else { return }
        defer { close(lock) }
        for claim in claims where !Self.isLive(claim) { try? FileManager.default.removeItem(at: claim) }
    }

    public func release(_ port: Int) {
        guard let p = UInt16(exactly: port), p != 0 else { return }
        lock.lock(); defer { lock.unlock() }
        guard let n = counts[p] else { return }
        counts[p] = n > 1 ? n - 1 : nil
        if n == 1 { try? FileManager.default.removeItem(at: file(p, pid)) }
    }

    /// Claimed by this process, or by any live process of this user.
    public func contains(_ port: UInt16) -> Bool {
        lock.lock(); let mine = counts[port] != nil; lock.unlock()
        if mine { return true }
        let dir = directory.appendingPathComponent(String(port), isDirectory: true)
        guard let owners = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return false }
        for name in owners {
            guard let owner = Int32(name), owner > 0 else { continue }
            guard owner != pid else { continue }
            let claim = dir.appendingPathComponent(name)
            if Self.isLive(claim) { return true }
            removeStale([claim])
        }
        return false
    }

    /// Owned now: a claimed listener, the model server default, or the model server's recorded port.
    public func isNoodleOwned(_ port: UInt16, modelPort: UInt16?) -> Bool {
        port == HostLoopback.modelServerPort || port == modelPort || contains(port)
    }
}
