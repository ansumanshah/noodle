import Foundation

/// The git checkout that holds a folder, read from the files git writes (no `git` process), for one
/// Compose stack per worktree (ADR 0034).
public struct GitCheckout: Hashable, Sendable {
    /// Top folder of this worktree or main checkout.
    public let root: String
    /// The repository's shared `.git` folder; the same for every worktree of one repository.
    public let commonDirectory: String
    /// git's own name for a linked worktree, unique within the repository; nil in the main checkout.
    public let worktree: String?
    /// Branch name, or a short commit when the head is detached.
    public let branch: String?

    public var repository: String {
        let url = URL(fileURLWithPath: commonDirectory)
        let name = url.lastPathComponent == ".git" ? url.deletingLastPathComponent().lastPathComponent : url.lastPathComponent
        return name.hasSuffix(".git") ? String(name.dropLast(4)) : name
    }

    /// A Compose project name no other worktree of this repository gets.
    public var projectName: String {
        let raw = [repository, worktree].compactMap { $0 }.joined(separator: "-").lowercased()
        let safe = String(raw.map { "abcdefghijklmnopqrstuvwxyz0123456789_-".contains($0) ? $0 : "-" }.drop { $0 == "-" || $0 == "_" })
        return safe.isEmpty ? "stack" : safe
    }

    /// The repository opted in with `git config noodle.ports auto`: a taken published port moves to a free one.
    public var movesTakenPorts: Bool {
        guard let config = try? String(contentsOfFile: commonDirectory + "/config", encoding: .utf8) else { return false }
        var inSection = false, auto = false
        for line in config.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces).lowercased()
            if text.hasPrefix("[") { inSection = text == "[noodle]"; continue }
            let pair = text.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if inSection, pair.first == "ports" { auto = pair.last == "auto" }
        }
        return auto
    }

    /// nil when the folder is gone or not inside a checkout.
    public init?(directory: String) {
        let files = FileManager.default
        var isDirectory: ObjCBool = false
        guard directory.hasPrefix("/"), files.fileExists(atPath: directory, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
        var folder = URL(fileURLWithPath: directory).resolvingSymlinksInPath()
        while !files.fileExists(atPath: folder.path + "/.git", isDirectory: &isDirectory) {
            if folder.path == "/" { return nil }
            folder.deleteLastPathComponent()
        }
        func line(_ path: String) -> String? {
            (try? String(contentsOfFile: path, encoding: .utf8))?.split(whereSeparator: \.isNewline).first.map(String.init)
        }
        func absolute(_ path: String, from base: URL) -> URL {
            (path.hasPrefix("/") ? URL(fileURLWithPath: path) : base.appendingPathComponent(path)).standardizedFileURL
        }
        var gitDirectory = folder.appendingPathComponent(".git")
        if !isDirectory.boolValue {
            guard let pointer = line(gitDirectory.path), pointer.hasPrefix("gitdir: ") else { return nil }
            gitDirectory = absolute(String(pointer.dropFirst(8)), from: folder)
        }
        let shared = line(gitDirectory.path + "/commondir")
        root = folder.path
        commonDirectory = shared.map { absolute($0, from: gitDirectory).path } ?? gitDirectory.path
        worktree = shared == nil ? nil : gitDirectory.lastPathComponent
        let head = line(gitDirectory.path + "/HEAD")
        branch = head.map { $0.hasPrefix("ref: refs/heads/") ? String($0.dropFirst(16)) : String($0.prefix(9)) }
    }
}
