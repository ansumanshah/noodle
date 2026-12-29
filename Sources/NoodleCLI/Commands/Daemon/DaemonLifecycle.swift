import Foundation
import NoodleCore

func ping() -> Bool { httpGet("/_ping")?.status == 200 }

func waitFor(_ cond: () -> Bool, seconds: Double) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if cond() { return true }
        Thread.sleep(forTimeInterval: 0.1)
    }
    return cond()
}

// MARK: launchd

let uid = getuid()
let launchdTarget = "gui/\(uid)/\(agentLabel)"
/// Whether launchd runs this home folder's agent. Another home's CLI has the same label, and must leave that engine alone.
func launchdLoaded() -> Bool {
    guard launchctlAllowed else { return false }
    let job = run("/bin/launchctl", ["print", launchdTarget])
    return job.code == 0 && job.out.contains(plistURL.path)
}
/// Hands the agent to launchd, which from then on holds the Docker socket and starts the engine when something connects to it.
func loadAgent() {
    guard launchctlAllowed, FileManager.default.fileExists(atPath: plistURL.path) else { return }
    do { _ = try setupUpdateAgent() } catch { err("warning: cannot update the LaunchAgent: \(error.localizedDescription)") }
    if SleepingEngine.isRunning(runDirectory: paths.runDir) { return }  // it keeps the socket it has
    if let held = SleepingEngine.heldSocket(agent: plistURL) {
        do { try paths.ensureDirectories(); try SleepingEngine.link(paths.socket, to: held) } catch { err("warning: \(error.localizedDescription)") }
        if launchdHoldsSocket() { return }
    }
    // A copy from before the agent changed, or one whose socket file is gone.
    setupUnloadAgent()
    let r = run("/bin/launchctl", ["bootstrap", "gui/\(uid)", plistURL.path])
    if r.code != 0 && !launchdLoaded() { err("warning: launchctl bootstrap failed: \(r.out)") }
}

/// Whether a docker command would start the engine: the loaded copy of the agent holds the socket, and `run/docker.sock` leads there.
func launchdHoldsSocket() -> Bool {
    guard launchctlAllowed, let held = SleepingEngine.heldSocket(agent: plistURL), FileManager.default.fileExists(atPath: held),
          (try? FileManager.default.destinationOfSymbolicLink(atPath: socketPath)) == held else { return false }
    let loaded = run("/bin/launchctl", ["print", launchdTarget])
    return loaded.code == 0 && loaded.out.contains(held)
}

/// Keeps docker commands from starting a stopped engine while its files are replaced or copied. `loadAgent` ends it.
func holdEngine() throws {
    setupUnloadAgent()  // also ends an engine that a client started since the stop
    guard waitFor({ !SleepingEngine.isRunning(runDirectory: paths.runDir) }, seconds: 25) else { throw CLIError("the engine did not stop") }
}

func cmdStart() {
    if let problem = paths.locationProblem { die(problem) }
    if ping() { out("Already running"); return }
    if FileManager.default.fileExists(atPath: plistURL.path), launchctlAllowed {
        loadAgent()
        // As a docker command does. An engine that launchd starts with nobody connected exits again, and launchd needs a moment
        // to set the socket up after it loads the agent.
        var client: Int32 = -1
        defer { close(client) }
        let asked = SleepingEngine.heldSocket(agent: plistURL) != nil && waitFor({
            close(client)
            client = socket(AF_UNIX, SOCK_STREAM, 0)
            return DockerHTTP.connect(client, path: socketPath) == true
        }, seconds: 5)
        if !asked {
            let k = run("/bin/launchctl", ["kickstart", launchdTarget])
            if k.code != 0 { err("warning: launchctl kickstart failed: \(k.out)") }
        }
    } else {
        let exe = noodledPath()
        guard FileManager.default.isExecutableFile(atPath: exe) else { die("Noodle engine executable not found at \(exe)") }
        do { try paths.ensureDirectories() } catch { die(error.localizedDescription) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.standardInput = FileHandle.nullDevice
        let log = paths.root.appendingPathComponent("noodled.log")
        guard FileManager.default.createFile(atPath: log.path, contents: nil) else { die("cannot create \(log.path)") }
        p.standardOutput = try? FileHandle(forWritingTo: log)
        p.standardError = p.standardOutput
        do { try p.run() } catch { die("cannot launch the Noodle engine: \(error.localizedDescription)") }
        out("Started the Noodle engine directly (no LaunchAgent; run `noodle setup` to install one)")
    }
    if waitFor(ping, seconds: 20) { out("Running"); return }
    let log = LogComponent.engine.file(in: paths)
    let hint = FileManager.default.isReadableFile(atPath: log.path) ? "See \(log.path)"
        : "Check that Noodle can access \(paths.root.path), including any macOS disk access prompt, then run `noodle start`."
    die("Noodle engine did not answer on \(socketPath) within 20s. \(hint)")
}

func daemonPIDs() -> [Int32] {
    // By the lock it holds: a socket that launchd made has another name in the kernel.
    let held = [paths.runDir.appendingPathComponent("noodled.lock").path, socketPath].filter(FileManager.default.fileExists)
    guard let lsof = which("lsof"), !held.isEmpty else { return [] }
    let r = run(lsof, ["-t"] + held)
    return r.out.split(separator: "\n").compactMap { Int32($0) }.filter { pid in
        run("/bin/ps", ["-p", String(pid), "-o", "comm="]).out.hasSuffix("noodled")
    }
}

func cmdStop() {
    guard ping() || !daemonPIDs().isEmpty else { out("Already stopped"); return }
    if launchdLoaded() {
        let r = run("/bin/launchctl", ["kill", "SIGTERM", launchdTarget])
        if r.code != 0 { err("warning: launchctl kill failed: \(r.out)") }
    }
    if ping() {
        let pids = daemonPIDs()
        if pids.isEmpty { die("cannot find the Noodle engine process to stop") }
        for p in pids { kill(p, SIGTERM) }
    }
    // The lock goes when the process ends. Until then a docker command would be turned away instead of starting a new engine.
    if waitFor({ !SleepingEngine.isRunning(runDirectory: paths.runDir) && !ping() }, seconds: 25) {
        out(launchdHoldsSocket() ? "Stopped. The next docker command starts it again." : "Stopped")
    } else { die("Noodle engine is still running after 25s") }
}
