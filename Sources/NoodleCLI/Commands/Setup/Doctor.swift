import Foundation
import Darwin
import NoodleCore

// Distribution diagnostics: inspect host integration without starting the daemon or VM.
func cmdDoctor(_ args: [String]) {
    guard args.allSatisfy({ $0 == "--fix" || $0 == "--json" }) else { usageDie("usage: noodle doctor [--fix] [--json]") }
    let run = DoctorRun(fix: args.contains("--fix"), json: args.contains("--json"))
    run.checkLegacyAgent()
    run.checkAgent()
    run.checkContext()
    run.checkPluginLinks()
    run.checkCredentialHelpers()
    run.checkPathCopy()
    run.checkProxy()
    run.checkDisk()
    run.checkEngine()
    run.report()
}

/// The findings of one `noodle doctor` run, and what was repaired.
private final class DoctorRun {
    let fix: Bool
    let json: Bool
    let fm = FileManager.default
    var records: [(message: String, fixed: Bool, fix: String?)] = []
    var issues = 0
    var unresolved = 0
    var repairable = 0

    init(fix: Bool, json: Bool) {
        self.fix = fix
        self.json = json
    }

    func say(_ s: String) { if json { err(s) } else { out(s) } }

    /// `hint` is the next step for an issue Noodle will not repair itself.
    func issue(_ message: String, hint: String? = nil, repair: (() throws -> Void)? = nil) {
        issues += 1
        records.append((message, false, hint))
        note("issue: \(message)")
        if let hint { note("  fix: \(hint)") }
        if !fix, repair != nil { repairable += 1 }
        guard fix, let repair else { unresolved += 1; return }
        do {
            try repair(); records[records.count - 1].fixed = true; say("fixed: \(message)")
        } catch {
            unresolved += 1; err("could not repair: \(error.localizedDescription)")
        }
    }

    func report() {
        if issues == 0 {
            say("Noodle host integration is healthy")
        } else {
            say("\(issues) issue(s), \(unresolved) unresolved")
        }
        if repairable > 0 { say("Run `noodle doctor --fix` to repair what it can.") }
        if json { jsonOut(doctorJSON(issues: records, unresolved: unresolved, repairable: repairable)) }
        if unresolved > 0 { exit(1) }
    }

    private var canLaunchctl: Bool { launchctlAllowed || env["NOODLE_LAUNCHCTL"] != nil }

    func checkLegacyAgent() {
        let legacy = "dev.noodleapps.noodled"
        let legacyPlist = URL(fileURLWithPath: home).appendingPathComponent("Library/LaunchAgents/\(legacy).plist")
        if fm.fileExists(atPath: legacyPlist.path)
            || (canLaunchctl && setupLaunchctl(["print", "gui/\(uid)/\(legacy)"]).code == 0) {
            issue("legacy LaunchAgent \(legacy)") { try setupRemoveAgent(label: legacy) }
        }
    }

    /// Whether the LaunchAgent, on disk or as loaded, starts a Noodle engine that is no longer there.
    private func agentIsStale() -> Bool {
        // The engine set its agent aside when its app was gone, and the app is not back in that place.
        var staleAgent = !fm.fileExists(atPath: plistURL.path) && fm.fileExists(atPath: SetAsideAgent.file(for: plistURL).path)
        if fm.fileExists(atPath: plistURL.path) {
            let data = try? Data(contentsOf: plistURL)
            let plist = data.flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
            let program = (plist?["ProgramArguments"] as? [String])?.first ?? plist?["Program"] as? String
            staleAgent = program == nil || program != setupDaemonPath() || !fm.isExecutableFile(atPath: program ?? "")
        }
        if canLaunchctl {
            let loaded = setupLaunchctl(["print", launchdTarget])
            if loaded.code == 0,
               let line = loaded.out.split(separator: "\n").first(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("program = ") }) {
                let program = String(line.trimmingCharacters(in: .whitespaces).dropFirst("program = ".count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                staleAgent = staleAgent || program != setupDaemonPath() || !fm.isExecutableFile(atPath: program)
            }
        }
        return staleAgent
    }

    func checkAgent() {
        if agentIsStale() {
            issue("LaunchAgent points to a moved or missing Noodle engine") {
                guard self.fm.isExecutableFile(atPath: setupDaemonPath()) else {
                    throw DoctorFailure("reinstall Noodle before repairing its LaunchAgent")
                }
                let daemon = setupDaemonPath()
                try setupRemoveAgent(label: agentLabel)
                try setupWriteAgent(daemon: daemon)
                self.say("LaunchAgent rewritten; run `noodle start` when ready")
            }
        }
        let agent = NSDictionary(contentsOf: plistURL)
        if agent?["ProcessType"] as? String == "Background" {
            issue("LaunchAgent runs the engine at background priority") { try self.updateAgent() }
        } else if agent != nil, setupAgentLacksSocket {
            issue("docker commands do not start the engine; the next `noodle start` turns that on") { try self.updateAgent() }
        }
    }

    private func updateAgent() throws {
        try setupUpdateAgent()
        say("LaunchAgent updated; it takes effect at the next `noodle start`")
    }

    /// A repair that may have lost data keeps the damaged disk until the person has looked at what is there.
    func checkDisk() {
        for url in [paths.dataDisk, paths.workloadDisk].flatMap(DiskRepair.keptOriginals) {
            issue("the Linux disk was damaged and has been repaired; an earlier copy is kept at \(url.path)",
                  hint: "check your volumes and containers, then delete that file to free its space")
        }
    }

    /// Reports the SOCKS5 proxy Noodle's own traffic uses and proves it with a real handshake. The password is never printed.
    func checkProxy() {
        guard let route = ProxyResolver.current(environment: env) else {
            say("proxy: no SOCKS5 proxy (traffic goes direct or through the macOS web proxy)"); return
        }
        let target = (env["NOODLE_DOCTOR_PROXY_TARGET"] ?? "registry-1.docker.io:443").split(separator: ":")
        let host = String(target[0]), port = UInt16(target.last ?? "443") ?? 443
        do {
            close(try Socks5Client.connect(through: route.proxy, to: host, port: port))
            say("proxy: \(route.proxy) from \(route.source.rawValue); test connection to \(host):\(port) succeeded")
        } catch {
            issue("SOCKS5 proxy \(route.proxy) from \(route.source.rawValue) failed a test connection to \(host):\(port): \(error)",
                  hint: "check the proxy address and login in `noodle proxy`, the macOS Network settings or ALL_PROXY")
        }
    }

    func checkContext() {
        if let context = setupContext() {
            let endpoint = ((context["Endpoints"] as? [String: Any])?["docker"] as? [String: Any])?["Host"] as? String
            if !setupOwnsContext(context) {
                issue("Docker context noodle belongs to another installation; left unchanged", hint: doctorContextHint)
            } else if endpoint != "unix://\(socketPath)" {
                issue("Noodle Docker context has a stale socket endpoint") { try setupRepairContext() }
            }
        } else if setupContextFileExists() {
            issue("Docker context noodle metadata is unreadable; preserved", hint: doctorContextHint)
        } else {
            issue("Noodle Docker context is missing, so `docker --context noodle` fails") { try setupRepairContext() }
        }
    }

    func checkPluginLinks() {
        let pluginDir = dockerConfigDirectory.appendingPathComponent("cli-plugins", isDirectory: true)
        for name in (try? fm.contentsOfDirectory(atPath: pluginDir.path)) ?? [] {
            let link = pluginDir.appendingPathComponent(name)
            guard (try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil else { continue }
            guard !fm.fileExists(atPath: link.path) else { continue }
            if setupOwnedLink(link) {
                issue("dangling Noodle plugin link \(name)") { try self.fm.removeItem(at: link) }
            } else {
                issue("dangling foreign plugin link \(name); preserved", hint: "reinstall the tool that owns it, or remove \(link.path)")
            }
        }
    }

    func checkCredentialHelpers() {
        let configFile = dockerConfigDirectory.appendingPathComponent("config.json")
        let config = (try? Data(contentsOf: configFile)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        for helper in doctorMissingCredentialHelpers(config: config, path: env["PATH"] ?? "") {
            issue("Docker credential helper docker-credential-\(helper) is not on PATH, so docker pull, push and login fail",
                  hint: "install it, or remove \"\(helper)\" from credsStore and credHelpers in \(configFile.path)")
        }
    }

    func checkPathCopy() {
        let copies = doctorNoodleCopies(path: env["PATH"] ?? "")
        if let stale = doctorStaleFirstCopy(copies, running: version) {
            issue("`noodle` on PATH is \(stale.path) (\(stale.version)), older than Noodle \(stale.newest)",
                  hint: "run `noodle setup --no-use` from the current app, or remove \(stale.path)")
        }
    }

    func checkEngine() {
        if doctorDeadSocket() {
            issue("dead Noodle engine socket \(socketPath)") {
                // Recheck immediately before unlinking; a concurrently started daemon wins.
                if doctorDeadSocket() { try self.fm.removeItem(atPath: socketPath) }
            }
        }
        if let response = httpGet("/version"), response.status == 200,
           let object = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any],
           let daemonVersion = object["Version"] as? String, daemonVersion != version {
            issue("engine version \(daemonVersion) differs from CLI \(version); restart required") {
                let daemon = setupDaemonPath()
                guard self.fm.isExecutableFile(atPath: daemon) else { throw DoctorFailure("reinstall Noodle before repairing its LaunchAgent") }
                try setupRemoveAgent(label: agentLabel)
                try setupWriteAgent(daemon: daemon)
                guard waitFor({ !ping() }, seconds: 3) else {
                    throw DoctorFailure("Noodle engine is running outside the Noodle LaunchAgent; stop it before restarting")
                }
                if doctorDeadSocket() { try self.fm.removeItem(atPath: socketPath) }
                self.say("Old Noodle engine stopped; run `noodle start` when ready")
            }
        }
    }
}

private let doctorContextHint = "remove it with `docker context rm -f noodle`, then run `noodle setup`"

/// Helpers named by Docker's `credsStore` and `credHelpers` that no PATH folder holds. The docker CLI searches only PATH.
func doctorMissingCredentialHelpers(config: [String: Any], path: String) -> [String] {
    var names = Set((config["credHelpers"] as? [String: String] ?? [:]).values)
    if let store = config["credsStore"] as? String { names.insert(store) }
    let folders = path.split(separator: ":")
    return names.filter { name in
        !name.isEmpty && !folders.contains { FileManager.default.isExecutableFile(atPath: "\($0)/docker-credential-\(name)") }
    }.sorted()
}

/// Each distinct `noodle` executable on PATH, in PATH order, with the version it reports.
private func doctorNoodleCopies(path: String) -> [(path: String, version: String)] {
    var seen = Set<String>()
    return path.split(separator: ":").compactMap { folder in
        let file = "\(folder)/noodle"
        let real = URL(fileURLWithPath: file).resolvingSymlinksInPath().path
        guard FileManager.default.isExecutableFile(atPath: file), seen.insert(real).inserted else { return nil }
        let result = runWithTimeout(file, ["version", "--json"], timeout: 5)
        let object = try? JSONSerialization.jsonObject(with: Data(result.out.utf8)) as? [String: Any]
        return (file, object?["version"] as? String ?? "unknown")
    }
}

/// The copy a plain `noodle` runs, when another copy on PATH or the running CLI is newer.
func doctorStaleFirstCopy(_ copies: [(path: String, version: String)], running: String)
    -> (path: String, version: String, newest: String)? {
    guard let first = copies.first else { return nil }
    let newer = { (a: String, b: String) in a.compare(b, options: .numeric) == .orderedDescending }
    let newest = (copies.map(\.version) + [running]).filter { $0 != "unknown" }.max { newer($1, $0) } ?? running
    // A copy that cannot report a version may be another tool named noodle; leave it alone.
    return first.version != "unknown" && newer(newest, first.version) ? (first.path, first.version, newest) : nil
}

private struct DoctorFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private func doctorDeadSocket() -> Bool {
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: socketPath),
          attributes[.type] as? FileAttributeType == .typeSocket,
          !SleepingEngine.wouldStart(socket: socketPath, agent: plistURL) else { return false }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    return DockerHTTP.connect(fd, path: socketPath) == false && errno == ECONNREFUSED
}
