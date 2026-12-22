import Foundation
import NoodleCore

/// The system's own memory pressure level (`kern.memorystatus_vm_pressure_level`: 1, 2, 4).
public enum RunnerPressure: Int, Sendable { case normal = 1, warning = 2, critical = 4 }

/// What the helper reads before it starts a runner. A seam so tests can fake the Mac.
public protocol RunnerHealthProbe: Sendable {
    /// Free bytes on the volume holding the Noodle home, or nil when it cannot be read.
    func freeBytes() -> Int64?
    func pressure() -> RunnerPressure
    /// Free bytes on the Linux VM's data disk, or nil when unknown: the VM sleeps, the engine does not answer or the
    /// guest is too old to say. Reading it never wakes the VM.
    func guestFreeBytes() -> Int64?
    /// Size of the Linux VM's data disk, or nil when unknown.
    func guestTotalBytes() -> Int64?
}

public enum RunnerHold: Equatable, Sendable {
    case disk(freeBytes: Int64, needsBytes: Int64)
    case memory(RunnerPressure)
    /// Only Linux jobs: the Linux VM's own data disk is nearly full.
    case guestDisk(freeBytes: Int64, needsBytes: Int64)

    /// Whether this hold stops new jobs of `kind`. A Linux disk hold leaves macOS jobs alone: they do not use that disk.
    public func blocks(_ kind: RunnerKind) -> Bool {
        if case .guestDisk = self { return kind == .linux }
        return true
    }

    /// The line shown by `noodle runners status` and `list`.
    public var text: String {
        switch self {
        case let .disk(free, needs): "Holding new jobs: \(free / RunnerHealth.gigabyte) GB free on the Noodle volume, needs \(needs / RunnerHealth.gigabyte) GB"
        case let .guestDisk(free, needs): "Holding new Linux jobs: \(RunnerHealth.gigabytes(free)) free on the Linux disk, needs \(RunnerHealth.gigabytes(needs))"
        case .memory: "Holding new jobs: this Mac is low on memory"
        }
    }
}

public enum RunnerHealth {
    /// Free bytes on the volume holding `path`, measured at the nearest folder that exists (the home may not exist yet).
    public static func freeBytes(near path: String) -> Int64? {
        DiskSpace.free(at: path)
    }

    public static let gigabyte: Int64 = 1_000_000_000
    /// Hold below 10 GB: a job checks out a repo, pulls an image layer or two and writes build output, and a full disk
    /// fails the job (and everything else on the Mac) halfway through.
    public static let holdBytes = 10 * gigabyte
    /// Resume only at 15 GB, so a job finishing and freeing a little space does not flip the helper between hold and take.
    public static let resumeBytes = 15 * gigabyte

    /// Nil means take the job. Memory holds only at the critical level: warning is routine on a 16 GB Mac running a VM
    /// and a build, and holding there would starve the queue. The system's level switches back with its own margin,
    /// so critical resumes at warning or normal. Unreadable disk space or pressure never holds.
    public static func decide(freeBytes: Int64?, pressure: RunnerPressure, previous: RunnerHold?,
                              holdBelow: Int64 = holdBytes, resumeAt: Int64 = resumeBytes) -> RunnerHold? {
        var needs = holdBelow
        if case .disk? = previous { needs = resumeAt }
        // Disk first: a disk hold stays the published hold through critical memory, so its resume margin is not lost.
        if let free = freeBytes, free < needs { return .disk(freeBytes: free, needsBytes: needs) }
        return pressure == .critical ? .memory(pressure) : nil
    }

    /// "1.5 GB", "0.3 GB", "6 GB": tenths of a gigabyte, rounded down, no trailing ".0".
    public static func gigabytes(_ bytes: Int64) -> String {
        let tenths = max(0, bytes) * 10 / gigabyte
        return tenths % 10 == 0 ? "\(tenths / 10) GB" : "\(tenths / 10).\(tenths % 10) GB"
    }

    /// The Linux VM's data disk. Same bars as the Mac volume, but never more than an eighth of a small disk (resume at
    /// three sixteenths), so a 16 GB disk is not held all the time. An unknown free or total size never holds, and
    /// macOS jobs never ask: they do not use that disk.
    public static func decideLinux(guestFreeBytes: Int64?, guestTotalBytes: Int64?, previous: RunnerHold?) -> RunnerHold? {
        guard let free = guestFreeBytes, let total = guestTotalBytes, total > 0 else { return nil }
        var needs = min(holdBytes, total / 8)
        if case .guestDisk? = previous { needs = min(resumeBytes, total * 3 / 16) }
        return free < needs ? .guestDisk(freeBytes: free, needsBytes: needs) : nil
    }
}
