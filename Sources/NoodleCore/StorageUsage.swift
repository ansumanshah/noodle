import Foundation

/// What uses Noodle's data folder on this Mac, as one bar. Computed by the daemon on request (`GET /noodle/storage`),
/// never on a timer. `reclaimable` is exactly what Clean Up frees: stopped containers and images with no tag and no
/// digest that no running container uses. Volumes and tagged images are never counted as unused.
public struct StorageUsage: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case images, containers, volumes, buildCache, models, unused, other
    }
    public struct Segment: Codable, Sendable, Equatable {
        public var kind: Kind
        public var bytes: Int64
        public init(kind: Kind, bytes: Int64) { self.kind = kind; self.bytes = bytes }
    }
    public struct Image: Sendable {
        public var id: String, dangling: Bool, size: Int64
        public init(id: String, dangling: Bool, size: Int64) { self.id = id; self.dangling = dangling; self.size = size }
    }
    public struct Container: Sendable {
        public var running: Bool, imageID: String, size: Int64
        public init(running: Bool, imageID: String, size: Int64) { self.running = running; self.imageID = imageID; self.size = size }
    }

    /// The data folder's size on the Mac; the segments add up to exactly this.
    public var total: Int64 = 0
    /// Every kind, in bar order, zeros included.
    public var segments: [Segment] = []
    public var reclaimable: Int64 = 0
    public var stoppedContainers = 0
    public var untaggedImages = 0
    /// Where the data folder lives, so the app shows the same path the CLI moves.
    public var location = ""

    public init() {}

    /// The free-space notice shows above 2 GB (binary, as the app formats bytes).
    public static let noticeBytes: Int64 = 2 << 30
    public var showsNotice: Bool { reclaimable > Self.noticeBytes }

    public func bytes(_ kind: Kind) -> Int64 { segments.first { $0.kind == kind }?.bytes ?? 0 }

    /// Where the bytes really are on the Mac, from one walk of the data folder.
    public struct Folder: Sendable, Equatable {
        /// The whole folder.
        public var total: Int64
        /// What holds images, containers and volumes: `data.img`, `privileged/` and the `blobs/` cache.
        public var engine: Int64
        public var models: Int64
        public init(total: Int64, engine: Int64, models: Int64) { self.total = total; self.engine = engine; self.models = models }
    }

    /// Clean Up removes stopped containers first, then images nothing uses, so an image counts as unused when only
    /// stopped containers still point at it. `layers` is the deduplicated unpacked size of every image.
    /// The Docker numbers are sizes inside the Linux disk, which `folder.engine` already holds on the Mac: they divide
    /// that space and are scaled down when they report more than it, so the parts never add up to more than the total.
    public static func split(folder: Folder, layers: Int64, images: [Image], containers: [Container], volumes: Int64) -> StorageUsage {
        var u = StorageUsage()
        var staying = Set<String>(), running: Int64 = 0, unused: Int64 = 0, unusedImages: Int64 = 0
        for c in containers {
            if c.running { staying.insert(c.imageID); running += max(0, c.size) } else { u.stoppedContainers += 1; unused += max(0, c.size) }
        }
        for i in images where i.dangling && !staying.contains(i.id) {
            u.untaggedImages += 1; unusedImages += max(0, i.size)
        }
        let total = max(0, folder.total), models = min(max(0, folder.models), total)
        let engine = min(max(0, folder.engine), total - models)
        var docker: [(Kind, Int64)] = [(.images, max(0, layers - unusedImages)), (.containers, running), (.volumes, max(0, volumes)),
                                       (.buildCache, 0), (.unused, unused + unusedImages)]
        let reported = docker.reduce(0) { $0 + $1.1 }
        if reported > engine {
            let scale = reported > 0 ? Double(engine) / Double(reported) : 0
            docker = docker.map { ($0.0, Int64(Double($0.1) * scale)) }
        }
        let bytes = Dictionary(uniqueKeysWithValues: docker + [(.models, models)])
        let named = bytes.values.reduce(0, +)
        u.segments = Kind.allCases.map { Segment(kind: $0, bytes: $0 == .other ? max(0, total - named) : bytes[$0] ?? 0) }
        u.reclaimable = bytes[.unused] ?? 0
        u.total = total
        return u
    }

    /// One walk of the data folder: allocated bytes of each top-level entry (a sparse `data.img` counts what it holds).
    /// Call it off any event loop.
    public static func allocatedByTopLevel(of folder: URL) -> [String: Int64] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return Dictionary(uniqueKeysWithValues: names.map { ($0, allocatedBytes(of: folder.appendingPathComponent($0))) })
    }

    /// Bytes a folder occupies on disk (allocated blocks, so a sparse `data.img` counts what it really holds).
    /// `linkedOnce` counts a file with several hard links in the folder once, as `du` does. Leave it off to size a copy,
    /// which writes each link out in full.
    /// Walks the whole tree: call it off any event loop.
    public static func allocatedBytes(of folder: URL, linkedOnce: Bool = false) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey, .linkCountKey, .fileResourceIdentifierKey]
        var seen = Set<NSObject>()
        if let v = try? folder.resourceValues(forKeys: Set(keys)), v.isRegularFile == true { return Int64(v.totalFileAllocatedSize ?? 0) }
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walk {
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            if linkedOnce, (v.linkCount ?? 1) > 1, let file = v.fileResourceIdentifier as? NSObject, !seen.insert(file).inserted { continue }
            total += Int64(v.totalFileAllocatedSize ?? 0)
        }
        return total
    }
}
