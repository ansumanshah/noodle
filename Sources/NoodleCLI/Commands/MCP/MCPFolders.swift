import Foundation
import NoodleCore

/// The folders `noodle mcp` may read, kept in `$NOODLE_HOME/mcp.json` and empty until the user adds one. Separate from
/// `noodle share`, so approving a folder for containers does not hand it to every agent (ADR 0028).
struct MCPFolders {
    let file: URL
    let home: String

    struct Refused: LocalizedError { let errorDescription: String? }

    var stored: [String] {
        guard let data = try? Data(contentsOf: file),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return object["directories"] as? [String] ?? []
    }

    /// Stored folders that still have their canonical spelling: one later replaced by a symlink, moved or deleted
    /// drops out, the same rule the engine applies to approved folders (`VMSettings.approvesPath`).
    var usable: [String] { stored.filter { (try? VMSettings.canonicalDirectory($0)) == $0 && !isTooBroad($0) } }

    /// `/` and the home folder itself would hand an agent everything, keys and tokens included.
    func isTooBroad(_ canonical: String) -> Bool {
        canonical == "/" || canonical == ((try? VMSettings.canonicalDirectory(home)) ?? home)
    }

    func add(_ path: String) throws -> String {
        guard let canonical = try? VMSettings.canonicalDirectory(path) else {
            throw Refused(errorDescription: "choose an existing absolute folder: \(path)")
        }
        guard !isTooBroad(canonical) else {
            throw Refused(errorDescription: "\(canonical) would let agents read everything in it. Add a project folder instead.")
        }
        if !stored.contains(canonical) { try save(stored + [canonical]) }
        return canonical
    }

    func remove(_ path: String) throws -> String {
        let canonical = path.hasPrefix("/") ? URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path : path
        try save(stored.filter { $0 != canonical && $0 != path })
        return canonical
    }

    private func save(_ folders: [String]) throws {
        let data = try JSONSerialization.data(withJSONObject: ["directories": folders], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try PrivateFile.write(data + Data("\n".utf8), to: file)
    }

    /// What `noodle mcp install` says about access.
    var summary: String {
        let folders = usable
        guard !folders.isEmpty else {
            return "No folders are readable yet. Add one with: noodle mcp folders add <absolute-folder>"
        }
        return "Agents can read: " + folders.joined(separator: ", ")
    }
}
