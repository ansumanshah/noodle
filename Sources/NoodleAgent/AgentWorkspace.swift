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
    static func exec(_ exe: String, _ args: [String], environment: [String: String]? = nil, input: URL? = nil, errors: Bool = true) throws -> (code: Int32, out: String, data: Data) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        if let environment { p.environment = environment }
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = errors ? pipe : FileHandle.nullDevice
        p.standardInput = try input.map { try FileHandle(forReadingFrom: $0) } ?? FileHandle.nullDevice
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), data)
    }
}
