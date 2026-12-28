import Foundation

/// A set of tools (an MCP server) that Noodle runs in a container of its own and offers to chats and Agent.
struct ToolServer: Codable, Identifiable, Equatable, Sendable {
    /// Where the program comes from. Packages are downloaded once, into a volume, before the server ever starts.
    enum Source: String, Codable, Sendable { case image, npm, python }

    /// What the running server may reach. Never this Mac or the local network, whatever is chosen.
    enum Network: Codable, Equatable, Sendable { case off, sites([String]), internet }

    /// A folder on this Mac, or a named volume, inside the container.
    struct Mount: Codable, Equatable, Hashable, Sendable {
        var source: String
        var target: String
        var writable = false
        var isFolder: Bool { source.hasPrefix("/") }
    }

    /// One tool as the server described it, kept so a chat can offer it before the server runs.
    struct Tool: Codable, Equatable, Identifiable, Sendable {
        let name: String
        let description: String
        /// JSON Schema of its arguments.
        let schema: String
        var id: String { name }
        /// The server chose the name, so it is shown on one line with nothing hidden in it.
        var shownName: String { String(ChatAgentPolicy.visible(name.split(whereSeparator: \.isNewline).joined(separator: " ")).prefix(80)) }
    }

    var id = UUID()
    var name: String
    var source = Source.image
    var image: String
    var entrypoint: String?
    var command: [String] = []
    /// Names of its environment values. The values are in the Keychain (`ToolServerSecrets`).
    var variables: [String] = []
    var network = Network.off
    var mounts: [Mount] = []
    /// Offered to chats.
    var on = true
    var tools: [Tool] = []
    /// Tools the person turned off.
    var hidden: Set<String> = []
    /// Its packages are in the volume.
    var downloaded = false

    static let nodeImage = "docker.io/library/node:24-slim"
    static let pythonImage = "ghcr.io/astral-sh/uv:python3.13-bookworm-slim"

    /// The command line as the person gave it, for the page and for editing.
    var commandLine: String { ToolServerCommand.join((entrypoint.map { [$0] } ?? []) + command) }
    var offered: [Tool] { on ? tools.filter { !hidden.contains($0.name) } : [] }

    /// What a chat calls a tool: the server's name first, so two servers can both have a `search`. At most 64 characters
    /// of letters, digits, `_` and `-`, which is what model APIs accept.
    func callName(_ tool: String) -> String {
        func clean(_ text: String) -> String {
            String(text.unicodeScalars.map { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_") ? Character($0) : "_" })
        }
        let prefix = String(clean(name.lowercased()).prefix(20)) + "__"
        return prefix + clean(tool).suffix(64 - prefix.count)
    }

    /// About how many tokens its tools take in every message: local models have small contexts. Four bytes a token.
    var estimatedTokens: Int { offered.reduce(0) { $0 + ($1.name.utf8.count + $1.description.utf8.count + $1.schema.utf8.count + 40) / 4 } }

    /// The volume its packages live in. A volume per server, so one server's packages never reach another's.
    var volume: String { "noodle-tools-\(id.uuidString.lowercased().prefix(8))" }
}

extension ToolServer.Network {
    /// `api.github.com, example.com:8443` → sites, or the entry that is not one.
    static func parse(sites text: String) throws -> Self {
        let items = text.lowercased().split(whereSeparator: { ", \n\t".contains($0) }).map(String.init)
        for item in items {
            let parts = item.split(separator: ":", omittingEmptySubsequences: false)
            let labels = parts[0].split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count <= 2, parts.count == 1 || UInt16(parts[1]) != nil, labels.count >= 2, UInt8(labels[labels.count - 1]) == nil,
                  labels.allSatisfy({ !$0.isEmpty && $0.count <= 63 && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }) else {
                throw ToolServerProblem(String(localized: "“\(item)” is not a site name. Write names like api.github.com, without https:// or *."))
            }
        }
        guard items.count <= ToolServerNetwork.maximumSites else {
            throw ToolServerProblem(String(localized: "At most \(ToolServerNetwork.maximumSites) sites. Use Internet for more."))
        }
        return items.isEmpty ? .off : .sites(items)
    }
}

/// A plain reason something about a tool server did not work.
struct ToolServerProblem: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
