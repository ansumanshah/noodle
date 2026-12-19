import CoreServices
import Foundation
import NoodleCore

/// Turns changes the Mac makes inside bind-mounted folders into inotify activity in the guest.
///
/// virtiofs never tells the guest kernel about host-side changes, so a watcher inside a container (webpack, vite,
/// nodemon, `tail -F`) hears nothing when an editor saves a file on the Mac. While at least one container with a
/// writable bind mount runs, this watches those folders with FSEvents and asks the agent to `chmod` the changed
/// path (and its folder) to the mode it already has. That is a no-op on disk, but the guest kernel reports it as
/// an attribute change, which every inotify consumer treats as "look again".
/// No stream exists while no such container runs, so an idle daemon has no extra wakeups. The guest keeps a stale
/// entry for a replaced file for 1 to 2 s, so a container that binds a folder less than `window` after the last
/// one left it (read-only binds included) reads what the Mac changed in between back from the FSEvents journal and
/// has it poked before the start goes on. Later than that there is nothing stale left and nothing to replay.
final class HostFileEvents: @unchecked Sendable {
    struct Root: Equatable {
        var key: String          // share key under /mnt/host, e.g. "k<24 hex>w", see HostShareKey
        var path: String         // host directory that is shared
        var only: String?        // single-file bind: only this path is forwarded
        var live = true          // writable: forwarded while the container runs. Read-only roots only take part in a replay.
        var since: FSEventStreamEventId = 0   // newest event when the container started
    }

    /// More distinct files than this in one batch (npm install, git checkout) are reported as folder changes only.
    static let fileLimit = 200
    static let flagMask = FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved
        | kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemModified)

    private let queue = DispatchQueue(label: "app.noodle.hostevents", qos: .userInitiated)
    private let sink: @Sendable ([String]) async -> Void
    private var pendingFiles = Set<String>(), pendingFolders = Set<String>()   // guarded by queue
    private var poking = false                                                // guarded by queue
    private var roots: [String: [Root]] = [:]      // container id -> roots (guarded by queue)
    private var stream: FSEventStreamRef?
    private var streamPaths: [String] = []
    private var lastEventID: FSEventStreamEventId = 0               // newest event the stream delivered
    /// folder -> where to replay from, and when it stopped being watched. DispatchTime does not run during Mac sleep.
    private var resume: [String: (id: FSEventStreamEventId, at: DispatchTime)] = [:]
    private var replaying = false                                   // journal replay not finished
    private var replayPaths = Set<String>()                         // folders being replayed
    private var readOnlyReplay = Set<String>()                      // read-only folders held in the stream just for the replay
    private var waiters: [Int: CheckedContinuation<Void, Never>] = [:]   // starts held until the replay has been poked
    private var nextWaiter = 0
    private var gate: Int?                                          // batch whose return releases the waiters
    private var sentBatches = 0, doneBatches = 0
    private let window: DispatchTimeInterval, cap: DispatchTimeInterval
    /// Events kept behind the newest one when a folder stops being watched: a quiet journal does not replay from far back.
    private static let margin: FSEventStreamEventId = 100_000
    /// What each forwarded path looked like. A chmod from `fs_poke` makes the Mac report the same path again with
    /// the old content flags still set, so flags cannot tell an echo from an edit; an unchanged signature can.
    private struct Signature: Equatable { var sec: Int, nsec: Int, size: Int64, ino: UInt64, exists: Bool }
    private var seen: [String: Signature] = [:]
    private static let seenLimit = 8192

    /// `window`: how long after a folder was last watched a new bind replays what changed. `cap`: the longest a start waits for that.
    init(window: DispatchTimeInterval = .seconds(5), cap: DispatchTimeInterval = .seconds(2), sink: @escaping @Sendable ([String]) async -> Void) {
        self.window = window; self.cap = cap; self.sink = sink
    }

    /// Register a started container's writable binds. `mounts` are the original (host path) mounts and
    /// `mapped` the same list after `setHostShares` rewrote their sources to `/mnt/host/<key>[/file]`.
    /// Returns once changes made while the folder was unwatched have been poked into the guest.
    func add(containerID: String, mounts: [GuestMount], mapped: [GuestMount]) async {
        var found: [Root] = []
        let started = FSEventsGetCurrentEventId()
        for (m, g) in zip(mounts, mapped) where m.kind == "bind" && g.source.hasPrefix("/mnt/host/") {
            let rel = g.source.dropFirst("/mnt/host/".count)
            let key = String(rel.split(separator: "/", maxSplits: 1).first ?? "")
            var isDir: ObjCBool = false
            guard !key.isEmpty, FileManager.default.fileExists(atPath: m.source, isDirectory: &isDir) else { continue }
            // FSEvents reports real paths (/private/tmp), and Foundation's symlink resolution strips /private.
            guard let real = realpath(m.source, nil).map({ raw -> String in defer { free(raw) }; return String(cString: raw) }) else { continue }
            let dir = isDir.boolValue ? real : (real as NSString).deletingLastPathComponent
            found.append(Root(key: key, path: dir, only: isDir.boolValue ? nil : real, live: !m.readOnly, since: started))
        }
        guard !found.isEmpty else { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async { [self, found] in
                roots[containerID] = found
                for r in found where !r.live && resume[r.path].map({ .now() < $0.at + window }) == true { readOnlyReplay.insert(r.path) }
                restream()
                // Wait only for a folder being replayed: one already streaming has nothing stale to catch up.
                guard (replaying || gate != nil), found.contains(where: { replayPaths.contains($0.path) }) else { return cont.resume() }
                let id = nextWaiter; nextWaiter += 1
                waiters[id] = cont
                // The cap holds whatever the journal or the sink does.
                queue.asyncAfter(deadline: .now() + cap) { [self] in release(id) }
            }
        }
    }

    /// The VM stopped: every share is gone.
    func removeAll() {
        queue.async { [self] in
            roots = [:]; seen = [:]; pendingFiles = []; pendingFolders = []; readOnlyReplay = []
            restream()
            resume = [:]   // restream() saved the paths it stopped watching; the guest cache is gone with the VM
            replaying = false; gate = nil; replayPaths = []
            for id in Array(waiters.keys) { release(id) }
        }
    }

    func remove(containerID: String) {
        queue.async { [self] in
            guard let removed = roots.removeValue(forKey: containerID) else { return }
            // A read-only bind was never watched: whatever happened since it started is what a later bind must replay.
            for r in removed where !r.live { remember(r.path, from: Self.behind(r.since)) }
            if roots.isEmpty { seen = [:] }
            restream()
        }
    }

    // MARK: stream lifetime (on queue)

    /// `id`, but never further back than `margin` events: the guest's stale entry is gone after 1 to 2 s.
    static func behind(_ id: FSEventStreamEventId) -> FSEventStreamEventId {
        let current = FSEventsGetCurrentEventId()
        return max(id, current > margin ? current - margin : 0)
    }

    /// Replay `path` from `id` if it is rebound soon. A fresh earlier point (the same folder bound read-only and writable) is kept.
    private func remember(_ path: String, from id: FSEventStreamEventId) {
        let at = DispatchTime.now()
        let earlier = resume[path].flatMap { at < $0.at + window ? $0.id : nil }
        resume[path] = (min(id, earlier ?? id), at)
    }

    private func restream() {
        let live = Set(roots.values.joined().filter(\.live).map(\.path))
        let paths = Array(live.union(readOnlyReplay)).sorted()
        if paths == streamPaths, stream != nil || paths.isEmpty { return }
        let at = DispatchTime.now(), old = Set(streamPaths)
        resume = resume.filter { at < $0.value.at + window }
        if let s = stream {
            let id = Self.behind(lastEventID)
            for p in streamPaths { remember(p, from: id) }
            FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s)
            stream = nil
        }
        streamPaths = paths
        guard !paths.isEmpty else { replaying = false; return }
        let now = FSEventsGetCurrentEventId()
        let back = paths.compactMap { p in resume.removeValue(forKey: p).map { (path: p, id: $0.id) } }
        let since = back.map(\.id).min() ?? now
        lastEventID = since
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagUseCFTypes)
        let callback: FSEventStreamCallback = { _, info, count, rawPaths, eventFlags, eventIds in
            guard let info else { return }
            let me = Unmanaged<HostFileEvents>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(rawPaths, to: CFArray.self) as? [String] ?? []
            me.handle(list, Array(UnsafeBufferPointer(start: eventFlags, count: count)), Array(UnsafeBufferPointer(start: eventIds, count: count)))
        }
        guard let s = FSEventStreamCreate(nil, callback, &ctx, paths as CFArray, since, 0, flags) else { replaying = false; return }
        FSEventStreamSetDispatchQueue(s, queue)
        FSEventStreamStart(s)
        stream = s
        let rebound = back.map(\.path).filter { !old.contains($0) }
        replaying = !rebound.isEmpty || (replaying && !back.isEmpty)
        if replaying { replayPaths.formUnion(rebound); gate = nil }
    }

    // MARK: delivery

    /// Files first, so the guest revalidates a replaced file before a folder watcher stats it. Above `fileLimit`
    /// only their folders go.
    static func batch(files: Set<String>, folders: Set<String>, all: Bool = false) -> [String] {
        if all || files.count <= fileLimit { return files.sorted() + folders.sorted() }
        return folders.union(files.map { ($0 as NSString).deletingLastPathComponent }).sorted()
    }

    func forward(files: Set<String>, folders: Set<String> = []) {
        queue.async { [self] in enqueue(files: files, folders: folders) }
    }

    /// One poke is in flight at a time; whatever changes meanwhile leaves together as the next batch.
    private func enqueue(files: Set<String>, folders: Set<String>) {
        pendingFiles.formUnion(files)
        pendingFolders.formUnion(folders)
        flush()
    }

    private func flush() {
        guard !poking else { return }
        // A start waiting on a replay needs every replaced file revalidated, which a folder poke does not do.
        let out = Self.batch(files: pendingFiles, folders: pendingFolders, all: !waiters.isEmpty)
        guard !out.isEmpty else { return }
        pendingFiles = []; pendingFolders = []
        poking = true
        sentBatches += 1
        let number = sentBatches
        Task(priority: .userInitiated) { [self] in
            for start in stride(from: 0, to: out.count, by: 256) { await sink(Array(out[start..<min(start + 256, out.count)])) }
            queue.async { [self] in poking = false; doneBatches = number; flush(); settle() }
        }
    }

    /// Resumes a start held for a replay. Safe to call twice: the entry is gone after the first.
    private func release(_ id: Int) { waiters.removeValue(forKey: id)?.resume() }

    /// Once the batch that carries the replayed changes has returned, the held starts go on and read-only folders leave the stream.
    private func settle() {
        guard let g = gate, doneBatches >= g else { return }
        gate = nil; replayPaths = []
        for id in Array(waiters.keys) { release(id) }
        if !readOnlyReplay.isEmpty { readOnlyReplay = []; restream() }
    }

    // MARK: events (on queue)

    /// True when `path` differs from the last time it was forwarded (or was never seen).
    private func changed(_ path: String) -> Bool {
        var st = stat()
        let now = lstat(path, &st) == 0
            ? Signature(sec: st.st_mtimespec.tv_sec, nsec: st.st_mtimespec.tv_nsec, size: st.st_size, ino: st.st_ino, exists: true)
            : Signature(sec: 0, nsec: 0, size: 0, ino: 0, exists: false)
        if seen[path] == now { return false }
        if seen.count >= Self.seenLimit { seen.removeAll(keepingCapacity: true) }
        seen[path] = now
        return true
    }

    private func handle(_ paths: [String], _ flags: [FSEventStreamEventFlags], _ ids: [FSEventStreamEventId]) {
        defer {
            if replaying, flags.contains(where: { $0 & FSEventStreamEventFlags(kFSEventStreamEventFlagHistoryDone) != 0 }) {
                replaying = false
                // Everything the replay found is in the pending set (or the batch now in flight) once the events above are handled.
                gate = pendingFiles.isEmpty && pendingFolders.isEmpty ? sentBatches : sentBatches + 1
            }
            settle()
        }
        if let newest = ids.max(), newest > lastEventID { lastEventID = newest }
        var folders = Set<String>(), files = Set<String>()
        let all = roots.values.joined().filter { $0.live || readOnlyReplay.contains($0.path) }
        for (path, flag) in zip(paths, flags) {
            let dropped = flag & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
                                                          | kFSEventStreamEventFlagKernelDropped) != 0
            guard dropped || flag & Self.flagMask != 0 else { continue }
            if !dropped, !changed(path) { continue }     // echo of our own poke (or a no-op touch)
            let isFile = flag & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile) != 0
            let structural = flag & FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved
                                                            | kFSEventStreamEventFlagItemRenamed) != 0
            for r in all where path == r.path || path.hasPrefix(r.path + "/") {
                if let only = r.only, path != only { continue }
                let rel = String(path.dropFirst(r.path.count).drop { $0 == "/" })
                let parent = rel.contains("/") ? (rel as NSString).deletingLastPathComponent : ""
                func guest(_ s: String) -> String { s.isEmpty ? r.key : r.key + "/" + s }
                if dropped { folders.insert(guest("")); continue }
                if r.only != nil { files.insert(guest(rel)); continue }
                if structural || !isFile { folders.insert(guest(parent)) }
                // A folder created or renamed in place: poke it too, so a watcher on its parent hears its name even
                // when the parent is the share root, which refuses the attribute change a parent poke relies on.
                if structural, !isFile, !rel.isEmpty { folders.insert(guest(rel)) }
                if isFile { files.insert(guest(rel)) }
            }
        }
        enqueue(files: files, folders: folders)
    }
}
