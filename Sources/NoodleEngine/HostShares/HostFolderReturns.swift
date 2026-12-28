import CoreServices
import Foundation
import NoodleCore

/// Says when a bound Mac folder may be back at its path after it was moved away.
///
/// A folder's own files come back to the container by themselves, but a mount inside it (`-v .:/app -v deps:/app/deps`)
/// does not: Linux drops it once a lookup fails while the folder is away. So this watches only the folders of running
/// containers that have such a mount, and no stream exists without one.
final class HostFolderReturns: @unchecked Sendable {
    private struct Folder: Equatable { var path: String, id: HostShareKey.FolderID }

    private let queue = DispatchQueue(label: "app.noodle.hostreturns", qos: .userInitiated)
    private let sink: @Sendable (String) -> Void
    private var folders: [String: [Folder]] = [:]   // container id -> folders with a mount inside (guarded by queue)
    private var stream: FSEventStreamRef?
    private var watched: [String] = []
    private var away: Set<String> = []             // watched paths where the folder was missing at the last look

    /// `sink` gets the container id. It can come more than once for one move, also when nothing was lost.
    init(sink: @escaping @Sendable (String) -> Void) { self.sink = sink }

    /// Bind folders that have another mount inside them. `mounts` still hold host paths.
    static func foldersWithMountsInside(_ mounts: [GuestMount]) -> [String] {
        mounts.filter { bind in
            bind.kind == "bind" && mounts.contains { $0.target.hasPrefix(bind.target.hasSuffix("/") ? bind.target : bind.target + "/") && $0.target != bind.target }
        }.map(\.source)
    }

    func add(containerID: String, mounts: [GuestMount]) {
        let found: [Folder] = Self.foldersWithMountsInside(mounts).compactMap { source in
            // FSEvents works with real paths (/private/tmp).
            guard let raw = realpath(source, nil) else { return nil }
            defer { free(raw) }
            let path = String(cString: raw)
            return HostShareKey.id(of: path).map { Folder(path: path, id: $0) }
        }
        guard !found.isEmpty else { return }
        queue.async { [self] in folders[containerID] = found; restream() }
    }

    func remove(containerID: String) {
        queue.async { [self] in if folders.removeValue(forKey: containerID) != nil { restream() } }
    }

    // MARK: on queue

    private func restream() {
        let paths = Set(folders.values.joined().map(\.path)).sorted()
        if paths == watched { return }
        if let s = stream { FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s); stream = nil }
        watched = paths
        away.formIntersection(paths)
        guard !paths.isEmpty else { return }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, _, flags, _ in
            guard let info else { return }
            let moved = UnsafeBufferPointer(start: flags, count: count).contains { $0 & FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged) != 0 }
            if moved { Unmanaged<HostFolderReturns>.fromOpaque(info).takeUnretainedValue().look(moved: true) }
        }
        // WatchRoot reports a move of the folder or of any folder above it. The latency only gathers changes inside.
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagNoDefer)
        guard let s = FSEventStreamCreate(nil, callback, &ctx, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.2, flags) else { return }
        FSEventStreamSetDispatchQueue(s, queue)
        FSEventStreamStart(s)
        stream = s
        // A folder that came back while the stream was being replaced is not reported.
        look(moved: false)
    }

    /// Reports the folders that are at their path. When something else is removed there and the folder moved back in
    /// one go, FSEvents tells only about the removal, a moment too early: so a folder still missing is looked for twice more.
    /// `moved`: something just happened, so a folder that is there may have been away for a moment unseen.
    private func look(moved: Bool, again: [Int] = [300, 700]) {
        var missing = Set<String>()
        for (container, list) in folders {
            let gone = list.filter { HostShareKey.id(of: $0.path) != $0.id }.map(\.path)
            missing.formUnion(gone)
            if list.contains(where: { !gone.contains($0.path) && (moved || away.contains($0.path)) }) { sink(container) }
        }
        away = missing
        guard !missing.isEmpty, let wait = again.first else { return }
        queue.asyncAfter(deadline: .now() + .milliseconds(wait)) { [weak self] in self?.look(moved: false, again: Array(again.dropFirst())) }
    }
}
