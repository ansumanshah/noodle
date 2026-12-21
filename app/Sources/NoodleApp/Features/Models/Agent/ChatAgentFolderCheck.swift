import Foundation
import NoodleModels

/// What may be copied for the agent, checked before anything is copied.
enum ChatAgentFolderCheck {
    struct Plan: Equatable {
        /// Folders to create, parents first.
        var folders: [String] = []
        /// Files, links and skipped dependency folders to copy as they are.
        var items: [String] = []
        /// Secret-looking files and folders left out.
        var secrets: [String] = []
    }

    /// Names that usually hold keys or tokens. Matched on each file or folder name at any depth.
    static func isSecret(_ name: String) -> Bool {
        let exact: Set<String> = [".aws", ".ssh", ".gnupg", ".npmrc", ".netrc", ".pypirc", ".docker", ".git-credentials"]
        let suffixes = [".pem", ".key", ".p12", ".pfx"]
        return exact.contains(name) || name.hasPrefix(".env") || name.hasPrefix("id_") || suffixes.contains { name.hasSuffix($0) }
    }

    /// Refuses `/`, the home folder, and any folder that is, contains or sits inside Noodle's data.
    static func refuse(_ source: URL, protected: [URL]) throws {
        let path = source.path
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
        guard path != "/", path != home, path.split(separator: "/").count > 1,
              !source.pathComponents.contains(where: isSecret) else {
            throw ModelToolError(String(localized: "Pick a project folder, not the whole disk, your home folder or a folder of keys."))
        }
        for guarded in protected.map({ $0.standardizedFileURL.resolvingSymlinksInPath().path }) {
            if guarded == path || guarded.hasPrefix(path + "/") || path.hasPrefix(guarded + "/") {
                throw ModelToolError(String(localized: "That folder holds Noodle’s own data, so the agent can’t use it. Pick a project folder."))
            }
        }
    }

    /// Walks `source` without following links, skipping secrets, and counts what would be copied against the caps.
    static func plan(_ source: URL, includeSecrets: Bool, maximumFiles: Int = ChatAgentWorkspace.maximumFiles,
                     maximumBytes: Int64 = ChatAgentWorkspace.maximumBytes) throws -> Plan {
        let fm = FileManager.default
        var plan = Plan()
        var files = 0
        var bytes: Int64 = 0
        var pending = [""]
        while let relative = pending.popLast() {
            let directory = relative.isEmpty ? source.path : source.path + "/" + relative
            for name in try fm.contentsOfDirectory(atPath: directory).sorted() {
                let path = relative.isEmpty ? name : relative + "/" + name
                // The copy's history stays behind: a remote URL or config there can carry a token.
                if name == ".git" { continue }
                if !includeSecrets, isSecret(name) { plan.secrets.append(path); continue }
                let attributes = try fm.attributesOfItem(atPath: source.path + "/" + path)
                let type = attributes[.type] as? FileAttributeType
                if type == .typeDirectory, !ChatAgentWorkspace.skipped.contains(name) {
                    plan.folders.append(path)
                    pending.append(path)
                    continue
                }
                plan.items.append(path)
                if ChatAgentWorkspace.skipped.contains(name) { continue }
                files += 1
                bytes += (attributes[.size] as? NSNumber)?.int64Value ?? 0
                guard files <= maximumFiles, bytes <= maximumBytes else {
                    throw ModelToolError(String(localized: "The folder has more than \(ChatAgentWorkspace.maximumFiles) files or 2 GB. Pick a smaller folder."))
                }
            }
        }
        return plan
    }
}
