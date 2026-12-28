import Foundation
import NoodleCore
import NoodleRunners

// noodle workflows: improve, check and try a repo's GitHub workflow files on this Mac. Files are only written after
// the diff is shown and --write confirms it; nothing here calls a GitHub write API.

let workflowsUsage = "usage: noodle workflows suggest [path] [--json] [--apply ID]... [--all] [--write] | check [path] [--arbitre] | "
    + "mock init <workflow> [--force] | run <workflow> [--job NAME] [--event NAME|FILE] [--mocks FILE]"

func cmdWorkflows(_ args: [String]) {
    let rest = Array(args.dropFirst())
    switch args.first {
    case "suggest": workflowsSuggest(WorkflowArgs(rest, flags: ["--json", "--all", "--write"], valued: ["--apply"]))
    case "check": workflowsCheck(WorkflowArgs(rest, flags: ["--arbitre"], valued: []))
    case "mock":
        guard rest.first == "init" else { usageDie(workflowsUsage) }
        workflowsMockInit(WorkflowArgs(Array(rest.dropFirst()), flags: ["--force"], valued: []))
    case "run": workflowsRun(WorkflowArgs(rest, flags: [], valued: ["--job", "--event", "--mocks"]))
    default: usageDie(workflowsUsage)
    }
}

/// Flags, flags with a value (repeatable), and at most one path.
struct WorkflowArgs {
    var positional: [String] = []
    var flags: Set<String> = []
    var values: [String: [String]] = [:]

    init(_ args: [String], flags allowed: Set<String>, valued: Set<String>) {
        var i = 0
        while i < args.count {
            let a = args[i]
            if allowed.contains(a) {
                flags.insert(a)
            } else if valued.contains(a) {
                guard i + 1 < args.count else { usageDie(workflowsUsage) }
                values[a, default: []].append(args[i + 1]); i += 1
            } else if a.hasPrefix("-") {
                usageDie(workflowsUsage)
            } else { positional.append(a) }
            i += 1
        }
        guard positional.count <= 1 else { usageDie(workflowsUsage) }
    }

    func value(_ key: String) -> String? { values[key]?.last }
}

/// The repo a path is in (its git top level), or the folder itself outside git.
func workflowRoot(_ folder: URL) -> URL {
    guard let git = which("git") else { return folder }
    let r = runWithTimeout(git, ["-C", folder.path, "rev-parse", "--show-toplevel"], timeout: 5)
    return r.code == 0 && !r.out.isEmpty ? URL(fileURLWithPath: r.out) : folder
}

/// A workflow file, a workflows folder, or a repo (its `.github/workflows`). Default: the current folder.
func workflowFiles(_ path: String?) -> (root: URL, files: [URL]) {
    let url = URL(fileURLWithPath: path ?? FileManager.default.currentDirectoryPath).standardizedFileURL
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { die("\(url.path) does not exist", code: 2) }
    guard isDirectory.boolValue else { return (workflowRoot(url.deletingLastPathComponent()), [url]) }
    let nested = url.appendingPathComponent(".github/workflows")
    let folder = FileManager.default.fileExists(atPath: nested.path) ? nested : url
    let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".yml") || $0.hasSuffix(".yaml") }
    return (workflowRoot(url), names.sorted().map { folder.appendingPathComponent($0) })
}

/// One workflow named as a path, or as a file name in the current repo's `.github/workflows`.
func workflowFile(_ name: String) -> (root: URL, file: URL) {
    if FileManager.default.fileExists(atPath: name) {
        let url = URL(fileURLWithPath: name).standardizedFileURL
        return (workflowRoot(url.deletingLastPathComponent()), url)
    }
    let root = workflowRoot(URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
    for candidate in [name, name + ".yml", name + ".yaml"] {
        let url = root.appendingPathComponent(".github/workflows/" + candidate)
        if FileManager.default.fileExists(atPath: url.path) { return (root, url) }
    }
    die("no workflow \(name) in \(root.path)/.github/workflows", code: 2)
}

func relativePath(_ url: URL, to root: URL) -> String {
    url.path.hasPrefix(root.path + "/") ? String(url.path.dropFirst(root.path.count + 1)) : url.path
}

func readWorkflow(_ url: URL) -> String {
    do { return try String(contentsOf: url, encoding: .utf8) } catch { die("cannot read \(url.path): \(error.localizedDescription)") }
}

/// A tool Noodle fetches on first use (pinned version and hash), returned as its path.
func workflowTool(_ name: String) -> String {
    toolsInstall(names: [name], link: false, lazy: true)
    let path = toolsDirectory.appendingPathComponent(name).path
    guard FileManager.default.isExecutableFile(atPath: path) else { die("\(name) is not installed. Run `noodle tools install \(name)`.") }
    return path
}

private func workflowsSuggest(_ o: WorkflowArgs) {
    let found = workflowFiles(o.positional.first)
    let applying = o.flags.contains("--all") || o.values["--apply"] != nil
    var xcode: String??
    func suggestions(_ yaml: String, _ file: String) -> [WorkflowSuggestion] {
        // This Mac's Xcode decides whether an `xcode-N` label matches; asked once, only when a label needs it.
        if yaml.lowercased().contains("xcode-"), xcode == nil { xcode = .some(selectedXcodeMajor() ?? nil) }
        return WorkflowSuggest.suggestions(yaml: yaml, file: file, xcodeMajor: xcode ?? nil)
    }
    var all: [WorkflowSuggestion] = []
    for url in found.files { all += suggestions(readWorkflow(url), relativePath(url, to: found.root)) }
    if !applying {
        if o.flags.contains("--json") {
            jsonOut(["root": found.root.path, "suggestions": all.map {
                ["id": $0.id, "file": $0.file, "job": $0.job ?? "", "title": $0.title, "reason": $0.reason, "diff": $0.diff] as [String: Any]
            }])
            return
        }
        if all.isEmpty { out("No suggestions for \(found.files.count) workflow file(s)."); return }
        for s in all { out("\(s.title)\n  \(s.reason)\n  id: \(s.id)\n\(s.diff)\n") }
        out("Apply one with `noodle workflows suggest \(o.positional.first ?? ".") --apply <id> --write`.")
        return
    }
    let wanted = Set(o.values["--apply"] ?? [])
    let unknown = wanted.subtracting(all.map(\.id))
    guard unknown.isEmpty else { die("no suggestion with id \(unknown.sorted().joined(separator: ", "))", code: 2) }
    for url in found.files {
        let file = relativePath(url, to: found.root), before = readWorkflow(url)
        var text = before
        // Each edit is made on the text the previous one left, so two edits to one file never clash.
        // Capped, so suggestions that kept offering each other could never loop.
        for _ in 0..<WorkflowSuggestion.Kind.allCases.count * 8 {
            guard let next = suggestions(text, file).first(where: { o.flags.contains("--all") || wanted.contains($0.id) }) else { break }
            text = next.after
        }
        guard text != before else { continue }
        if let refusal = WorkflowSuggest.refusal(before: before, after: text) { die("\(file): not written, \(refusal).") }
        out(LineDiff.unified(file: file, before: before, after: text))
        guard o.flags.contains("--write") else { continue }
        do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { die("cannot write \(url.path): \(error.localizedDescription)") }
        out("Wrote \(file).")
    }
    if !o.flags.contains("--write") { out("Nothing written. Add --write to save these changes.") }
}
