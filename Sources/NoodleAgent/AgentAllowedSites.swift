import Darwin
import Foundation

/// Sites a person allowed for one project's agent runs. Kept in Noodle's own folder, never in the project: a run can
/// change the project, so a list there would let an agent allow itself more.
public struct AgentAllowedSites: Sendable {
    private let file: URL
    public init(noodleRoot: URL) { file = noodleRoot.appendingPathComponent("agent-allowed-sites.json") }

    /// The folder's real path, so a link to a project shares its list and the same name elsewhere does not.
    private static func key(_ folder: URL) -> String { folder.standardizedFileURL.resolvingSymlinksInPath().path }

    /// Empty when nothing was ever allowed. An unreadable list is an error: rewriting it would lose the other projects.
    private func read() throws -> [String: [String]] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        guard let all = try? JSONDecoder().decode([String: [String]].self, from: Data(contentsOf: file)) else {
            throw AgentError.invalid("the list of allowed sites cannot be read: \(file.path)")
        }
        return all
    }

    public func hosts(for folder: URL) throws -> [String] { try read()[Self.key(folder)] ?? [] }

    public func allow(_ host: String, for folder: URL) throws {
        try AgentRunConfig.validateHost(host)
        try change(folder) { hosts in if !hosts.contains(host.lowercased()) { hosts.append(host.lowercased()) } }
    }

    /// False when the site was not on the list.
    @discardableResult
    public func remove(_ host: String, for folder: URL) throws -> Bool {
        var found = false
        try change(folder) { hosts in
            found = hosts.contains(host.lowercased())
            hosts.removeAll { $0 == host.lowercased() }
        }
        return found
    }

    private func change(_ folder: URL, _ edit: (inout [String]) -> Void) throws {
        // One change at a time: two commands at once would otherwise lose one of them.
        let lock = open(file.path + ".lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw AgentError.busy("cannot open the lock for the list of allowed sites") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { throw AgentError.busy("cannot lock the list of allowed sites") }
        var all = try read()
        var hosts = all[Self.key(folder)] ?? []
        edit(&hosts)
        all[Self.key(folder)] = hosts.isEmpty ? nil : hosts
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(all).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// Splits what a run was refused (`name:port`) into names that can be allowed and the rest. The names come from inside
    /// the sandbox, so only exact DNS names on the HTTPS port are ever offered in a command. `refused` were allowed already
    /// and failed for another reason, so allowing them again would not help.
    public static func offers(_ blocked: [String], allowed: [String] = []) -> (sites: [String], others: [String], refused: [String]) {
        var sites: [String] = [], others: [String] = [], refused: [String] = []
        for entry in blocked {
            let parts = entry.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            let name = parts[0].lowercased()
            if parts.count == 1 || (parts.count == 2 && parts[1] == "443"), (try? AgentRunConfig.validateHost(name)) != nil {
                if allowed.contains(name) {
                    if !refused.contains(name) { refused.append(name) }
                } else if !sites.contains(name) { sites.append(name) }
            } else if !others.contains(entry) { others.append(entry) }
        }
        return (sites, others, refused)
    }
}
