import Darwin

/// Reads the kernel's cached mount table. It never touches the mounted path, which can hang when its server is gone.
public enum WebDAVMounts {
    private typealias MountTable = [statfs]   // names the struct; a bare `statfs` in an expression is the function

    public static func contains(_ path: String) -> Bool {
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0, count <= 4096 else { return false }
        let capacity = Int(count)
        let mounts = MountTable(unsafeUninitializedCapacity: capacity) { buffer, initialized in
            let actual = getfsstat(buffer.baseAddress, Int32(capacity * MemoryLayout<MountTable.Element>.size), MNT_NOWAIT)
            initialized = actual > 0 ? min(Int(actual), capacity) : 0
        }
        for var mount in mounts {
            let name = withUnsafeBytes(of: &mount.f_fstypename) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
            let target = withUnsafeBytes(of: &mount.f_mntonname) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
            if name == "webdav", target == path { return true }
        }
        return false
    }
}
