import Foundation
import NoodleCore

private let stacksUsage = "usage: noodle stacks [--json] | isolate [--remap-ports] | down [project|path] [--volumes]"

/// `noodle stacks`: Compose projects seen as git worktrees (ADR 0034).
func cmdStacks(_ args: [String]) {
    switch args.first {
    case "isolate":
        let rest = Array(args.dropFirst())
        guard rest.isEmpty || rest == ["--remap-ports"] else { usageDie(stacksUsage) }
        cmdStacksIsolate(remapPorts: !rest.isEmpty)
    case "down":
        var rest = Array(args.dropFirst())
        let volumes = rest.contains("--volumes")
        rest.removeAll { $0 == "--volumes" }
        guard rest.count <= 1, rest.first?.hasPrefix("-") != true else { usageDie(stacksUsage) }
        cmdStacksDown(rest.first, volumes: volumes)
    default:
        let rest = args.first == "list" ? Array(args.dropFirst()) : args
        guard rest.isEmpty || rest == ["--json"] else { usageDie(stacksUsage) }
        cmdStacksList(json: !rest.isEmpty)
    }
}

private struct Stack: Encodable {
    struct Port: Encodable { let service, url: String; let requestedPort: Int? }
    let project: String
    var directory: String?
    var repository, worktree, branch: String?
    var running = 0, containers = 0
    var ports: [Port] = []
}

private func stacks() -> [Stack] {
    guard let reply = httpGet("/containers/json?all=1"), reply.status == 200 else { engineDownDie() }
    guard let list = try? JSONSerialization.jsonObject(with: reply.body) as? [[String: Any]] else { die("unexpected reply from the Noodle engine") }
    var byName: [String: Stack] = [:]
    for c in list {
        let labels = c["Labels"] as? [String: String] ?? [:]
        guard let name = labels["com.docker.compose.project"], !name.hasPrefix("noodle-app-") else { continue }
        var stack = byName[name] ?? Stack(project: name)
        stack.directory = stack.directory ?? labels["com.docker.compose.project.working_dir"]
        stack.containers += 1
        if c["State"] as? String == "running" { stack.running += 1 }
        for p in c["Ports"] as? [[String: Any]] ?? [] {
            guard let port = p["PublicPort"] as? Int else { continue }
            let url = (p["Type"] as? String == "udp" ? "udp://" : "http://") + "localhost:\(port)"
            let service = labels["com.docker.compose.service"] ?? ""
            if !stack.ports.contains(where: { $0.url == url }) {
                stack.ports.append(.init(service: service, url: url, requestedPort: p["RequestedPort"] as? Int))
            }
        }
        byName[name] = stack
    }
    return byName.values.sorted { $0.project < $1.project }.map { stack in
        var stack = stack
        if let checkout = stack.directory.flatMap(GitCheckout.init(directory:)) {
            stack.repository = checkout.repository; stack.worktree = checkout.worktree; stack.branch = checkout.branch
        }
        stack.ports.sort { ($0.service, $0.url) < ($1.service, $1.url) }
        return stack
    }
}

private func cmdStacksList(json: Bool) {
    let all = stacks()
    if json {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        do { out(String(decoding: try encoder.encode(["stacks": all]), as: UTF8.self)) } catch { die(error) }
        return
    }
    if all.isEmpty { out("No Compose stacks. Run `docker compose up -d` in a project folder."); return }
    for s in all {
        let tree = s.worktree.map { " (worktree \($0))" } ?? ""
        let branch = s.branch.map { "  " + $0 + tree } ?? ""
        out("\(s.project)  \(s.running)/\(s.containers) running\(branch)")
        if let d = s.directory { out("  \(d)\(FileManager.default.fileExists(atPath: d) ? "" : "  (folder gone)")") }
        for p in s.ports {
            out("  \(p.service)  \(p.url)\(p.requestedPort.map { "  (\($0) was taken)" } ?? "")")
        }
    }
}

private func cmdStacksDown(_ target: String?, volumes: Bool) {
    let files = FileManager.default
    var projects: [String]
    if let target, !target.contains("/"), target != ".", target != ".." {
        projects = [target]
    } else {
        let path = URL(fileURLWithPath: target ?? files.currentDirectoryPath).resolvingSymlinksInPath().path
        let root = GitCheckout(directory: path)?.root
        projects = stacks().filter { stack in
            guard let directory = stack.directory else { return false }
            // Worktrees often sit inside the main checkout, so match the checkout itself, not the path prefix.
            if files.fileExists(atPath: directory), let root { return GitCheckout(directory: directory)?.root == root }
            return directory == path || directory.hasPrefix(path + "/")
        }.map(\.project)
    }
    if projects.isEmpty { out("No stacks here. `noodle stacks` lists them all."); return }
    guard let docker = which("docker") else { die("docker not found; run `noodle tools install`") }
    // No compose file is read: the project is found by its labels, so this works after the folder is gone.
    files.changeCurrentDirectoryPath("/")
    var failed = false
    for project in projects {
        let args = ["compose", "-p", project, "down", "--remove-orphans"] + (volumes ? ["--volumes"] : [])
        if run(docker, args, extraEnv: dockerEnv.merging(["DOCKER_HOST": "unix://" + socketPath, "DOCKER_CONTEXT": "", "COMPOSE_FILE": ""]) { $1 },
               capture: false).code != 0 { failed = true }
    }
    if failed { exit(ExitCode.failure) }
}

private func cmdStacksIsolate(remapPorts: Bool) {
    let files = FileManager.default
    guard let checkout = GitCheckout(directory: files.currentDirectoryPath) else { die("not inside a git checkout") }
    var folder = URL(fileURLWithPath: files.currentDirectoryPath).resolvingSymlinksInPath()
    let names = ["compose.yaml", "compose.yml", "docker-compose.yaml", "docker-compose.yml"]
    while !names.contains(where: { files.fileExists(atPath: folder.appendingPathComponent($0).path) }) {
        if folder.path == checkout.root { die("no compose file here; run this in the folder that has it") }
        folder.deleteLastPathComponent()
    }
    guard let git = which("git") else { die("git not found") }
    let dotenv = folder.appendingPathComponent(".env").path
    let key = "COMPOSE_PROJECT_NAME=", mark = "# noodle stacks"
    let wanted = "\(key)\(checkout.projectName) \(mark)"
    let existing = (try? String(contentsOfFile: dotenv, encoding: .utf8)) ?? ""
    var lines = existing.components(separatedBy: "\n")
    let index = lines.firstIndex { $0.hasPrefix(key) }
    if let index, !lines[index].hasSuffix(mark) {
        out("\(dotenv) already sets \(lines[index]); left as it is.")
    } else if run(git, ["-C", folder.path, "ls-files", "--error-unmatch", ".env"]).code == 0 {
        out(".env is tracked by git, so it was not changed. Set the name in your shell instead:")
        out("  export \(key)\(checkout.projectName)")
    } else {
        // A copied .env carries the other worktree's name; our own line is replaced.
        if let index { lines[index] = wanted } else {
            if lines.last == "" { lines.removeLast() }
            lines += [wanted, ""]
        }
        do { try lines.joined(separator: "\n").write(toFile: dotenv, atomically: true, encoding: .utf8) } catch { die(error) }
        out("Compose project \(checkout.projectName) (written to \(dotenv))")
        if run(git, ["-C", folder.path, "check-ignore", "-q", ".env"]).code != 0 { out("Add .env to .gitignore to keep it out of commits.") }
    }
    if remapPorts {
        let result = run(git, ["-C", folder.path, "config", "noodle.ports", "auto"])
        guard result.code == 0 else { die("git config failed: \(result.out)") }
    }
    out(checkout.movesTakenPorts || remapPorts
        ? "A taken port moves to a free one for this repository; `noodle stacks` shows where. Undo: git config --unset noodle.ports"
        : "A published port that another stack holds still fails. --remap-ports lets it move to a free one.")
}
