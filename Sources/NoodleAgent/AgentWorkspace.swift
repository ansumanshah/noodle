import Foundation

/// Copy-on-write copy of the user's folder plus git trees that describe it before and after the run.
/// The original folder is only ever read here.
public struct AgentWorkspace: Sendable {
    public let source: URL
    public let work: URL
    /// Holds private index files so the copied repository's own index is never touched.
    public let scratch: URL
    public let git: String

    public static let defaultExcludes = ["node_modules/", ".venv/", "venv/", "__pycache__/", "target/", ".build/", ".DS_Store", ".npm/", ".cache/"]

    public init(source: URL, work: URL, scratch: URL, git: String = "/usr/bin/git") {
        self.source = source
        self.work = work
        self.scratch = scratch
        self.git = git
    }

    /// Clones the folder (APFS clonefile via `cp -c`), makes sure it is a standalone git repository,
    /// and returns the baseline tree.
    public func prepare() throws -> String {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: work.path) else { throw AgentError.workspace("workspace already exists: \(work.path)") }
        try fm.createDirectory(at: work.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        let cp = try Self.exec("/bin/cp", ["-c", "-Rp", source.path, work.path])
        guard cp.code == 0 else { throw AgentError.workspace("cannot copy \(source.path): \(cp.out)") }
        let dotGit = work.appendingPathComponent(".git")
        // lstat, not stat: a symlinked .git points at someone else's object store.
        let type = (try? fm.attributesOfItem(atPath: dotGit.path))?[.type] as? FileAttributeType
        let isRealDir = type == .typeDirectory
        if type != nil && !isRealDir {
            // A worktree or submodule pointer file, or a symlink: drop it so nothing in the
            // sandbox or the snapshot can write through to the original repository.
            try fm.removeItem(at: dotGit)
        }
        if !isRealDir {
            let r = try gitRun(["init", "-q"])
            guard r.code == 0 else { throw AgentError.workspace("git init failed: \(r.out)") }
        }
        // Dependency and build folders the agent may create stay out of the patch, also in
        // folders without a .gitignore. Written to the copy's info/exclude, never the original.
        let info = dotGit.appendingPathComponent("info")
        try fm.createDirectory(at: info, withIntermediateDirectories: true)
        let exclude = info.appendingPathComponent("exclude")
        let existing = (try? String(contentsOf: exclude, encoding: .utf8)) ?? ""
        try (existing + "\n# noodle agent sandbox\n" + Self.defaultExcludes.joined(separator: "\n") + "\n").write(to: exclude, atomically: true, encoding: .utf8)
        try configDigest().write(to: scratch.appendingPathComponent("config.base"))
        return try snapshot("base")
    }

    /// Stages every non-ignored file into a private index and returns its tree id.
    public func snapshot(_ name: String) throws -> String {
        // .git is mounted read-only, so this only fails if that protection did. Refuse to run git
        // on a config the sandbox could have written (fsmonitor, filters and aliases run commands).
        if let base = try? Data(contentsOf: scratch.appendingPathComponent("config.base")), base != configDigest() {
            throw AgentError.workspace("the copy's .git/config changed during the run; refusing to read it")
        }
        let env = ["GIT_INDEX_FILE": scratch.appendingPathComponent("\(name).index").path]
        let add = try gitRun(["add", "-A", "--", "."], env: env)
        guard add.code == 0 else { throw AgentError.workspace("git add failed: \(add.out)") }
        let tree = try gitRun(["write-tree"], env: env)
        guard tree.code == 0, tree.out.count >= 40 else { throw AgentError.workspace("git write-tree failed: \(tree.out)") }
        return tree.out
    }

    /// Binary-safe patch from `base` to `after`, applied with `git apply` in the original folder.
    public func diff(from base: String, to after: String) throws -> (patch: Data, files: [String]) {
        let patch = try gitRun(["-c", "core.quotePath=false", "diff", "--binary", "--no-color", "--no-ext-diff", base, after])
        guard patch.code == 0 else { throw AgentError.workspace("git diff failed") }
        let names = try gitRun(["-c", "core.quotePath=false", "diff", "--name-only", "--no-color", base, after])
        return (patch.data, names.out.split(separator: "\n").map(String.init))
    }

    public func remove() {
        try? FileManager.default.removeItem(at: work)
        try? FileManager.default.removeItem(at: scratch)
    }

    func gitRun(_ args: [String], env: [String: String] = [:]) throws -> (code: Int32, out: String, data: Data) {
        // Never let the caller's GIT_DIR or similar redirect us into another repository, and keep the key out of
        // anything git might run (filters, hooks).
        var e = DockerCLI.scrub(ProcessInfo.processInfo.environment).filter { !$0.key.hasPrefix("GIT_") }
        e.merge(env) { $1 }
        e["GIT_CONFIG_NOSYSTEM"] = "1"
        e["GIT_CONFIG_GLOBAL"] = "/dev/null"
        e["GIT_TERMINAL_PROMPT"] = "0"
        // Explicit git dir and work tree override any core.worktree copied from the original.
        let fixed = ["--git-dir", work.appendingPathComponent(".git").path, "--work-tree", work.path,
                     "-c", "core.autocrlf=false", "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false",
                     "-c", "core.untrackedCache=false", "-c", "core.attributesFile=/dev/null"]
        return try Self.exec(git, ["-C", work.path] + fixed + args, environment: e)
    }

    func configDigest() -> Data {
        (try? Data(contentsOf: work.appendingPathComponent(".git/config"))) ?? Data()
    }

    @discardableResult
    static func exec(_ exe: String, _ args: [String], environment: [String: String]? = nil) throws -> (code: Int32, out: String, data: Data) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        if let environment { p.environment = environment }
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), data)
    }
}

/// Applies a run's patch to the original folder. Never commits.
public func applyAgentPatch(_ patch: URL, to folder: URL, git: String = "/usr/bin/git") throws -> String {
    try applyAgentPatch(Data(contentsOf: patch), to: folder, git: git)
}

/// Applies exactly these bytes: they go to a private temporary file first, so what git checks and applies is
/// what the caller reviewed, whatever happens to the stored patch meanwhile.
public func applyAgentPatch(_ data: Data, to folder: URL, git: String = "/usr/bin/git") throws -> String {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-agent-apply-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: dir) }
    let patch = dir.appendingPathComponent("changes.patch")
    try data.write(to: patch)
    // The user's own repository and config, but never the key: .gitattributes filters run during apply.
    let env = DockerCLI.scrub(ProcessInfo.processInfo.environment)
    let isRepo = (try? AgentWorkspace.exec(git, ["-C", folder.path, "rev-parse", "--is-inside-work-tree"], environment: env))?.out == "true"
    // --3way stages the result but needs the index to match the folder: a file with unstaged edits (the run copied
    // them, so the patch is based on them) fails it. Then the patch goes to the folder alone, and only the files it
    // creates are staged, so the user's own unstaged edits stay unstaged.
    let base = ["-C", folder.path, "apply"]
    var threeWay = isRepo
    if threeWay {
        _ = try? AgentWorkspace.exec(git, ["-C", folder.path, "update-index", "-q", "--refresh"], environment: env)
        threeWay = try AgentWorkspace.exec(git, base + ["--check", "--3way", patch.path], environment: env).code == 0
    }
    if !threeWay {
        let check = try AgentWorkspace.exec(git, base + ["--check", patch.path], environment: env)
        guard check.code == 0 else { throw AgentError.workspace("patch does not apply cleanly:\n\(check.out)") }
    }
    let apply = try AgentWorkspace.exec(git, base + (threeWay ? ["--3way"] : []) + [patch.path], environment: env)
    guard apply.code == 0 else { throw AgentError.workspace("git apply failed:\n\(apply.out)") }
    if isRepo && !threeWay {
        let summary = try AgentWorkspace.exec(git, base + ["--summary", patch.path], environment: env).out
        let created = summary.split(separator: "\n").compactMap { line -> String? in
            let parts = line.split(separator: " ", maxSplits: 3)
            return parts.count == 4 && parts[0] == "create" && parts[1] == "mode" ? String(parts[3]) : nil
        }
        if !created.isEmpty { _ = try AgentWorkspace.exec(git, ["-C", folder.path, "add", "--"] + created, environment: env) }
    }
    return apply.out
}
