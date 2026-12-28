import Foundation

/// Names of host folders inside the guest's `/mnt/host` virtiofs share.
///
/// The key depends only on the folder (path and `FolderID`) and its access mode, never on the container. Every container
/// that binds the same folder therefore sees the same guest inodes, so the guest keeps its directory and attribute
/// caches between `docker run` invocations instead of starting cold each time. A folder recreated at the same path
/// gets a new key, because re-registering a key the guest has cached hangs or fails lookups.
/// Shape: `k` + 24 hex + `r` or `w`.
public enum HostShareKey {
    /// Which folder this is, whatever its path. An inode alone does not tell: every APFS volume's top folder has the
    /// same one, and a disk plugged in later can get both the path and the device number of one that was removed.
    public struct FolderID: Sendable, Hashable {
        public var volume: UUID?
        public var inode: UInt64
        public init(volume: UUID? = nil, inode: UInt64) { self.volume = volume; self.inode = inode }
    }

    public static func key(directory: String, id: FolderID, readOnly: Bool) -> String {
        "k" + String(Digest.sha256Hex(Data("\(id.volume?.uuidString ?? ""):\(id.inode):\(directory)".utf8)).prefix(24)) + (readOnly ? "r" : "w")
    }

    /// The folder at `path` now, or nil when nothing is there.
    public static func id(of path: String) -> FolderID? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        // Laid out as getattrlist writes it: total length, then the volume's UUID.
        var reply: (length: UInt32, uuid: uuid_t) = (0, UUID_NULL)
        var want = attrlist()
        want.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        want.volattr = attrgroup_t(ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_UUID)
        let size = MemoryLayout.size(ofValue: reply)
        let known = getattrlist(path, &want, &reply, size, 0) == 0 && reply.length == size
        return FolderID(volume: known ? UUID(uuid: reply.uuid) : nil, inode: UInt64(info.st_ino))
    }

    /// `/.vol/<device>/<inode>`, the path macOS keeps for the folder wherever it is moved on its disk. Nil off APFS:
    /// other file systems may give a deleted folder's inode to a new one. A disk plugged in later can take over the
    /// device number, so compare `id(of:)` before trusting an old one.
    public static func fileIDPath(of path: String) -> String? {
        var info = stat(), fs = statfs()
        guard stat(path, &info) == 0, statfs(path, &fs) == 0 else { return nil }
        let type = withUnsafeBytes(of: fs.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let vol = "/.vol/\(info.st_dev)/\(info.st_ino)"
        guard type == "apfs", let folder = id(of: path), folder.volume != nil, id(of: vol) == folder else { return nil }
        return vol
    }

    /// Guest path of a bind source: the folder itself, or the file inside its parent folder's share.
    public static func guestSource(hostPath: String, isDirectory: Bool, readOnly: Bool) -> String {
        let url = URL(fileURLWithPath: hostPath)
        let dir = isDirectory ? hostPath : url.deletingLastPathComponent().path
        return "/mnt/host/" + key(directory: dir, id: id(of: dir) ?? FolderID(inode: 0), readOnly: readOnly) + (isDirectory ? "" : "/" + url.lastPathComponent)
    }
}
