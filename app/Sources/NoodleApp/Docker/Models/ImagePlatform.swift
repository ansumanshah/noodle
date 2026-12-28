import Foundation

/// One version of an image: a tag can hold one for ARM and one for Intel, each with an ID of its own.
struct ImagePlatform: Identifiable, Hashable, Sendable, Decodable {
    var id: String
    var os: String
    var architecture: String
    var variant: String?
    var size: Int
    var containers: Int

    init(id: String, os: String = "linux", architecture: String, variant: String? = nil, size: Int, containers: Int = 0) {
        self.id = id; self.os = os; self.architecture = architecture; self.variant = variant; self.size = size
        self.containers = containers
    }

    private enum Key: String, CodingKey {
        case id = "ID", data = "ImageData", platform = "Platform", size = "Size", unpacked = "Unpacked", containers = "Containers", os, architecture, variant
    }
    init(from decoder: Decoder) throws {
        let entry = try decoder.container(keyedBy: Key.self)
        let data = try entry.nestedContainer(keyedBy: Key.self, forKey: .data)
        let platform = try data.nestedContainer(keyedBy: Key.self, forKey: .platform)
        id = try entry.decode(String.self, forKey: .id)
        os = try platform.decode(String.self, forKey: .os)
        architecture = try platform.decode(String.self, forKey: .architecture)
        variant = try platform.decodeIfPresent(String.self, forKey: .variant)
        size = try data.nestedContainer(keyedBy: Key.self, forKey: .size).decode(Int.self, forKey: .unpacked)
        containers = try data.decodeIfPresent([String].self, forKey: .containers)?.count ?? 0
    }

    var label: String {
        switch architecture {
        case "arm64": "ARM"
        case "amd64": "Intel"
        default: name
        }
    }
    /// What `docker run --platform` takes. The usual variant of a 64-bit chip is left out.
    var name: String {
        let base = "\(os)/\(architecture)"
        guard let variant, !variant.isEmpty, architecture != "arm64", architecture != "amd64" else { return base }
        return "\(base)/\(variant)"
    }
}

extension ImageSummary {
    /// True for a container made from any version of this image.
    func isUsed(by container: ContainerSummary) -> Bool {
        guard !container.imageID.isEmpty else { return repoTags.contains(container.image) || container.image == id }
        return container.imageID == id || platforms.contains { $0.id == container.imageID }
    }

    /// The size behind each image ID. A container runs one version, so it gets that version's size and not the tag's total.
    static func sizes(_ images: [ImageSummary]) -> [String: Int] { versions(images).mapValues(\.size) }

    /// Size and containers of every version, each counted once even when several tags hold it.
    static func versions(_ images: [ImageSummary]) -> [String: (size: Int, containers: Int)] {
        Dictionary(images.flatMap { image in
            image.platforms.isEmpty ? [(image.id, (image.size, image.containers))] : image.platforms.map { ($0.id, ($0.size, $0.containers)) }
        }, uniquingKeysWith: { first, _ in first })
    }
}
