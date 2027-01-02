import Foundation
import NoodleCore
import NoodleRunners

// noodle runners list, pause, resume and cache: repo list edits and disk use. Only the CLI writes; the app reads.

func runnersList(json: Bool = false) {
    let repos: [RunnerRepo]
    do { repos = try runnerStore.loadRepos() } catch { die(error.localizedDescription) }
    if json {
        let state = runnerStore.state(), on = runnerStore.helperActive()
        jsonOut(runnersListJSON(repos.map { r in
            RunnerRepoRow(repo: r.repo, kinds: r.kinds.map(\.rawValue).joined(separator: "+"),
                          mode: !r.isEnabled ? "paused" : on ? "on" : "off",
                          lastJob: state.lastJobs[r.repo].map { ($0.name, $0.conclusion, $0.url) })
        }, hold: on ? state.hold : nil, startFailures: on ? RunnerStartFailure.active(state.startFailures) : []))
        return
    }
    guard !repos.isEmpty else { out("No repos. Add one with `noodle runners add <owner/repo>`."); return }
    let state = runnerStore.state(), on = runnerStore.helperActive()
    if on, let hold = state.hold { out(hold) }
    if on { for f in RunnerStartFailure.active(state.startFailures) { out(f.line(logDirectory: runnerStore.logDirectory)) } }
    for r in repos {
        let last = state.lastJobs[r.repo].map { "\($0.name) \($0.conclusion ?? "ran") \($0.url)" } ?? "none"
        let mode = !r.isEnabled ? "paused" : on ? "on" : "off"
        out("\(r.repo)  \(r.kinds.map(\.rawValue).joined(separator: "+"))  \(mode)  last job: \(last)")
    }
}

func runnersSetEnabled(_ repo: String, _ enabled: Bool) {
    let stored: String?
    do {
        stored = try runnerStore.updateRepos { repos in
            guard let i = repos.firstIndex(where: { $0.repo.lowercased() == repo.lowercased() }) else { return nil }
            repos[i].enabled = enabled ? nil : false
            return repos[i].repo
        }
    } catch { die(error is RunnerStoreError ? error.localizedDescription : "cannot save: " + error.localizedDescription) }
    guard let stored else { die("\(repo) is not in the list") }
    // A paused repo keeps a job already running; it just gets no new runners.
    out(enabled ? "Resumed \(stored)" : "Paused \(stored). A job already running finishes.")
}

/// Removes a repo's cache: its folder under `noodle runners cache path`, and its volume through the docker CLI.
/// Nil on success, else the error text.
func runnersRemoveCache(_ repo: String) -> String? {
    if let root = runnerStore.cacheRoot() {
        let folder = RunnerPin.cacheFolder(repo: repo, root: root)
        if FileManager.default.fileExists(atPath: folder) {
            do { try FileManager.default.removeItem(atPath: folder) } catch { return error.localizedDescription }
        }
    }
    guard let docker = which("docker") else { return "docker CLI not found" }
    let errors = Pipe()
    let r = runWithTimeout(docker, ["volume", "rm", RunnerCache.volume(repo: repo)], environment: engineDockerEnvironment, timeout: 20,
                   errorOutput: errors.fileHandleForWriting)
    try? errors.fileHandleForWriting.close()
    let text = String(decoding: errors.fileHandleForReading.availableData, as: UTF8.self)
    // With a cache folder the repo may never have had a volume.
    if runnerStore.cacheRoot() != nil, text.contains("no such volume") { return nil }
    return r.code == 0 ? nil : text.trimmingCharacters(in: .whitespacesAndNewlines)
}

func runnersCacheClear(_ repo: String) {
    guard ping() else { engineDownDie("the Noodle engine is not running. Run `noodle start` first.") }
    // Checked last, right before the removal: a job may start while the engine is asked.
    if let why = RunnerCache.clearRefusal(repo: repo, state: runnerStore.state(), helperActive: runnerStore.helperActive()) { die(why) }
    if let error = runnersRemoveCache(repo) { die("cannot clear \(repo): \(error)") }
    out("Cleared the cache of \(repo)")
}

/// Runner cache volumes from the engine's `/system/df`, or nil when it did not answer. A missing or negative size is unknown.
func runnerCacheVolumes() -> [(name: String, repo: String?, bytes: Int64?)]? {
    guard let df = httpGet("/system/df", timeoutSeconds: 60), df.status == 200 else { return nil }
    let o = (try? JSONSerialization.jsonObject(with: df.body)) as? [String: Any]
    return (o?["Volumes"] as? [[String: Any]] ?? []).compactMap { v in
        guard let name = v["Name"] as? String, name.hasPrefix(RunnerCache.prefix) else { return nil }
        let size = ((v["UsageData"] as? [String: Any])?["Size"] as? NSNumber)?.int64Value
        return (name, RunnerCache.repo(fromVolume: name), size.flatMap { $0 < 0 ? nil : $0 })
    }
}

private func cacheReport() -> RunnerCacheReport {
    let found = ping() ? runnerCacheVolumes() : nil
    var volumes = (found ?? []).map { RunnerCacheReport.Volume(repo: $0.repo, volume: $0.name, bytes: $0.bytes) }
    let root = runnerStore.cacheRoot()
    if let root {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
        for name in names.sorted() where !name.hasPrefix(".") {
            let folder = root + "/" + name
            volumes.append(.init(repo: RunnerCache.repo(fromVolume: RunnerCache.prefix + name), volume: folder,
                                 bytes: RunnerStore.diskBytes(URL(fileURLWithPath: folder))))
        }
    }
    return RunnerCacheReport(engine: found != nil, volumes: volumes,
                             installBytes: runnerStore.installDirectories.reduce(0) { $0 + RunnerStore.diskBytes($1) },
                             logsBytes: RunnerStore.diskBytes(runnerStore.logDirectory), path: root, folder: runnerStore.folder())
}

/// `noodle runners cache path [<folder> | --reset]`: where Linux jobs keep their per-repo caches.
func runnersCachePath(_ args: [String]) {
    switch args {
    case []:
        out(runnerStore.cacheRoot() ?? "Inside Noodle's disk (the default)")
    case ["--reset"]:
        do { try runnerStore.setCacheRoot(nil) } catch { die("cannot save: " + error.localizedDescription) }
        out(runnerStore.cacheRoot().map { "New Linux caches go to \($0), in the runner folder. Folders already in the old location were left there." }
            ?? "Runner caches stay inside Noodle's disk again. Folders already in the old location were left there.")
    case let one where one.count == 1 && !one[0].hasPrefix("-"):
        let path: String
        do { path = try VMSettings.canonicalDirectory(one[0]) } catch { die("choose an existing absolute folder: \(one[0])", code: 2) }
        // A drive's top folder stays behind empty when it unmounts, so caches would land on the boot disk.
        if (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isVolumeKey]))?.isVolume == true {
            die("choose a folder inside \(path), not the top of the drive", code: 2)
        }
        do { try runnerStore.setCacheRoot(path) } catch { die("cannot save: " + error.localizedDescription) }
        out("Linux jobs keep their caches in \(path), one folder per repo. While it is missing (its drive not mounted) Linux jobs wait.")
        out("Caches already inside Noodle's disk stay there; clear one with `noodle runners cache clear <owner/repo>`.")
    default:
        die(runnersUsage, code: 2)
    }
}

/// `noodle runners folder [<folder> | --reset]`: where macOS job folders, GitHub's runner and the Linux caches are kept.
func runnersFolder(_ args: [String]) {
    guard let choice = args.first else { out(runnerStore.folder() ?? "\(runnerStore.directory.path) (the default)"); return }
    guard args.count == 1, choice == "--reset" || !choice.hasPrefix("-") else { die(runnersUsage, code: 2) }
    var target: String?
    if choice != "--reset" {
        let chosen: String
        do { chosen = try VMSettings.canonicalDirectory(choice) } catch { die("choose an existing absolute folder: \(choice)", code: 2) }
        // A drive's top folder stays behind empty when it unmounts, so Noodle never works there directly.
        target = RunnerStore.folder(in: chosen)
    }
    // Both held until this command exits, so Runners cannot start a job while its folder moves. With its login item still
    // there, launchd could start the helper now, find the lock taken and leave Runners off for good.
    guard runnerStore.acquireFolderLock() != nil else { die("another command is changing the runner folder") }
    guard !FileManager.default.fileExists(atPath: runnersAgentPlist.path), runnerStore.acquireLock() != nil else { die("turn Runners off first: run `noodle runners stop`, then try again") }
    if let why = leftoverJobFolders() { die(why) }
    do { try runnerStore.setFolder(target) } catch { die("cannot use that folder: " + error.localizedDescription) }
    guard let target else {
        out("Jobs keep their files on this Mac again. Caches in the old folder were left there.")
        return
    }
    out("Jobs keep their files in \(target). While it is missing (its drive not mounted) jobs wait.")
    out("Caches already inside Noodle's disk stay there; clear one with `noodle runners cache clear <owner/repo>`.")
}

/// Deletes job folders a finished or crashed job left behind. Nil when none is left, else why one must stay.
private func leftoverJobFolders() -> String? {
    let fm = FileManager.default
    let left = (try? fm.contentsOfDirectory(at: runnerStore.workDirectory, includingPropertiesForKeys: nil)) ?? []
    guard !left.isEmpty, runnerStore.folderReady else { return nil }
    guard let processes = processWorkingDirectories() else { return "could not list running processes, so a job may still be running. Try again." }
    for url in left {
        let name = url.lastPathComponent
        guard RunnerCleanRules.pids(inWorkFolder: name, workDirectory: runnerStore.workDirectory.path, processes: processes).isEmpty else {
            return "a job is still running in \(name). Try again when it ends."
        }
        guard RunnerCleanRules.removeFolder(url) else { return "could not delete the old job folder \(url.path)" }
    }
    return nil
}

func runnersCache(json: Bool) {
    let report = cacheReport()
    if json {
        // Pretty-printed on purpose: tests/runners.sh matches `"engine" : false`.
        out(jsonLine(encodableJSON(report), pretty: true))
        return
    }
    func size(_ b: Int64?) -> String { b.map(RunnerStore.sizeText) ?? "unknown" }
    if let path = report.path {
        out("Location  \(path)" + (RunnerCache.missingRoot(path) != nil ? "  (missing: is its drive connected?)" : ""))
    }
    if !report.engine {
        out("The Noodle engine is not running, so cache volumes are not listed. Run `noodle start`.")
    } else if report.volumes.isEmpty {
        out("No cache volumes yet.")
    }
    for v in report.volumes { out("\(v.repo ?? v.volume)  \(size(v.bytes))  \(v.volume)") }
    out("macOS runner install  \(size(report.installBytes))")
    out("Logs  \(size(report.logsBytes))")
}
