import Foundation

/// One Compose project and whether it may use the models without a key (ADR 0043), from `GET /noodle/models/projects`.
public struct ModelProjectAccess: Codable, Hashable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable {
        /// Its Compose file has `models:`.
        case asked
        /// The person said yes.
        case allowed
        /// The person said no, which also counts for `models:`.
        case refused
        /// It was turned away and nobody decided yet.
        case waiting
    }
    public let name: String
    public let folder: String
    public let state: State

    public init(name: String, folder: String, state: State) { self.name = name; self.folder = folder; self.state = state }
    public var id: [String] { [name, folder] }
    public var mayUseModels: Bool { state == .asked || state == .allowed }
}
