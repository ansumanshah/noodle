import Foundation

/// A Compose project as the models' access rules know it (ADR 0043). The folder counts too: another project may have the
/// same name.
public struct ModelProject: Codable, Hashable, Sendable {
    public let name: String
    public let folder: String

    public init(name: String, folder: String) { self.name = name; self.folder = folder }

    init?(labels: [String: String]?) {
        guard let name = labels?["com.docker.compose.project"], !name.isEmpty else { return nil }
        self.init(name: name, folder: labels?["com.docker.compose.project.working_dir"] ?? "")
    }
}

/// Who called the Model Runner API: the relay writes this line before the container's first byte.
public struct ModelCaller: Equatable, Sendable {
    /// The container's address, or nil when the connection did not come through the relay.
    public let address: String?
    /// The caller has to show the key in the address it calls.
    public let hasKey: Bool

    public init(address: String?, hasKey: Bool) { self.address = address; self.hasKey = hasKey }

    public static let longestLine = 32
    var line: Data { Data("\(address ?? "-") \(hasKey ? "key" : "name")\n".utf8) }
    /// The same text without its line end; also the value of the header that carries it to the routes.
    public var text: String { String(decoding: line.dropLast(), as: UTF8.self) }

    public init?(text: String) {
        let words = text.split(separator: " ", omittingEmptySubsequences: false)
        guard text.utf8.count < Self.longestLine, words.count == 2, words[1] == "key" || words[1] == "name", !words[0].isEmpty else { return nil }
        self.init(address: words[0] == "-" ? nil : String(words[0]), hasKey: words[1] == "key")
    }
}
