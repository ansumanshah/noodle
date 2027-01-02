import Darwin
import Foundation
import NoodleCore
import NoodleRunners

/// The sign-in, asked for once. A failed ask is remembered until the next tick, so one tick never waits on git twice.
final class TokenCache: @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?, tried = false
    func current() -> String? {
        if let known = lock.withLock({ tried ? .some(token) : nil }) { return known }
        let filled = GitHubToken.fill()  // outside the lock: it can take up to 15 s
        return lock.withLock { if !tried { token = filled; tried = true }; return token }
    }
    func forget() { lock.withLock { token = nil; tried = false } }
    /// Once per tick: a missing sign-in is asked for again.
    func retryIfMissing() { lock.withLock { if token == nil { tried = false } } }
}

// @unchecked: the watch loop owns each child; endAll hands each one to exactly one thread while the loop waits.
final class RunnerChild: @unchecked Sendable {
    let name: String, repo: String, kind: RunnerKind, process: Process, started = RunnerClock.now(), startedAt = Date(), directory: URL?
    var runnerID: Int?
    /// A VM runner's stdin, kept open: its end of file tells the VM host that this helper is gone.
    var input: Pipe?
    /// True when the helper ended this runner itself, which is never a failed start.
    var stopped = false
    /// True once end() ran, so a runner is cleaned up and unregistered exactly once.
    var ended = false
    /// GitHub listed it online and not busy at the last poll. Only runners with a job keep the Mac awake.
    var idle = false
    /// Deleted on GitHub while unused: there is no job to look up when it is reaped.
    var unused = false
    /// The last attempt to end it while its repo is not polled, and since when GitHub has refused those attempts.
    var lastEndTry = -TimeInterval.infinity, refusedSince: TimeInterval?
    var live: Bool { process.isRunning && !ended }
    init(name: String, repo: String, kind: RunnerKind, process: Process, directory: URL?) {
        self.name = name; self.repo = repo; self.kind = kind; self.process = process; self.directory = directory
    }
}

final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var set: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// The helper ends a runner 6 h after the runner started (GitHub ends a job after 6 h of the job): counted from the
/// start, so a runner that idled 4 min before its job ends that job at 5 h 56 min. An unused runner goes after 5 min.
/// For 5 min after a job, one runner per repo and kind waits ready, so the next push starts at once instead of after
/// a poll and a boot.
let jobTimeout: TimeInterval = 6 * 3600, idleTimeout: TimeInterval = 300

/// The last line a runner wrote, shown when runners keep failing.
func lastLogLine(_ child: RunnerChild) -> String? {
    let record = RunnerJobRecord(repo: child.repo, name: "", url: "", conclusion: nil, at: Date(), kind: child.kind, seconds: 0,
                                 log: child.name + ".log")
    return runnerStore.logTail(for: record).flatMap(RunnerStartFailure.lastLine(of:))
}

/// GitHub's pinned osx-arm64 runner, downloaded once and checked against its SHA-256.
func macRunnerInstall() throws -> URL {
    let fm = FileManager.default
    if let why = runnerStore.missingFolder(.macos) { throw NSError(domain: "runners", code: 6, userInfo: [NSLocalizedDescriptionKey: why]) }
    let install = runnerStore.macDirectory.appendingPathComponent("macos-runner-\(RunnerPin.version)", isDirectory: true)
    if fm.isExecutableFile(atPath: install.appendingPathComponent("run.sh").path) { return install }
    try? fm.removeItem(at: install)  // a partial install would make the move below fail forever
    let work = runnerStore.macDirectory.appendingPathComponent(".download-\(getpid())", isDirectory: true)
    try fm.createDirectory(at: work, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: work) }
    let archive = work.appendingPathComponent(RunnerPin.file)
    let curl = try MacRunnerDownload.shared.live()
    let r = try downloadTool(["--fail", "--silent", "--show-error", "--location", "--connect-timeout", "15", "--max-time", "600",
                              "--output", archive.path, RunnerPin.url], child: curl, handleSignals: false)
    guard r.code == 0 else { throw NSError(domain: "runners", code: 1, userInfo: [NSLocalizedDescriptionKey: "download failed (curl \(r.code))"]) }
    guard (try? Digest.sha256(file: archive)) == "sha256:" + RunnerPin.sha256 else {
        throw NSError(domain: "runners", code: 2, userInfo: [NSLocalizedDescriptionKey: "SHA-256 mismatch for \(RunnerPin.file); discarded"])
    }
    let tar = try MacRunnerDownload.shared.live()  // a stop during the checksum must not start the unpack, and one during it ends tar
    let unpacked = work.appendingPathComponent("x", isDirectory: true)
    try fm.createDirectory(at: unpacked, withIntermediateDirectories: true)
    guard try tar.run(executable: "/usr/bin/tar", arguments: ["-xzf", archive.path, "-C", unpacked.path]).code == 0 else {
        throw NSError(domain: "runners", code: 3, userInfo: [NSLocalizedDescriptionKey: "cannot unpack the runner"])
    }
    try fm.moveItem(at: unpacked, to: install)
    return install
}

/// The macOS runner download, on its own thread: it can take minutes, and the tick and a shutdown must not wait for it.
/// A helper that exits mid-download leaves a `.download-` folder, which the next start sweeps.
final class MacRunnerDownload: @unchecked Sendable {
    static let shared = MacRunnerDownload()
    struct Pending: Error {}
    private let lock = NSLock()
    private var running = false, failure: Error?, cancelled = false, curl: ToolDownloadProcess?

    /// A fresh curl handle for the next step, or a throw once `cancel()` ran.
    func live() throws -> ToolDownloadProcess {
        try lock.withLock {
            if cancelled { throw NSError(domain: "runners", code: 4, userInfo: [NSLocalizedDescriptionKey: "download cancelled"]) }
            let p = ToolDownloadProcess(); curl = p; return p
        }
    }

    /// Stop requested: kills curl's process group, and later steps throw.
    func cancel() {
        let p = lock.withLock { cancelled = true; return curl }
        p?.cancel(SIGTERM)
    }

    /// Returns when the runner is in place. Otherwise starts the download, if none runs, and throws `Pending`; the
    /// failure of the last download is thrown once, so the crash guard paces the next try.
    func ready() throws {
        let installed = runnerStore.macDirectory.appendingPathComponent("macos-runner-\(RunnerPin.version)/run.sh").path
        if FileManager.default.isExecutableFile(atPath: installed) { return }
        try lock.withLock {
            if running { throw Pending() }
            if let failure { self.failure = nil; throw failure }
            running = true
        }
        Thread.detachNewThread {
            let result = Result { _ = try macRunnerInstall() }
            self.lock.withLock { self.running = false; if case .failure(let e) = result { self.failure = e } }
        }
        throw Pending()
    }
}

/// Checks that a runner of this kind can start, before a JIT config is requested and an orphan runner registered.
func preflight(_ kind: RunnerKind, vm: RunnerVMSettings?) throws {
    if kind == .macos, let vm {
        guard machineHost() != nil else { throw NSError(domain: "runners", code: 4, userInfo: [NSLocalizedDescriptionKey: "noodle-runner-vm not found next to noodle"]) }
        try RunnerVM.check(base: vm.baseURL)
        return
    }
    switch kind {
    case .linux:
        guard which("docker") != nil else { throw NSError(domain: "runners", code: 4, userInfo: [NSLocalizedDescriptionKey: "docker CLI not found"]) }
    case .macos: try MacRunnerDownload.shared.ready()
    }
}

/// A crashed helper leaves work folders, half downloads and containers behind; clear them once the lock is ours.
func sweep() {
    let fm = FileManager.default
    if let vm = try? runnerStore.vmSettings() { RunnerVM.sweep(base: vm.baseURL) }
    let ready = runnerStore.folderReady  // another Noodle's folder, or a missing one, is left alone
    let work = !ready ? [] : (try? fm.contentsOfDirectory(at: runnerStore.workDirectory, includingPropertiesForKeys: nil)) ?? []
    let processes = work.isEmpty ? [] : processWorkingDirectories()
    for url in work {
        // Noodle never makes a link here: remove the link alone, never touch what it points to.
        if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { try? fm.removeItem(at: url); continue }
        // A macOS job orphaned by a crashed helper may still run in its folder: end it first, or keep the folder.
        guard stopProcesses(inWorkFolder: url.lastPathComponent, processes: processes) else { continue }
        if !RunnerCleanRules.removeFolder(url) { err("runners: could not delete work folder \(url.lastPathComponent)") }
    }
    for url in !ready ? [] : (try? fm.contentsOfDirectory(at: runnerStore.macDirectory, includingPropertiesForKeys: nil)) ?? []
    where url.lastPathComponent.hasPrefix(".download-") { try? fm.removeItem(at: url) }
    guard ping(), let docker = which("docker") else { return }  // docker would start a stopped engine
    // The name filter is an unanchored regex, and with the engine down the output is an error message, not names.
    let listed = runWithTimeout(docker, ["ps", "-a", "--format", "{{.Names}}", "--filter", "name=" + RunnerKind.linux.prefix],
                        environment: engineDockerEnvironment, timeout: 20, errorOutput: FileHandle.nullDevice)
    guard listed.code == 0 else { return }
    let ids = listed.out.split(whereSeparator: \.isNewline).map(String.init).filter { $0.hasPrefix(RunnerKind.linux.prefix) }
    if !ids.isEmpty { _ = runWithTimeout(docker, ["rm", "-f"] + ids, environment: engineDockerEnvironment, timeout: 30) }
}

func spawn(_ kind: RunnerKind, repo: String, name: String, jit: String, vm: RunnerVMSettings?) throws -> RunnerChild {
    let fm = FileManager.default
    try fm.createDirectory(at: runnerStore.logDirectory, withIntermediateDirectories: true)
    let log = runnerStore.logDirectory.appendingPathComponent(name + ".log")
    fm.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600])
    let handle = try FileHandle(forWritingTo: log)
    defer { try? handle.close() }  // the child holds its own copy
    let p = Process()
    let vm = kind == .macos ? vm : nil
    let stdin: Pipe? = kind == .linux || vm != nil ? Pipe() : nil
    p.standardInput = FileHandle.nullDevice; p.standardOutput = handle; p.standardError = handle
    var directory: URL?
    switch kind {
    case .linux:
        guard let docker = which("docker") else { throw NSError(domain: "runners", code: 4, userInfo: [NSLocalizedDescriptionKey: "docker CLI not found"]) }
        p.executableURL = URL(fileURLWithPath: docker)
        let root = runnerStore.cacheRoot()
        if let why = runnerStore.missingFolder(.linux) ?? RunnerCache.missingRoot(root) { throw NSError(domain: "runners", code: 6, userInfo: [NSLocalizedDescriptionKey: why]) }
        if let root {
            // Only the repo's own folder is created, never its parents: a missing drive must not become an empty folder.
            let folder = RunnerPin.cacheFolder(repo: repo, root: root)
            if !fm.fileExists(atPath: folder) { try fm.createDirectory(atPath: folder, withIntermediateDirectories: false) }
        }
        p.arguments = RunnerPin.dockerArguments(name: name, repo: repo, cacheRoot: root)
        p.environment = engineDockerEnvironment
        if let stdin { p.standardInput = stdin }
    case .macos where vm != nil:
        guard let vm, let host = machineHost() else { throw NSError(domain: "runners", code: 4, userInfo: [NSLocalizedDescriptionKey: "noodle-runner-vm not found next to noodle"]) }
        // The VM host makes and deletes the clone; end() removes it again in case the host was killed.
        let clone = RunnerVM.clones(of: vm.baseURL).appendingPathComponent(name, isDirectory: true)
        directory = clone
        p.executableURL = URL(fileURLWithPath: host)
        p.arguments = ["run", "--base", vm.base, "--clone", clone.path]
        p.environment = ["PATH": "/usr/bin:/bin"]
        if let stdin { p.standardInput = stdin }
    case .macos:
        recordToolchainsInBackground()
        let install = try macRunnerInstall()
        let dir = runnerStore.workDirectory.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: runnerStore.workDirectory, withIntermediateDirectories: true)
        // APFS clone: a fresh copy per job costs almost nothing, and deleting it leaves nothing behind.
        guard run("/bin/cp", ["-c", "-R", install.path, dir.path]).code == 0 else {
            throw NSError(domain: "runners", code: 5, userInfo: [NSLocalizedDescriptionKey: "cannot prepare a work folder"])
        }
        directory = dir
        p.executableURL = dir.appendingPathComponent("run.sh")
        p.currentDirectoryURL = dir
        // A clean environment: nothing the helper holds reaches the job, and HOME is a fresh folder, not yours.
        do {
            try fm.createDirectory(at: RunnerPin.macJobHome(dir), withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
        } catch {
            try? fm.removeItem(at: dir)
            throw error
        }
        p.environment = RunnerPin.macJobEnvironment(jobDirectory: dir, user: NSUserName(), path: macJobPath,
                                                    tmp: NSTemporaryDirectory(), jit: jit)
    }
    do { try p.run() } catch { try? directory.map(fm.removeItem(at:)); throw error }
    if let stdin {
        // The config goes over a pipe, not argv or the environment, so `ps` and `docker inspect` never show it.
        try? stdin.fileHandleForWriting.write(contentsOf: Data((jit + "\n").utf8))
        if vm == nil { try? stdin.fileHandleForWriting.close() }
    }
    let child = RunnerChild(name: name, repo: repo, kind: kind, process: p, directory: directory)
    if vm != nil { child.input = stdin }
    return child
}

/// `pid` and all its descendants, parents first. A macOS job's Runner.Listener, Runner.Worker and build tools are
/// children of run.sh in the helper's own process group, so killpg is no option.
private func processTree(_ pid: Int32) -> [Int32] {
    guard RunnerCleanRules.signalable(pid, ownPID: getpid()) else { return [] }
    let kids = runWithTimeout("/usr/bin/pgrep", ["-P", String(pid)], timeout: 5).out.split(whereSeparator: \.isNewline).compactMap { Int32($0) }
    return [pid] + kids.flatMap(processTree)
}

/// Ends every process working inside the work folder `name`. False, with a line in the helper log, when the
/// process list is unknown or one survived: the folder must stay then.
private func stopProcesses(inWorkFolder name: String, processes: [(pid: Int32, path: String)]?) -> Bool {
    guard let processes else { err("runners: kept work folder \(name): could not list running processes"); return false }
    let pids = RunnerCleanRules.pids(inWorkFolder: name, workDirectory: runnerStore.workDirectory.path, processes: processes)
    let tree = pids.flatMap(processTree)
    if tree.isEmpty || stopTree(tree) { return true }
    err("runners: kept work folder \(name): a process in it did not stop")
    return false
}

private func alive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

/// SIGTERM to every process, up to 10 s to exit, then SIGKILL. True when none is left.
private func stopTree(_ pids: [Int32], isRunning: () -> Bool = { false }) -> Bool {
    pids.forEach { kill($0, SIGTERM) }
    let until = RunnerClock.now() + 10
    while isRunning() || pids.contains(where: alive), RunnerClock.now() < until { Thread.sleep(forTimeInterval: 0.1) }
    let left = pids.filter(alive)
    left.forEach { kill($0, SIGKILL) }
    if !left.isEmpty { Thread.sleep(forTimeInterval: 0.2) }
    return !pids.contains(where: alive)
}

/// Stops the runner, removes its container and folder, and unregisters it so a runner that never took a job
/// does not linger offline on GitHub. `stopped: false` for the job limit, which is not a deliberate stop.
func end(_ child: RunnerChild, api: GitHubRunnersAPI, stopped: Bool = true) {
    guard !child.ended else { return }
    child.ended = true
    if child.process.isRunning {
        child.stopped = stopped
        let pid = child.process.processIdentifier
        if child.kind == .macos {
            _ = stopTree(processTree(pid)) { child.process.isRunning }
        } else {
            child.process.terminate()
            let until = RunnerClock.now() + 10
            while child.process.isRunning, RunnerClock.now() < until { Thread.sleep(forTimeInterval: 0.1) }
            if child.process.isRunning { kill(pid, SIGKILL); child.process.waitUntilExit() }
        }
    }
    if child.kind == .linux, ping(), let docker = which("docker") { _ = runWithTimeout(docker, ["rm", "-f", child.name], environment: engineDockerEnvironment, timeout: 20) }
    // run.sh may be gone while a build it started still works in the folder.
    if let dir = child.directory, stopProcesses(inWorkFolder: dir.lastPathComponent, processes: processWorkingDirectories()) {
        if !RunnerCleanRules.removeFolder(dir) { err("runners: could not delete work folder \(dir.lastPathComponent)") }
    }
    if let id = child.runnerID { let repo = child.repo; _ = try? blocking { await api.deleteRunner(repo, id: id) } }
}

/// Ends a runner that should be idle, without racing a job: GitHub deletes it first, and refuses (false) when it is
/// running a job, so the runner is left alone. A runner without a known id cannot be checked and stays.
func endUnused(_ child: RunnerChild, api: GitHubRunnersAPI) throws -> Bool {
    guard child.live, let id = child.runnerID else { return false }
    let repo = child.repo
    // Refused: it has a job, so it counts as busy for the rest of the tick (awake, cover).
    guard try blocking({ try await api.removeRunner(repo, id: id) }) else { child.idle = false; return false }
    child.runnerID = nil  // already gone on GitHub
    child.unused = true
    end(child, api: api)
    return true
}

/// Ends runners side by side, so `runners stop` is not waiting on one 10 s grace period after another.
func endAll(_ children: [RunnerChild], api: GitHubRunnersAPI) {
    DispatchQueue.concurrentPerform(iterations: children.count) { end(children[$0], api: api) }
}
