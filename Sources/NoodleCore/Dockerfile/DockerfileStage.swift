import Foundation

/// An image reference as written after `FROM`: `name[:tag][@digest]`.
public struct DockerfileImage: Sendable, Equatable {
    public let reference: String
    public let repository: String
    public let tag: String?
    public let digest: String?

    public init(_ reference: String) {
        self.reference = reference
        let parts = reference.split(separator: "@", maxSplits: 1)
        digest = parts.count == 2 ? String(parts[1]) : nil
        let name = String(parts.first ?? "")
        // A colon before the last slash is a registry port, not a tag.
        if let colon = name.lastIndex(of: ":"), name[colon...].contains("/") == false {
            repository = String(name[..<colon])
            tag = String(name[name.index(after: colon)...])
        } else {
            repository = name
            tag = nil
        }
    }

    /// The Docker Hub official image name (`node` for `node`, `library/node` or `docker.io/library/node`), else nil.
    public var officialName: String? {
        let lower = repository.lowercased()
        for prefix in ["docker.io/library/", "index.docker.io/library/", "library/"] where lower.hasPrefix(prefix) {
            return String(lower.dropFirst(prefix.count))
        }
        return lower.contains("/") ? nil : lower
    }

    /// Unknown until build time, so no rule judges it.
    public var usesVariable: Bool { reference.contains("$") }
}

/// One `FROM` and the instructions under it.
public struct DockerfileStage: Sendable {
    public let index: Int
    /// The `AS` name, lower-cased.
    public let name: String?
    public let image: DockerfileImage
    public let from: DockerfileInstruction
    public let instructions: [DockerfileInstruction]
    /// The earlier stage this one starts from, when `FROM` names a stage instead of an image.
    public let parent: Int?

    static func stages(of instructions: [DockerfileInstruction]) -> [DockerfileStage] {
        var stages: [DockerfileStage] = []
        for from in instructions where from.keyword == "FROM" {
            let words = from.body.split(whereSeparator: \.isWhitespace).map(String.init)
            let image = DockerfileImage(words.first ?? "")
            let name = words.count >= 3 && words[1].lowercased() == "as" ? words[2].lowercased() : nil
            let parent = stages.last { $0.name == image.reference.lowercased() }?.index
            let index = stages.count
            stages.append(DockerfileStage(index: index, name: name, image: image, from: from,
                                          instructions: instructions.filter { $0.stage == index && $0.keyword != "FROM" },
                                          parent: parent))
        }
        return stages
    }

    /// RUN instructions of this stage.
    public var runs: [DockerfileInstruction] { instructions.filter { $0.keyword == "RUN" } }
}

extension [DockerfileStage] {
    /// The final stage and every stage it starts from: what ends up in the built image.
    var shipped: Set<Int> {
        var result: Set<Int> = []
        var current = last
        while let stage = current, result.insert(stage.index).inserted {
            current = stage.parent.map { self[$0] }
        }
        return result
    }
}
