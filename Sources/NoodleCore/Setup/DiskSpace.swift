import Foundation

/// Free space checks before a big download, so it fails up front instead of at 90%.
public enum DiskSpace {
    /// Space macOS would make available for important work (it counts purgeable files), in bytes.
    public static func free(at path: String) -> Int64? {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
    }

    /// A download plus 20% for unpacking and temporary files.
    public static func hasRoom(for bytes: UInt64, free: Int64) -> Bool {
        Double(free) >= Double(bytes) * 1.2
    }
}
