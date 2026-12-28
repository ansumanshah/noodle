import Foundation

// MARK: start, stop

private func tail(_ url: URL) -> String {
    ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").suffix(8).joined(separator: "\n")
}

func machineStart(name: String) {
    let (dir, saved) = loadMachine(name)
    var cfg = saved
    if cfg.setup == .needsIdentity {
        holdFirstStart(dir)
        cfg = loadMachine(name).cfg   // the first start waited for may have finished it
    }
    waitForMachineCommand(dir)
    let seeded = FileManager.default.fileExists(atPath: dir.appendingPathComponent("seed.tar").path)
    switch machineStartStep(cfg.setup, seeded: seeded, running: helperPID(dir) != nil) {
    case .alreadyRunning: out("\(name) is already running"); return
    case .refuse: die("machine \(name) was not set up completely. Delete it and create it again.")
    case .boot: bootMachine(dir, cfg, systemd: cfg.setup == .complete && cfg.systemd == true)
    case .giveIdentity(let stopFirst):
        if stopFirst { _ = powerOff(dir, seconds: 15) }
        giveIdentity(dir, &cfg)
    }
    out("Started \(name)")
}

/// Starts the helper and waits until the guest answers.
func bootMachine(_ dir: URL, _ cfg: MachineConfig, systemd: Bool) {
    let selfDir = selfDirectory()
    let helper = [selfDir + "/noodle-machine", URL(fileURLWithPath: selfDir).deletingLastPathComponent().appendingPathComponent("MacOS/noodle-machine").path]
        .first { FileManager.default.isExecutableFile(atPath: $0) } ?! die("noodle-machine not found next to noodle")
    // Resolve from the real executable too: the installed CLI may be a symlink
    // outside the app, while boot resources live beside Contents/Helpers.
    let bundledResources = URL(fileURLWithPath: selfDir).deletingLastPathComponent()
        .appendingPathComponent("Resources", isDirectory: true)
    func boot(_ file: String) -> String? {
        [paths.bootDir, paths.resourcesDirectory, bundledResources].compactMap { $0?.appendingPathComponent(file).path }.first { FileManager.default.fileExists(atPath: $0) }
    }
    guard let kernel = boot("vmlinux"), let initramfs = boot("machine-initramfs.cpio.gz") else { die("machine boot files are missing (vmlinux, " +
        "machine-initramfs.cpio.gz). Run `just resources`.") }
    var argv = [helper, "run", "--dir", dir.path, "--kernel", kernel, "--initramfs", initramfs, "--cpus", String(cfg.cpus), "--memory", String(cfg.memoryMiB),
                "--user", cfg.user, "--uid", String(cfg.uid), "--host", cfg.name]
    if let share = cfg.share { argv += ["--share", share] }
    if cfg.setup == .incomplete { argv.append("--seed") }
    if systemd { argv.append("--systemd") }
    let log = dir.appendingPathComponent("helper.log")
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 1, log.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
    posix_spawn_file_actions_adddup2(&actions, 1, 2)
    var attr: posix_spawnattr_t?
    posix_spawnattr_init(&attr)
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))   // survives this terminal and its Ctrl-C
    var pid: pid_t = 0
    let cargs = argv.map { strdup($0) } + [nil]
    let rc = posix_spawn(&pid, helper, &actions, &attr, cargs, environ)
    guard rc == 0 else { die("cannot start noodle-machine: \(String(cString: strerror(rc)))") }
    // The helper takes the lock a moment after it starts; only then can the guest be probed.
    var exited = false
    var status: Int32 = 0
    let ready = waitFor({
        if waitpid(pid, &status, WNOHANG) == pid { exited = true; return true }
        guard helperPID(dir) != nil else { return false }
        var probe = MachineRequest(); probe.args = ["true"]
        return runMachineSession(socket: sock(dir), request: probe, forwardInput: false) == 0
    }, seconds: 120)
    if exited || !ready || helperPID(dir) == nil {
        die("machine \(cfg.name) did not start. \(tail(log))\n\(tail(dir.appendingPathComponent("console.log")))")
    }
}

/// systemd stops its units first, which may take its own 90 second limit.
func shutdownSeconds(_ cfg: MachineConfig) -> Double { cfg.setup == .complete && cfg.systemd == true ? 90 : 15 }

func machineStop(name: String) {
    let (dir, cfg) = loadMachine(name)
    waitForMachineCommand(dir)
    if helperPID(dir) == nil { out("\(name) is already stopped"); return }
    if !powerOff(dir, seconds: shutdownSeconds(cfg)), cfg.setup == .complete && cfg.systemd == true {
        die("machine \(name) did not shut down cleanly; forced the VM to stop. See console.log and the VM process log (helper.log) in \(dir.path).")
    }
    out("Stopped \(name)")
}

func machineDelete(_ args: [String]) {
    let names = args.filter { !yesFlags.contains($0) }
    guard names.count == 1, let name = names.first, !name.hasPrefix("-"),
          args.count == (hasYes(args) ? 2 : 1) else {
        die("usage: noodle machine delete NAME [--yes]", code: 2)
    }
    let (dir, _) = loadMachine(name)
    let count = MachineSnapshots(machine: dir).list().count
    let snapshots = count == 0 ? "" : count == 1 ? ", its snapshot" : ", its \(count) snapshots"
    confirmMachine(args, without: "deleting \(name) removes its disk\(snapshots) and everything in its home.",
                   question: "Delete machine \(name)\(snapshots) and all its data?", declined: "not deleted")
    waitForMachineCommand(dir)
    if helperPID(dir) != nil { machineStop(name: name) }
    do { try holdingMachineOff(dir) { try FileManager.default.removeItem(at: dir) } } catch { die("cannot remove \(dir.path): \(error)") }
    if ((try? FileManager.default.contentsOfDirectory(atPath: machinesRoot.path)) ?? []).isEmpty { try? FileManager.default.removeItem(at: machinesRoot) }
    out("Deleted \(name)")
}
