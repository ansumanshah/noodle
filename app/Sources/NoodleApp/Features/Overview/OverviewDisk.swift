import Foundation
import NoodleCore

extension Notification.Name {
    /// Posted after an explicit Refresh, so the Overview reads the disk figures again.
    static let overviewRefresh = Notification.Name("dev.noodle.overview.refresh")
}

/// Disk numbers for the Overview, from the daemon's `GET /noodle/storage`. `reclaimable` is exactly what Clean Up frees:
/// what Docker's standard prune removes (stopped containers, images with no tag and no digest that no remaining container
/// uses, unused networks), never volumes or tagged images.
struct OverviewDisk: Equatable, Sendable {
    var used = 0
    var reclaimable = 0
    var stoppedContainers = 0
    var untaggedImages = 0
    /// The storage bar, in order; empty in older demo data.
    var segments: [StorageUsage.Segment] = []
    var location = ""
    /// Removable things count even when the daemon reports no bytes for them.
    var canClean: Bool { reclaimable > 0 || stoppedContainers > 0 || untaggedImages > 0 }
    var showsNotice: Bool { Int64(reclaimable) > StorageUsage.noticeBytes }

    /// What Clean Up would remove, in plain words.
    var summary: String {
        var parts: [String] = []
        if stoppedContainers > 0 { parts.append(stoppedContainers == 1 ? String(localized: "1 stopped container") : String(localized: "\(String(stoppedContainers)) stopped containers")) }
        if untaggedImages > 0 { parts.append(untaggedImages == 1 ? String(localized: "1 untagged image") : String(localized: "\(String(untaggedImages)) untagged images")) }
        parts.append(String(localized: "unused networks"))
        return parts.joined(separator: ", ")
    }
}

extension OverviewDisk {
    init(_ usage: StorageUsage) {
        self.init(used: Int(usage.total), reclaimable: Int(usage.reclaimable), stoppedContainers: usage.stoppedContainers,
                  untaggedImages: usage.untaggedImages, segments: usage.segments, location: usage.location)
    }
}

enum OverviewDiskSource {
    /// One daemon call, made when the Overview asks; never on a timer.
    static func load(socketPath: String) async -> OverviewDisk? {
        guard let r = try? await DockerSocket(path: socketPath).request("GET", "/noodle/storage", timeout: 120), r.status < 300,
              let usage = try? JSONDecoder().decode(StorageUsage.self, from: r.body) else { return nil }
        return OverviewDisk(usage)
    }

    /// Demo mode has no daemon, so the same numbers come from the demo lists.
    static func demo(images: [ImageSummary], containers: [ContainerSummary]) -> OverviewDisk {
        let layers = Int64(images.reduce(0) { $0 + $1.size })
        let usage = StorageUsage.split(
            folder: .init(total: layers, engine: layers, models: 0), layers: layers,
            images: images.map { .init(id: $0.id, dangling: isDangling(tags: $0.repoTags, digests: nil) && $0.containers <= 0, size: Int64($0.size)) },
            containers: containers.map { .init(running: $0.isRunning, imageID: "", size: 0) }, volumes: 0)
        return OverviewDisk(usage)
    }

    /// The image store prunes only an image with no tag and no digest. The daemon lists the placeholders
    /// `<none>:<none>` and `<none>@<none>` for the missing half, which are not real references.
    static func isDangling(tags: [String]?, digests: [String]?) -> Bool {
        (tags ?? []).allSatisfy { $0.hasPrefix("<none>") } && (digests ?? []).allSatisfy { $0.hasPrefix("<none>") }
    }

    /// Docker's standard prune: containers, dangling images, networks, then a disk trim. Returns the bytes pruned.
    static func cleanUp(socketPath: String) async throws -> Int {
        let socket = DockerSocket(path: socketPath)
        var freed = 0
        for target in ["/containers/prune", "/images/prune?filters=%7B%22dangling%22%3A%5B%22true%22%5D%7D", "/networks/prune"] {
            let r = try await socket.request("POST", target, timeout: 120)
            guard r.status < 300 else { throw HTTPFailure(status: r.status, message: DockerSocket.errorMessage(r.body)) }
            freed += ((try? JSONSerialization.jsonObject(with: r.body) as? [String: Any])?["SpaceReclaimed"] as? NSNumber)?.intValue ?? 0
        }
        // Pruned blocks stay in data.img until the guest trims them (ADR 0026). The quiet-window trim is the fallback.
        _ = try? await socket.request("POST", "/noodle/disk/reclaim", timeout: 600)
        return freed
    }
}
