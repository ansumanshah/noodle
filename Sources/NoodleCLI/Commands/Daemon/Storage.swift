import Darwin
import Foundation
import NoodleCore
import Synchronization

private let storageUsageLine = "usage: noodle storage show [--json] | noodle storage move <folder>"

/// `noodle storage`: what uses the data folder, and moving that folder to another disk.
func cmdStorage(_ args: [String]) {
    switch args.first {
    case "show" where args.dropFirst().allSatisfy({ $0 == "--json" }): storageShow(json: args.contains("--json"))
    case "move" where args.count == 2: storageMove(args[1])
    default: usageDie(storageUsageLine)
    }
}

private func storageShow(json: Bool) {
    var usage: StorageUsage?
    if let reply = httpGet("/noodle/storage", timeoutSeconds: 120), reply.status == 200 {
        usage = try? JSONDecoder().decode(StorageUsage.self, from: reply.body)
    }
    if json {
        var doc: [String: Any] = ["schemaVersion": 1, "location": paths.root.path]
        if let usage {
            doc["totalBytes"] = usage.total; doc["reclaimableBytes"] = usage.reclaimable
            doc["segments"] = Dictionary(uniqueKeysWithValues: usage.segments.map { ($0.kind.rawValue, $0.bytes) })
        }
        return jsonOut(doc)
    }
    out("Data folder: \(paths.root.path)")
    guard let usage else { return out("Start Noodle to see what uses it.") }
    let mib = { (n: Int64) in "\(n >> 20) MiB" }
    out("Total: \(mib(usage.total))")
    for s in usage.segments where s.bytes > 0 { out("  \(s.kind.rawValue): \(mib(s.bytes))") }
    if usage.reclaimable > 0 { out("Clean up can free \(mib(usage.reclaimable)): docker system prune, then noodle disk reclaim") }
}

private func storageMove(_ folder: String) {
    guard env["NOODLE_HOME"]?.isEmpty != false else { die("NOODLE_HOME is set, so the data folder is chosen by it. Change NOODLE_HOME instead.") }
    guard openApps().isEmpty else { die("Quit the Noodle app first, or use Move… in its Settings > Resources.") }
    let expanded = (folder as NSString).expandingTildeInPath
    let target = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded, isDirectory: true)
        : URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(expanded, isDirectory: true)
    let wasSetUp = FileManager.default.fileExists(atPath: setupReceiptURL.path)
    var move = DataFolderMove(source: paths.root, target: target, locationFile: DataLocation.file(), control: CLIEngineControl())
    move.progress = { out($0) }
    // Ctrl-C, a closed terminal or a TERM stops the copy at the next file, and the move undoes itself.
    let signals = StopSignals { _ in DataFolderCopy.cancelled.store(true, ordering: .relaxed) }
    do { try move.run() } catch { die(error.localizedDescription) }
    signals.cancel()
    // The Docker context and CLI plugin links name paths inside the data folder: point them at the new one.
    LazyToolPlugin.retargetLinks(receiptFile: move.target.appendingPathComponent("setup.json"), from: paths.root, to: move.target)
    let moved = NoodlePaths(root: move.target)
    if FileManager.default.fileExists(atPath: ComposeErrors.file(moved).path) { _ = try? ComposeErrors.linkTarget("docker-compose", paths: moved) }
    if wasSetUp {
        let r = run(CLIEngineControl.noodle, ["setup", "--no-use", "--no-start"])
        if r.code != 0 { err("warning: could not update the Docker context; run `noodle setup`: \(r.out)") }
    }
    out("Moved. Noodle's data folder is now \(move.target.path)")
}

/// Noodle apps other than the one that started this command. An open app keeps saving chats to the old folder; the app's
/// own Move… pauses them and runs this command itself. `-a` also finds the app this terminal runs in.
private func openApps() -> [Int32] {
    guard env["NOODLE_LOCATION_FILE"]?.isEmpty != false else { return [] }   // tests move their own folder
    return run("/usr/bin/pgrep", ["-a", "-x", "-U", String(getuid()), "Noodle"]).out
        .split(whereSeparator: \.isNewline).compactMap { Int32($0) }.filter { $0 != getppid() }
}

/// Stops and starts the engine through this CLI, so the new process reads the stored location afresh.
struct CLIEngineControl: EngineControl {
    static var noodle: String { selfDirectory() + "/" + URL(fileURLWithPath: CommandLine.arguments[0]).lastPathComponent }

    func stop() throws {
        let r = run(Self.noodle, ["stop"])
        guard r.code == 0 else { throw CLIError("cannot stop Noodle: \(r.out)") }
        try holdEngine()
    }

    func start() throws {
        let r = run(Self.noodle, ["start"])
        guard r.code == 0 else { throw CLIError("cannot start Noodle: \(r.out)") }
    }

    /// The engine's and the runner helper's LaunchAgents keep log paths (and `NOODLE_HOME`) inside the data folder.
    func repoint(from old: URL, to new: URL) throws {
        for plist in [plistURL, SetAsideAgent.file(for: plistURL), runnersAgentPlist] { try DataLocation.repointAgent(plist, from: old, to: new) }
        if EngineLogin.owned { try DataLocation.repointAgent(EngineLogin.file, from: old, to: new) }
        // launchd keeps the copy it loaded: unload the stopped engine's agent so `noodle start` loads the new file.
        if launchdLoaded() { _ = run("/bin/launchctl", ["bootout", launchdTarget]) }
    }

    /// Any process with a file open under the folder: Linux machines, model servers, runner VMs. The VM's own helper
    /// can take a few seconds to let go of the disk after the engine stops, so this waits up to 15 s for it.
    func othersUsing(_ folder: URL) -> [Int32] {
        let lsof = which("lsof") ?? "/usr/sbin/lsof"
        var pids: [Int32] = []
        _ = waitFor({
            pids = run(lsof, ["-t", "+D", folder.path]).out.split(separator: "\n").compactMap { Int32($0) }.filter { $0 != getpid() }
            pids += openApps()   // one opened during the copy
            return pids.isEmpty
        }, seconds: 15)
        return pids
    }
}
