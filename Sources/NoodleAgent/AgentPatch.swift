import Foundation

/// Applies a run's patch to the original folder. Never commits.
public func applyAgentPatch(_ patch: URL, to folder: URL, git: String = "/usr/bin/git") throws -> String {
    try applyAgentPatch(Data(contentsOf: patch), to: folder, git: git)
}

/// Applies exactly these bytes: they go to a private temporary file first, so what git checks and applies is
/// what the caller reviewed, whatever happens to the stored patch meanwhile.
@discardableResult
public func applyAgentPatch(_ data: Data, to folder: URL, git: String = "/usr/bin/git") throws -> String {
    try withPrivateFile(data) { try AgentPatchPlace(folder: folder, git: git).apply($0) }
}

func withPrivateFile<T>(_ data: Data, _ body: (URL) throws -> T) throws -> T {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-agent-apply-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("data")
    try data.write(to: file)
    return try body(file)
}

/// Where a patch goes. In a folder inside a repository git skips every path outside that folder and still succeeds, so
/// everything runs from the top of the repository, with the folder in front of each path.
struct AgentPatchPlace {
    let top: URL
    let isRepo: Bool
    private let directory: [String]
    private let git: String
    /// The user's own repository and config, but never the key: .gitattributes filters run during apply.
    private let env = DockerCLI.scrub(ProcessInfo.processInfo.environment)

    init(folder: URL, git: String = "/usr/bin/git") throws {
        self.git = git
        isRepo = (try? AgentWorkspace.exec(git, ["-C", folder.path, "rev-parse", "--is-inside-work-tree"], environment: env))?.out == "true"
        guard isRepo else { (top, directory) = (Self.real(folder), []); return }
        let place = try AgentWorkspace.exec(git, ["-C", folder.path, "rev-parse", "--show-toplevel", "--show-prefix"], environment: env, errors: false)
        let lines = String(decoding: place.data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard place.code == 0, lines.count >= 2 else { throw AgentError.workspace("cannot find the top of the git repository") }
        top = URL(fileURLWithPath: lines[0])
        directory = lines[1].isEmpty ? [] : ["--directory=" + lines[1]]
    }

    /// The path as git prints it: `/var` is a link to `/private/var`, which Foundation leaves out.
    static func real(_ folder: URL) -> URL {
        guard let path = realpath(folder.path, nil) else { return folder }
        defer { free(path) }
        return URL(fileURLWithPath: String(cString: path))
    }

    /// File names are names here, never patterns: `app/[id]/page.ts` must not match `app/i/page.ts`.
    func run(_ args: [String], input: URL? = nil, errors: Bool = true) throws -> (code: Int32, out: String, data: Data) {
        try AgentWorkspace.exec(git, ["-C", top.path, "--literal-pathspecs"] + args, environment: env, input: input, errors: errors)
    }

    private func patch(_ args: [String], _ file: URL, errors: Bool = true) throws -> (code: Int32, out: String, data: Data) {
        try run(["apply", "--whitespace=nowarn"] + directory + args + [file.path], errors: errors)
    }

    /// Every path the patch touches, from `top`: the names after it, and the names before it for moved files.
    func paths(_ file: URL) throws -> [String] {
        var found: Set<String> = []
        for side in [[], ["-R"]] {
            let r = try patch(side + ["--numstat", "-z"], file, errors: false)
            guard r.code == 0 else { throw AgentError.workspace("the changes cannot be read") }
            for record in String(decoding: r.data, as: UTF8.self).split(separator: "\0") {
                let parts = record.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
                if parts.count == 3 { found.insert(String(parts[2])) }
            }
        }
        return found.sorted()
    }

    /// --index stages the result but needs the index to match the folder: a file with unstaged edits (the run copied
    /// them, so the patch is based on them) fails it. Then the patch goes to the folder alone, and only the files it
    /// creates are staged, so the user's own unstaged edits stay unstaged. Never --3way: it writes conflict markers.
    func apply(_ file: URL) throws -> String {
        var staged = isRepo
        if staged {
            _ = try? run(["update-index", "-q", "--refresh"])
            staged = try patch(["--check", "--index"], file).code == 0
        }
        if !staged {
            let check = try patch(["--check"], file)
            guard check.code == 0 else { throw AgentError.workspace(Self.conflict(check.out)) }
        }
        let created = isRepo && !staged ? try paths(file).filter { !FileManager.default.fileExists(atPath: top.appendingPathComponent($0).path) } : []
        let apply = try patch(staged ? ["--index"] : [], file)
        guard apply.code == 0 else { throw AgentError.workspace("git apply failed:\n\(apply.out)") }
        let new = created.filter { FileManager.default.fileExists(atPath: top.appendingPathComponent($0).path) }
        if !new.isEmpty { _ = try? run(["add", "--"] + new) }
        return apply.out
    }

    /// Which files stand in the way, from what `git apply --check` prints.
    static func conflict(_ output: String) -> String {
        let reasons = [": patch does not apply", ": already exists in working directory", ": already exists in index", ": No such file or directory", ": does not exist in index"]
        let files = output.split(separator: "\n").compactMap { line -> String? in
            guard line.hasPrefix("error: "), let reason = reasons.first(where: { line.hasSuffix($0) }) else { return nil }
            return String(line.dropFirst("error: ".count).dropLast(reason.count))
        }
        guard !files.isEmpty else { return "the changes no longer fit the folder:\n\(output)" }
        let named = AgentEvent.printable(files.prefix(3).joined(separator: ", ")) + (files.count > 3 ? " and \(files.count - 3) more" : "")
        return "\(named) changed in your folder after the task copied it. Nothing was changed. Put it back as it was, or run the task again."
    }

    /// What git has staged for every file: mode, object and stage by path.
    func index() throws -> [String: String] {
        guard isRepo else { return [:] }
        let r = try run(["ls-files", "-s", "-z"], errors: false)
        guard r.code == 0 else { throw AgentError.workspace("the git index cannot be read") }
        var entries: [String: String] = [:]
        for record in String(decoding: r.data, as: UTF8.self).split(separator: "\0") {
            let parts = record.split(separator: "\t", maxSplits: 1)
            if parts.count == 2 { entries[String(parts[1]), default: ""] += (entries[String(parts[1])] == nil ? "" : ",") + parts[0] }
        }
        return entries
    }

    /// Puts entries back into the index; nil takes a path out. False when git refused, or no longer has the old content.
    func setIndex(_ entries: [(path: String, entry: String?, now: String?)]) throws -> Bool {
        guard !entries.isEmpty else { return true }
        let objects = entries.compactMap { $0.entry?.split(separator: " ").dropFirst().first.map(String.init) }
        if !objects.isEmpty {
            let known = try withPrivateFile(Data((objects.joined(separator: "\n") + "\n").utf8)) { try run(["cat-file", "--batch-check"], input: $0, errors: false) }
            guard known.code == 0, !known.out.contains(" missing") else { return false }
        }
        let zero = String(repeating: "0", count: entries.compactMap { ($0.entry ?? $0.now)?.split(separator: " ").dropFirst().first?.count }.max() ?? 40)
        let lines = entries.sorted { $0.entry == nil && $1.entry != nil }.map { ($0.entry ?? "0 \(zero)") + "\t" + $0.path + "\0" }
        return try withPrivateFile(Data(lines.joined().utf8)) { try run(["update-index", "--add", "--replace", "-z", "--index-info"], input: $0) }.code == 0
    }

    /// The person's edits since Apply, with the task's own change taken out. Nil when both touch the same lines.
    func merge(now: URL, after: URL, before: URL) throws -> Data? {
        let r = try run(["merge-file", "-p", now.path, after.path, before.path], errors: false)
        return r.code == 0 ? r.data : nil
    }
}
