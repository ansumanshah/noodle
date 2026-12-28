import Darwin
import Foundation
import NoodleAgent
import NoodleCore

private let tryUsage = "usage: noodle try [folder] [-f FILE] [--from SOURCE] [--timeout SECONDS] [--yes] [--json]"

private struct TryOptions {
    var folder = FileManager.default.currentDirectoryPath
    var files: [String] = []
    var from: String?
    var timeout = 120.0
    var yes = false, json = false

    init(_ args: [String]) {
        var rest = args[...], folderGiven = false
        func value(_ flag: String) -> String {
            guard let value = rest.popFirst(), !value.isEmpty else { usageDie("\(flag) needs a value. " + tryUsage) }
            return value
        }
        while let arg = rest.popFirst() {
            switch arg {
            case "-f", "--file": files.append(URL(fileURLWithPath: value(arg)).path)
            case "--from": from = value(arg)
            case "--timeout":
                guard let seconds = Double(value(arg)), (10...3600).contains(seconds) else { usageDie("--timeout takes 10 to 3600 seconds") }
                timeout = seconds
            case "--yes", "-y": yes = true
            case "--json": json = true
            default:
                guard !arg.hasPrefix("-"), !folderGiven else { usageDie(tryUsage) }
                (folder, folderGiven) = (arg, true)
            }
        }
        // Links stay as typed: Compose names the project after them.
        folder = URL(fileURLWithPath: folder, isDirectory: true).standardizedFileURL.path
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder), isFolder.boolValue else { usageDie("no folder at \(folder). " + tryUsage) }
    }
}

/// `noodle try`: starts a copy of a Compose project on Noodle, compares each service with the engine it runs on now,
/// and removes the copy. The project's own containers, volumes and files are never touched.
func cmdTry(_ args: [String]) {
    let options = TryOptions(args)
    guard let docker = which("docker") else { die("noodle try needs the docker command. `noodle setup` can install it.") }
    guard httpGet("/_ping")?.status == 200 else { engineDownDie() }
    let cancellation = ImportCancellation()
    let signals = StopSignals { _ in cancellation.cancel() }
    defer { signals.restore() }
    TryFolder.removeLeftovers()
    let trial = TrialRun(docker: docker, cancellation: cancellation, quiet: options.json)
    do {
        var project = try trial.read(from: options.folder, files: options.files)
        let source = try otherEngine(running: trial.originalName, from: options.from, cancellation: cancellation)
        guard try options.yes || agrees(trial.originalName, notes: project.notes, cancellation: cancellation) else {
            let clean = trial.remove()
            if !clean { sayRemoved(clean) }
            exit(clean ? 0 : 1)
        }
        let errors = try trial.start(&project, timeout: options.timeout, source: source?.name)
        let here = try trial.settle(timeout: options.timeout)
        // Read again: a service that was still starting there has had the same time by now.
        let there = source.map { (try? serviceStates($0.engine, project: trial.originalName)) ?? $0.states }
        let rows = project.services.map { service in
            TryRow(service: service, there: there?[service], here: here[service] ?? .missing, limited: project.limited.contains(service),
                   error: errors[service], logs: trial.logs(service, here[service]))
        }
        trial.finishProgress()
        report(rows, project: trial.originalName, source: source?.name, notes: project.notes, json: options.json)
        fflush(stdout)   // the report comes before the line below in a file or a pipe too
        let clean = trial.remove()
        sayRemoved(clean)
        exit(clean && rows.allSatisfy(\.verdict.isGood) ? 0 : 1)
    } catch {
        let clean = trial.remove()
        if trial.started || !clean { sayRemoved(clean) }
        if let error = error as? ImportError, error.exitCode == ExitCode.usage { usageDie(error.message) }
        die(cancellation.isCancelled ? "stopped" : "\(error)", code: cancellation.isCancelled ? 130 : 1)
    }
}

private func sayRemoved(_ clean: Bool) {
    err(clean ? "The copy is removed. Downloaded images stay, so the next start is quicker."
        : "Some of the copy is left, because the engine did not remove it. The next `noodle try` removes it.")
}

private func agrees(_ project: String, notes: [String], cancellation: ImportCancellation) throws -> Bool {
    guard isatty(STDIN_FILENO) == 1 else { throw ImportError.usage("noodle try starts a second copy of the project. Add --yes to go on without asking.") }
    let left = notes.map { "  - \($0)\n" }.joined()
    fputs("""
        This starts a second copy of \(project) on Noodle, with empty volumes and other ports, and removes it afterwards.
        Your containers and files stay as they are. If a service sends mail or calls other systems, the copy does too.
        \(left)Go on? [y/N]\u{20}
        """, stderr)
    var input = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
    while poll(&input, 1, 200) <= 0 { try cancellation.check() }
    return readLine()?.lowercased().hasPrefix("y") == true
}

struct TryRow {
    let service: String
    let there: TryState?, here: TryState
    let limited: Bool
    /// Why Docker could not start it, when it could not.
    let error: String?
    let logs: String
    var verdict: TryVerdict { TryVerdict(there: there, here: here, limited: limited) }
}

private func report(_ rows: [TryRow], project: String, source: String?, notes: [String], json: Bool) {
    if json {
        let services = rows.map { row -> [String: Any] in
            ["service": row.service, "result": row.verdict.rawValue, "noodle": row.here.text, "current": row.there?.text ?? NSNull(),
             "error": row.error ?? NSNull(), "logs": row.logs]
        }
        let object: [String: Any] = ["project": project, "comparedWith": source ?? NSNull(), "services": services, "notes": notes]
        let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        print(String(decoding: data ?? Data(), as: UTF8.self))
        return
    }
    let width = (rows.map(\.service.count).max() ?? 0) + 2
    print(source.map { "\n\(project): Noodle beside \($0)" } ?? "\n\(project): not running on another engine, so there is nothing to compare with")
    for row in rows {
        let other = source.map { ", not running on \($0)" } ?? ""
        let states = row.there.map { $0 == row.here ? "\(row.here.text) on both" : "\($0.text) on \(source ?? "the other engine"), \(row.here.text) on Noodle" } ?? row.here.text + other
        print("  " + row.service.padding(toLength: width, withPad: " ", startingAt: 0) + row.verdict.rawValue.padding(toLength: 11, withPad: " ", startingAt: 0) + states)
        guard !row.verdict.isGood else { continue }
        // Containers wrote this: without the characters that could steer the terminal.
        for line in AgentEvent.printable((row.error ?? "") + "\n" + row.logs).split(separator: "\n") { print("      " + line) }
    }
    for note in notes { print("  note: " + note) }
    if source == nil, !rows.allSatisfy(\.verdict.isGood) {
        print("\nStart \(project) on the engine you use now and run `noodle try` again to see whether it works there.")
    }
}

/// The first other engine that has containers of this project, and how its services are doing.
private func otherEngine(running project: String, from source: String?, cancellation: ImportCancellation) throws -> (name: String, engine: EngineEndpoint, states: [String: TryState])? {
    let config = dockerEnv["DOCKER_CONFIG"] ?? env["DOCKER_CONFIG"] ?? home + "/.docker"
    var engines: [(name: String, socket: String)] = []
    if let source {
        engines = [(source, try resolveSource(source, dockerConfig: config, env: env, cancellation: cancellation))]
    } else {
        for context in ImportNaming.contexts(dockerConfig: config) {
            if let socket = try? ImportNaming.socketPath(host: context.host) { engines.append((context.name, socket)) }
        }
        engines.append(("default", "/var/run/docker.sock"))
    }
    let own = URL(fileURLWithPath: socketPath).resolvingSymlinksInPath()
    for engine in engines where URL(fileURLWithPath: engine.socket).resolvingSymlinksInPath() != own {
        let endpoint = EngineEndpoint(name: engine.name, socketPath: engine.socket, cancellation: cancellation)
        // A stopped project says nothing about how it runs there.
        if let states = try? serviceStates(endpoint, project: project), states.values.contains(where: \.isUp) { return (engine.name, endpoint, states) }
        try cancellation.check()
    }
    if let source { throw ImportError.fatal("\(project) is not running on \(source). Start it there first, or leave out --from.") }
    return nil
}

func serviceStates(_ engine: EngineEndpoint, project: String) throws -> [String: TryState] {
    let filter = urlEscape(#"{"label":["com.docker.compose.project=\#(project)"]}"#)
    let list = try engine.object("GET", "/containers/json?all=1&filters=\(filter)").value as? [JSON] ?? []
    var states: [String: TryState] = [:]
    for container in list {
        let labels = container["Labels"] as? [String: String] ?? [:]
        guard let service = labels["com.docker.compose.service"], labels["com.docker.compose.oneoff"] != "True" else { continue }
        let state = TryState(state: container["State"] as? String ?? "", status: container["Status"] as? String ?? "")
        states[service] = states[service]?.worse(state) ?? state
    }
    return states
}

/// What the last failed health check of a service printed, for a service that says nothing in its own log.
func healthCheckOutput(_ engine: EngineEndpoint, project: String, service: String) -> String? {
    let filter = urlEscape(#"{"label":["com.docker.compose.project=\#(project)","com.docker.compose.service=\#(service)"]}"#)
    let list = (try? engine.object("GET", "/containers/json?all=1&filters=\(filter)").value as? [JSON]) ?? []
    return list.lazy.compactMap { $0["Id"] as? String }
        .compactMap { (try? engine.object("GET", "/containers/\($0)/json").value as? JSON).flatMap(healthCheckOutput) }.first
}

func healthCheckOutput(_ container: JSON) -> String? {
    let health = (container["State"] as? JSON)?["Health"] as? JSON
    guard health?["Status"] as? String == "unhealthy", let last = (health?["Log"] as? [JSON])?.last(where: { ($0["ExitCode"] as? Int ?? 0) != 0 }) else { return nil }
    let said = AgentEvent.printable(last["Output"] as? String ?? "").split(separator: "\n").suffix(3).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    return "health check: " + (said.isEmpty ? "exited with \(last["ExitCode"] as? Int ?? 1)" : said)
}
