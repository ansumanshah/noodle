import Foundation
import NoodleCore

/// Size limits for request bodies that are spooled to disk (image load, image import, chunked archive uploads).
/// `NOODLE_MAX_UPLOAD_BYTES` overrides the default, mainly for tests.
public enum UploadLimits {
    public static let defaultBytes: Int64 = 32 << 30
    /// Disk space always left free for the VM and the image store.
    /// `NOODLE_FREE_SPACE_RESERVE_BYTES` raises it, so a test can act as if the disk were full.
    static var freeSpaceReserve: Int64 {
        if let v = ProcessInfo.processInfo.environment["NOODLE_FREE_SPACE_RESERVE_BYTES"], let n = Int64(v), n > 0 { return n }
        return 1 << 30
    }

    public static var maximumBytes: Int64 {
        if let v = ProcessInfo.processInfo.environment["NOODLE_MAX_UPLOAD_BYTES"], let n = Int64(v), n > 0 { return n }
        return defaultBytes
    }

    public static let defaultCommitBytes: Int64 = 16 << 30
    /// The largest layer `docker commit` accepts from a container's filesystem. The workload VM runs code the Mac does not trust,
    /// so its output is capped like any other upload. `NOODLE_MAX_COMMIT_BYTES` overrides it.
    public static var commitMaximumBytes: Int64 {
        if let v = ProcessInfo.processInfo.environment["NOODLE_MAX_COMMIT_BYTES"], let n = Int64(v), n > 0 { return n }
        return defaultCommitBytes
    }

    public static let exceededMessage = "upload exceeds the size limit"

    /// Why `dir` cannot take more: its disk is too full, or else `limitMessage`. Without this a nearly full disk was reported
    /// as an upload over a size limit, even for a build of 2 kB.
    public static func refusal(in dir: URL, limit: Int64 = maximumBytes, limitMessage: String = exceededMessage) -> String {
        diskFullMessage(free: DiskSpace.free(at: dir.path), reserve: freeSpaceReserve, limit: limit) ?? limitMessage
    }

    /// Nil when the disk has room for everything `limit` allows.
    static func diskFullMessage(free: Int64?, reserve: Int64, limit: Int64) -> String? {
        guard let free, free - reserve < limit else { return nil }
        func size(_ bytes: Int64) -> String {
            bytes < 1_000_000_000 ? "\(bytes / 1_000_000) MB" : String(format: "%.1f GB", Double(bytes) / 1e9)
        }
        return "not enough disk space: the disk with Noodle's data has \(size(free)) free, and Noodle keeps \(size(reserve)) of it free. "
            + "Free some space, then try again"
    }

    /// The commit cap, further limited by the free space in `dir`.
    public static func commitAllowance(in dir: URL) -> Int64 {
        var limit = commitMaximumBytes
        if let free = DiskSpace.free(at: dir.path) {
            limit = min(limit, max(0, free - freeSpaceReserve))
        }
        return limit
    }

    /// Bytes the daemon will accept for a body that is written to `dir`: the limit, capped by free space minus a reserve.
    public static func allowance(in dir: URL) -> Int64 {
        var limit = maximumBytes
        if let free = DiskSpace.free(at: dir.path) {
            limit = min(limit, max(0, free - freeSpaceReserve))
        }
        return limit
    }
}
