import Foundation

/// Free space checks before a big download, so it fails up front instead of at 90%.
public enum DiskSpace {
    /// Free bytes on the volume holding `path`, read at the nearest folder that exists (a home may not exist yet).
    /// `statfs`, not `volumeAvailableCapacityForImportantUsage`: that one asks macOS's purgeable-space service, which
    /// can hang for hours while disk images or simulators wedge it, and a hung check stopped the runner helper and
    /// model starts. Purgeable files are not counted, so the figure errs low.
    public static func free(at path: String) -> Int64? {
        volume(at: path)?.free
    }

    /// Free and total bytes of the volume holding `path`, from the same `statfs` call as `free(at:)`.
    public static func volume(at path: String) -> (free: Int64, total: Int64)? {
        var dir = URL(fileURLWithPath: path)
        while !FileManager.default.fileExists(atPath: dir.path), dir.path != "/" { dir.deleteLastPathComponent() }
        var stats = statfs()
        guard statfs(dir.path, &stats) == 0 else { return nil }
        let block = UInt64(stats.f_bsize)
        return (Int64(clamping: UInt64(stats.f_bavail) &* block), Int64(clamping: UInt64(stats.f_blocks) &* block))
    }

    /// A download plus 20% for unpacking and temporary files.
    public static func hasRoom(for bytes: UInt64, free: Int64) -> Bool {
        Double(free) >= Double(bytes) * 1.2
    }
}
