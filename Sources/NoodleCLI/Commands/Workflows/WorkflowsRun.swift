import Foundation
import NoodleCore
import NoodleRunners

/// Run the selected linter from the repo root so it finds its configuration and owns the exit status.
func workflowsCheck(_ o: WorkflowArgs) {
    let found = workflowFiles(o.positional.first)
    guard !found.files.isEmpty else { die("no workflow files in \(o.positional.first ?? FileManager.default.currentDirectoryPath)", code: 2) }
    let lint: String, flags: [String]
    if o.flags.contains("--arbitre") {
        guard let installed = which("arbitre") else {
            die("Arbitre is missing. Install it with `mise use -g arbitre` and retry.", code: 127)
        }
        lint = URL(fileURLWithPath: installed).standardizedFileURL.path
        flags = ["--no-online", "--"]
    } else {
        lint = workflowTool("actionlint")
        flags = ["-shellcheck", workflowTool("shellcheck")]
    }
    guard FileManager.default.changeCurrentDirectoryPath(found.root.path) else { die("cannot open \(found.root.path)") }
    var argv = ([lint] + flags + found.files.map { relativePath($0, to: found.root) }).map { strdup($0) }
    argv.append(nil)
    execv(lint, &argv)
    die("cannot run \((lint as NSString).lastPathComponent): \(String(cString: strerror(errno)))", code: 126)
}

/// Writes `.noodle/mocks/<workflow>.yml` and sample event payloads. `.noodle/` ignores itself, so nothing reaches git.
func workflowsMockInit(_ o: WorkflowArgs) {
    guard let name = o.positional.first else { usageDie(workflowsUsage) }
    let (root, url) = workflowFile(name)
    let yaml = readWorkflow(url), file = relativePath(url, to: root)
    let mocks = root.appendingPathComponent(WorkflowMocks.path(forWorkflow: file))
    let fm = FileManager.default
    if fm.fileExists(atPath: mocks.path), !o.flags.contains("--force") {
        die("\(relativePath(mocks, to: root)) already exists. Edit it, or pass --force to start over.", code: 2)
    }
    let folder = root.appendingPathComponent(".noodle")
    do {
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let ignore = folder.appendingPathComponent(".gitignore")
        if !fm.fileExists(atPath: ignore.path) { try "*\n".write(to: ignore, atomically: true, encoding: .utf8) }
        try writePrivate(WorkflowMockStarter.file(yaml: yaml, workflow: file), to: mocks)
        let inputs = WorkflowNames.find(yaml: yaml).inputs
        for event in WorkflowMockStarter.events(yaml: yaml) {
            // The name becomes a file name, so only GitHub-style event names are written.
            guard event.range(of: "^[a-z][a-z0-9_]*$", options: .regularExpression) != nil else {
                err("noodle: skipped a sample payload for the event \"\(event)\"; event names are lowercase letters, digits and underscores.")
                continue
            }
            let payload = folder.appendingPathComponent("events/\(event).json")
            if fm.fileExists(atPath: payload.path) { continue }
            try fm.createDirectory(at: payload.deletingLastPathComponent(), withIntermediateDirectories: true)
            try WorkflowMockStarter.payload(event: event, inputs: inputs).write(to: payload, atomically: true, encoding: .utf8)
        }
    } catch { die("cannot write mocks: \(error.localizedDescription)") }
    let skipped = ((try? WorkflowMocks.parse(String(contentsOf: mocks, encoding: .utf8)))?.steps.count) ?? 0
    out("Wrote \(relativePath(mocks, to: root)) with fake values" + (skipped > 0 ? " and \(skipped) step(s) that cannot run here marked as skipped." : "."))
    out("Sample events are in .noodle/events. Both stay out of git. Try it: noodle workflows run \(file)")
}

/// Runs the workflow with the pinned local runner on Noodle's engine, mocks applied. Prints what is real, mocked and
/// skipped before and after, so a green local run is never read as a full one.
func workflowsRun(_ o: WorkflowArgs) {
    guard let name = o.positional.first else { usageDie(workflowsUsage) }
    let (root, url) = workflowFile(name)
    let yaml = readWorkflow(url), file = relativePath(url, to: root)
    let mockURL = o.value("--mocks").map { URL(fileURLWithPath: $0) } ?? root.appendingPathComponent(WorkflowMocks.path(forWorkflow: file))
    var mocks = WorkflowMocks()
    // Only a default mock file that does not exist is skipped: one that cannot be read would run the real steps.
    let wanted = o.value("--mocks") != nil || FileManager.default.fileExists(atPath: mockURL.path)
    do {
        let text = wanted ? try String(contentsOf: mockURL, encoding: .utf8) : nil
        if let text { mocks = try WorkflowMocks.parse(text) }
    } catch { die("\(relativePath(mockURL, to: root)): \(error.localizedDescription)", code: 2) }
    let job = o.value("--job")
    let jobs = WorkflowLines(yaml).jobs.map(\.key)
    if let job, !jobs.contains(job) { die("\(file) has no job \(job). Jobs: \(jobs.joined(separator: ", "))", code: 2) }
    // An event is a name, or a payload file whose name is the event (.noodle/events/push.json).
    let given = o.value("--event").map { ($0, FileManager.default.currentDirectoryPath) } ?? mocks.event.map { ($0, root.path) }
    var event = WorkflowMockStarter.events(yaml: yaml).first ?? "push", payload: String?
    if let given {
        let (value, base) = given
        let path = value.hasPrefix("/") ? value : base + "/" + value
        if value.hasSuffix(".json") {
            guard FileManager.default.fileExists(atPath: path) else { die("no event payload at \(path). `noodle workflows mock init \(file)` writes samples.", code: 2) }
            payload = path; event = ((value as NSString).lastPathComponent as NSString).deletingPathExtension
        } else { event = value }
    }
    let plan = WorkflowMockPlan.make(yaml: yaml, mocks: mocks, job: job)
    WorkflowLocalRun.limits.forEach(out)
    out("\nEvent: \(event)" + (payload.map { " with \($0)" } ?? ""))
    printPlan(plan, yaml: yaml, job: job)
    guard plan.problems.isEmpty else {
        plan.problems.forEach { err("noodle: " + $0) }
        die("fix \(relativePath(mockURL, to: root)) first. `noodle workflows mock init \(file)` writes a starter with every name filled in.", code: 2)
    }
    // The runner reads `.actrc` from its working folder; one in the repo could add privileged flags or host volumes.
    if FileManager.default.fileExists(atPath: root.appendingPathComponent(".actrc").path) {
        die("\(root.path)/.actrc can change how jobs run on this Mac (privileged containers, host folders), so Noodle does not "
            + "run this repo locally. Remove or rename it to try the workflow here.", code: 2)
    }
    requireDaemon()
    let act = workflowTool("act")
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-workflow-\(getpid())", isDirectory: true)
    let files = WorkflowLocalRun.Files(folder: folder.path)
    defer { try? FileManager.default.removeItem(at: folder) }
    do {
        // Fake values go only into these private files, deleted after the run; never into arguments or output.
        for (path, text) in [(files.workflow, plan.yaml), (files.secrets, WorkflowLocalRun.dotenv(mocks.secrets)),
                             (files.vars, WorkflowLocalRun.dotenv(mocks.vars)), (files.inputs, WorkflowLocalRun.dotenv(mocks.inputs)), (files.env, "")] {
            try writePrivate(text, to: URL(fileURLWithPath: path))
        }
    } catch { die("cannot prepare the run: \(error.localizedDescription)") }
    // Started in the private folder, not the repo, so no project `.actrc` is read.
    let arguments = WorkflowLocalRun.arguments(files: files, repo: root.path, event: event, payload: payload, job: job)
    let status = runForwardingSignals(act, arguments, in: folder)
    try? FileManager.default.removeItem(at: folder) // exit skips the defer
    out("")
    printPlan(plan, yaml: yaml, job: job, summary: true)
    exit(status)
}

private func printPlan(_ plan: WorkflowMockPlan, yaml: String, job: String?, summary: Bool = false) {
    let whole = WorkflowLocalRun.unsupportedJobs(yaml: yaml).filter { job == nil || $0 == job }
    let lines = plan.lines.filter { !whole.contains($0.job) }
    let count = { (mark: WorkflowMockPlan.Mark) in lines.filter { $0.mark == mark }.count }
    if summary {
        // From the plan: a step skipped by its `if:` or after a failure still counts as set to run.
        out("\(count(.real)) step(s) set to run for real, \(count(.mocked)) mocked, \(count(.skipped)) skipped"
            + (whole.isEmpty ? "." : ", and job(s) \(whole.joined(separator: ", ")) did not run here."))
        return
    }
    out("Steps:")
    lines.forEach { out("  " + $0.text) }
    whole.forEach { out("  skipped \($0) (whole job: its runs-on needs macOS or Windows)") }
    out("")
}

/// Ctrl-C, a stop from the app and a closed terminal are passed on, and this process stays to delete the mock values
/// and print the summary. The runner sees only the path, home, temp folder and Docker settings, not the whole environment.
private func runForwardingSignals(_ executable: String, _ arguments: [String], in folder: URL) -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.environment = engineDockerEnvironment.filter { ["PATH", "HOME", "TMPDIR"].contains($0.key) || $0.key.hasPrefix("DOCKER_") }
    process.currentDirectoryURL = folder
    let signals = StopSignals { if process.isRunning { kill(process.processIdentifier, $0) } }
    defer { signals.cancel() }
    do { try process.run() } catch { die("cannot run act: \(error.localizedDescription)", code: 126) }
    process.waitUntilExit()
    return process.terminationStatus
}
