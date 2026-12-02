/// Folders registered with a VM since it booted, keyed by `HostShareKey`.
///
/// A key is never withdrawn while the VM runs: the guest kernel keeps cached inodes for that name and a
/// re-registered share hangs or fails lookups. A folder deleted on the Mac cannot keep its path either, because every
/// later share update would hand the dead path to Virtualization.framework and hang the next bind. So a folder that
/// is gone, or replaced by another inode, keeps its key on an empty placeholder for good, even if the folder comes
/// back (moved away and back): pointing the key at it again would be a new share the guest still holds stale inodes
/// for. A folder whose key is retired gets the next free one from `key(for:inode:readOnly:)`.
/// A container still running on a retired key keeps the empty placeholder until it restarts.
public struct HostShareTable: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        public var path: String
        public var readOnly: Bool
        public var inode: UInt64
        public init(path: String, readOnly: Bool, inode: UInt64) { self.path = path; self.readOnly = readOnly; self.inode = inode }
    }

    public private(set) var entries: [String: Entry] = [:]
    private var retired: Set<String> = []

    public init() {}

    public mutating func add(_ new: [String: Entry]) { entries.merge(new) { old, _ in old } }

    public mutating func removeAll() { entries.removeAll(); retired.removeAll() }

    /// The folder's `HostShareKey`, or a variant of it when that key was retired.
    public func key(for directory: String, inode: UInt64, readOnly: Bool) -> String {
        var key = HostShareKey.key(directory: directory, inode: inode, readOnly: readOnly), n = 0
        while retired.contains(key) {
            n += 1
            key = HostShareKey.key(directory: "\(directory)\u{0}\(n)", inode: inode, readOnly: readOnly)
        }
        return key
    }

    /// Every key with the folder it shows now. Retires keys whose folder is gone or replaced.
    public mutating func resolve(placeholder: String, inodeOf: (String) -> UInt64?) -> [String: Entry] {
        for (key, entry) in entries where inodeOf(entry.path) != entry.inode { retired.insert(key) }
        return entries.reduce(into: [:]) { live, item in
            let (key, entry) = item
            live[key] = retired.contains(key) ? Entry(path: placeholder, readOnly: entry.readOnly, inode: entry.inode) : entry
        }
    }
}
