/// Folders registered with a VM since it booted, keyed by `HostShareKey`.
///
/// A key is never withdrawn while the VM runs: the guest kernel keeps cached inodes for that name and a
/// re-registered share hangs or fails lookups. A folder deleted on the Mac cannot keep its path either, because every
/// later share update would hand the dead path to Virtualization.framework and hang the next bind. So a folder that
/// is gone, or replaced by another one, keeps its key on an empty placeholder for good, even if the folder comes
/// back (moved away and back): pointing the key at it again would be a new share the guest still holds stale inodes
/// for. A folder whose key is retired gets the next free one from `key(for:id:readOnly:)`.
/// The exception is a folder that was only moved while a container still runs on its key: a bind mount follows the
/// folder, not its path. Such a folder is shared by its `fileID` path, which a move does not change, so its key stays
/// as it is and the container has its files again once the folder is back. Handing the framework the old path instead
/// would be a dead path, and swapping the share, even back to the original object, leaves the container with ENOENT.
/// A container still running on a retired key keeps the empty placeholder until it restarts.
/// Each retired key has its own placeholder folder: Virtualization.framework's VM process crashes, and every container
/// with it, once one folder listed under several names has been sent about 1,000 times over all share updates. A live
/// folder bound both read-only and writable, or bound at its new path while a container still uses the old one, is
/// still listed twice, so the list is sent only when it changed.
public struct HostShareTable: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        public var path: String
        public var readOnly: Bool
        public var id: HostShareKey.FolderID
        /// `HostShareKey.fileIDPath`: names the folder wherever it is moved. Nil where the disk has no lasting file IDs.
        public var fileID: String?
        /// The disk it is on, from `MountedDisks`. 0 when unknown.
        public var device: Int32
        public init(path: String, readOnly: Bool, id: HostShareKey.FolderID, fileID: String? = nil, device: Int32 = 0) {
            self.path = path; self.readOnly = readOnly; self.id = id; self.fileID = fileID; self.device = device
        }
        /// What Virtualization.framework gets.
        public var sharedPath: String { fileID ?? path }
    }

    public private(set) var entries: [String: Entry] = [:]
    private var retired: Set<String> = []

    public init() {}

    public mutating func add(_ new: [String: Entry]) { entries.merge(new) { old, _ in old } }

    public mutating func removeAll() { entries.removeAll(); retired.removeAll() }

    /// The disks were removed. Their shares stay dead even when the same disks are back, so the folders need new keys.
    public mutating func retire(disks: Set<Int32>) {
        for (key, entry) in entries where disks.contains(entry.device) { retired.insert(key) }
    }

    /// The folder's `HostShareKey`, or a variant of it when that key was retired.
    public func key(for directory: String, id: HostShareKey.FolderID, readOnly: Bool) -> String {
        var key = HostShareKey.key(directory: directory, id: id, readOnly: readOnly), n = 0
        while retired.contains(key) {
            n += 1
            key = HostShareKey.key(directory: "\(directory)\u{0}\(n)", id: id, readOnly: readOnly)
        }
        return key
    }

    /// Every key with the folder it shows now, `<placeholders>/<key>` for a retired one. Retires keys whose folder is gone or replaced,
    /// except those in `inUse` (keys of running containers) whose folder was only moved.
    public mutating func resolve(placeholders: String, inUse: Set<String> = [], idOf: (String) -> HostShareKey.FolderID?) -> [String: Entry] {
        for (key, entry) in entries where idOf(entry.path) != entry.id {
            if inUse.contains(key), let moved = entry.fileID, idOf(moved) == entry.id { continue }
            retired.insert(key)
        }
        return entries.reduce(into: [:]) { live, item in
            let (key, entry) = item
            live[key] = retired.contains(key) ? Entry(path: placeholders + "/" + key, readOnly: entry.readOnly, id: entry.id) : entry
        }
    }
}
