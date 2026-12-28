import Darwin
import Foundation
import NoodleCore

/// One trial: the Compose commands from reading the project to its last log line.
final class TrialRun {
    let folder: TryFolder
    private let docker: String, cancellation: ImportCancellation, quiet: Bool
    private let progress: TryProgress
    private var lock: Int32?
    /// So a secret taken from the project's `.env` is found again.
    private var envFile: String?
    private(set) var originalName = ""
    /// True once there may be something to remove.
    private(set) var started = false

    init(docker: String, cancellation: ImportCancellation, quiet: Bool) {
        (self.docker, self.cancellation, self.quiet, progress) = (docker, cancellation, quiet, TryProgress(quiet: quiet))
        folder = TryFolder(url: TryFolder.root.appendingPathComponent("noodle-try-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true))
    }

    /// Reads the project the way Compose does, from the folder it was asked in, and prepares the copy.
    func read(from asked: String, files: [String]) throws -> TryProject {
        // Built aside and moved in locked, so another run never takes it for a leftover. Only for this user: it holds
        // the project's environment.
        try FileManager.default.createDirectory(at: TryFolder.root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let draft = TryFolder(url: TryFolder.root.appendingPathComponent("." + folder.name, isDirectory: true))
        try FileManager.default.createDirectory(at: draft.url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        lock = draft.lock()
        guard lock != nil, rename(draft.url.path, folder.url.path) == 0 else {
            try? FileManager.default.removeItem(at: draft.url)
            throw ImportError.fatal("cannot write \(TryFolder.root.path)")
        }
        let result = command(["compose"] + files.flatMap { ["-f", $0] } + ["config", "--format", "json"], in: asked, output: folder.config, timeout: 60)
        guard result.code == 0, let model = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.config)) as? [String: Any],
              (model["services"] as? [String: Any])?.isEmpty == false else {
            throw ImportError.fatal(Self.unreadable(result.errors, folder: asked))
        }
        let source = TryFolder.projectFolder(from: asked, files: files)
        originalName = model["name"] as? String ?? URL(fileURLWithPath: source).lastPathComponent
        if env["COMPOSE_ENV_FILES"] == nil, FileManager.default.fileExists(atPath: source + "/.env") { envFile = source + "/.env" }
        let project = TryProject(config: model, name: folder.name, folder: source, copy: folder.clone(source))
        try write(project)
        return project
    }

    /// Why there is nothing to try, with what to do about it.
    static func unreadable(_ errors: String, folder: String) -> String {
        if errors.contains("no configuration file provided") {
            return "no Compose file in \(folder). Run `noodle try` in the folder of a project, or name its file with -f."
        }
        return errors.isEmpty ? "no Compose services in \(folder)" : "Compose cannot read this project:\n\(errors)"
    }

    private func write(_ project: TryProject) throws {
        try project.composeFile().write(to: folder.compose)
    }

    /// Gets every image, then starts what can start. Returns why a service could not.
    func start(_ project: inout TryProject, timeout: Double, source: String?) throws -> [String: String] {
        started = true
        var errors: [String: String] = [:]
        let specs = project.model["services"] as? [String: [String: Any]] ?? [:]
        let pulled = project.services.filter { specs[$0]?["build"] == nil && !project.builtImages.contains(specs[$0]?["image"] as? String ?? "") }
        if !pulled.isEmpty {
            progress.begin("Getting the images of \(pulled.count == 1 ? "1 service" : "\(pulled.count) services")")
            progress.end()   // Compose draws its own
            _ = compose(["pull", "--ignore-pull-failures", "--policy", "missing"] + pulled, visible: !quiet, timeout: 3600)
            try cancellation.check()
        }
        for service in pulled {
            guard let image = specs[service]?["image"] as? String, try !engine.exists("/images/\(urlEscape(image))/json") else { continue }
            let reason = lastLines(command(["pull", "-q", image], timeout: 60).errors)
            try cancellation.check()
            errors[service] = reason + (source.map { "\nIf you made \(image) yourself, copy it first: noodle import \($0) --only \(image)" } ?? "")
        }
        for service in project.services where specs[service]?["build"] != nil {
            progress.begin("Building \(service)")
            let result = compose(["build", "-q", service], timeout: 3600)
            try cancellation.check()
            if result.code != 0 { errors[service] = lastLines(result.errors) }
        }
        errors = project.leaveOut(errors)
        try write(project)
        let left = project.services.filter { errors[$0] == nil }
        guard !left.isEmpty else { return errors }
        progress.begin("Starting \(left.count == 1 ? "1 service" : "\(left.count) services")")
        let up = compose(["up", "-d", "--no-build"], timeout: timeout)
        try cancellation.check()
        guard up.code != 0 else { return errors }
        // One refused service stops Compose, so each one that is missing gets its own try and its own reason.
        let started = try serviceStates(engine, project: folder.name)
        for service in left where started[service]?.isUp != true && started[service] != .done {
            let one = compose(["up", "-d", "--no-build", "--no-deps", "--no-recreate", service], timeout: timeout)
            try cancellation.check()
            if one.code != 0 { errors[service] = lastLines(one.errors) }
        }
        return errors
    }

    /// Waits until nothing changes any more, or for the time limit. A service without a health check has to stay up
    /// for a while before "running" means something.
    func settle(timeout: Double) throws -> [String: TryState] {
        let clock = ContinuousClock(), end = clock.now + .seconds(timeout)
        var last = try serviceStates(engine, project: folder.name), since = clock.now
        guard !last.isEmpty else { return last }
        func waiting() -> String { TryProgress.waiting(for: last.filter(\.value.isSettling).keys.sorted()) }
        progress.begin(waiting())
        while clock.now < end {
            try cancellation.check()
            Thread.sleep(forTimeInterval: 0.5)
            let now = try serviceStates(engine, project: folder.name)
            if now != last { (last, since) = (now, clock.now) }
            progress.update(waiting())
            let calm: Duration = last.values.contains(.running) ? .seconds(15) : .seconds(3)
            if !last.values.contains(where: \.isSettling), clock.now - since > calm { break }
        }
        return last
    }

    func logs(_ service: String, _ state: TryState?) -> String {
        guard let state, !state.works else { return "" }
        let output = folder.url.appendingPathComponent("logs")
        let result = compose(["logs", "--no-color", "--no-log-prefix", "--tail", "8", service], output: output, timeout: 15)
        let own = TryProgress.collapsed(((try? String(contentsOf: output, encoding: .utf8)) ?? result.errors).trimmingCharacters(in: .whitespacesAndNewlines))
        return [own, healthCheckOutput(engine, project: folder.name, service: service) ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    func finishProgress() { progress.end() }

    /// Removes everything the trial made. Runs also after Control-C. False when something is left.
    func remove() -> Bool {
        progress.end()
        let clean = !FileManager.default.fileExists(atPath: folder.url.path) || folder.removeEverything()
        if let lock { close(lock) }
        lock = nil
        return clean
    }

    private var engine: EngineEndpoint { EngineEndpoint(name: "noodle", socketPath: socketPath, cancellation: cancellation) }

    private func compose(_ arguments: [String], output: URL? = nil, visible: Bool = false, timeout: Double) -> (code: Int32, errors: String) {
        let project = ["compose", "-p", folder.name, "-f", folder.compose.path] + (envFile.map { ["--env-file", $0] } ?? [])
        return command(project + arguments, output: output, visible: visible, timeout: timeout)
    }

    /// Runs docker against Noodle. Control-C and the time limit end it.
    private func command(_ arguments: [String], in directory: String? = nil, output: URL? = nil, visible: Bool = false,
                         timeout: Double) -> (code: Int32, errors: String) {
        let errorFile = folder.url.appendingPathComponent("errors")
        for url in [errorFile, output].compactMap({ $0 }) { FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: docker)
        process.arguments = arguments
        process.environment = engineDockerEnvironment
        if let directory {
            process.currentDirectoryURL = URL(fileURLWithPath: directory, isDirectory: true)
            // Compose names a project after the folder as it was typed, not after where a link leads.
            process.environment?["PWD"] = directory
        }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output.flatMap { try? FileHandle(forWritingTo: $0) } ?? FileHandle.nullDevice
        process.standardError = visible ? FileHandle.standardError : (try? FileHandle(forWritingTo: errorFile)) ?? FileHandle.nullDevice
        do { try process.run() } catch { return (127, error.localizedDescription) }
        let clock = ContinuousClock(), end = clock.now + .seconds(timeout)
        while process.isRunning, !cancellation.isCancelled, clock.now < end {
            Thread.sleep(forTimeInterval: 0.05)
            progress.tick()
        }
        let stopped = process.isRunning
        if stopped {
            // Docker passes this on to Compose, which does the work in a process of its own.
            process.terminate()
            if !waitFor({ !process.isRunning }, seconds: 10) { kill(process.processIdentifier, SIGKILL) }
        }
        process.waitUntilExit()
        let errors = ((try? String(contentsOf: errorFile, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return (stopped ? 124 : process.terminationStatus, stopped ? "Took longer than \(Int(timeout)) seconds.\n" + errors : errors)
    }

    private func lastLines(_ text: String) -> String { tryLastLines(text, trial: folder.name) }
}

/// Without Compose's own progress lines about the trial's names, which mean nothing to a person. A line that is all there is stays.
func tryLastLines(_ text: String, trial: String) -> String {
    let lines = text.split(separator: "\n"), plain = lines.filter { !$0.contains(" \(trial)") || $0.contains("rror") || $0.contains("failed") }
    return (plain.isEmpty ? lines : plain).suffix(4).joined(separator: "\n")
}
