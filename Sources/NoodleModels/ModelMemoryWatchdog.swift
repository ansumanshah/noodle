import Darwin
import Foundation

/// Stops a running model server before macOS runs out of memory. The caller polls once a second while a server
/// runs, off any NIO event loop, and passes the time, so the decision needs no clock.
public struct ModelMemoryWatchdog: Sendable {
    /// `kern.memorystatus_vm_pressure_level` values.
    public static let warning: Int32 = 2
    public static let critical: Int32 = 4
    public static let criticalSeconds: TimeInterval = 4
    public static let swapGrowthLimit: UInt64 = 1 << 30
    private static let suffix = " to keep your Mac responsive: memory ran out"

    private let startSwap: UInt64
    private var criticalSince: Date?

    public init(startSwap: UInt64) { self.startSwap = startSwap }

    /// Stop when pressure has been critical for 4 s, or is at least warning and swap grew over 1 GB since start.
    public mutating func shouldStop(level: Int32, swapUsed: UInt64, now: Date) -> Bool {
        if level >= Self.critical {
            criticalSince = criticalSince ?? now
        } else {
            criticalSince = nil
        }
        if let since = criticalSince, now.timeIntervalSince(since) >= Self.criticalSeconds { return true }
        return level >= Self.warning && swapUsed > startSwap &+ Self.swapGrowthLimit
    }

    /// Whether the server may hold a model: always without idle eviction, otherwise until the keep-alive has passed
    /// since the log last changed (requests, loads and evictions each write a line), with 2 s of slack.
    public static func mayBeLoaded(lastActivity: Date?, idleSeconds: UInt32?, now: Date) -> Bool {
        guard let idleSeconds, let lastActivity else { return true }
        return now.timeIntervalSince(lastActivity) <= TimeInterval(idleSeconds) + 2
    }

    public static func message(model: String) -> String { "Stopped \(model)" + suffix }
    public static func isStopMessage(_ text: String) -> Bool { text.split(separator: "\n").first?.hasSuffix(suffix) == true }

    public static func pressureLevel() -> Int32 {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 ? level : 0
    }

    /// Installed memory minus Activity Monitor's "Memory Used" (app memory, wired, compressed). File cache counts as
    /// available because macOS drops it on demand. 0 when the kernel does not answer.
    public static func availableMemory() -> UInt64 {
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let pages = UInt64(info.internal_page_count) - UInt64(min(info.purgeable_count, info.internal_page_count))
            + UInt64(info.wire_count) + UInt64(info.compressor_page_count)
        let used = pages * UInt64(getpagesize())
        let installed = ProcessInfo.processInfo.physicalMemory
        return installed > used ? installed - used : 0
    }

    public static func swapUsed() -> UInt64 {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        return sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 ? usage.xsu_used : 0
    }
}
