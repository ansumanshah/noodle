import Darwin
import Foundation
import NoodleCore
import NoodleModels

/// Whole-Mac CPU, memory and free disk for the status footer. Pure formatting lives in the static functions, so it
/// is tested without sampling.
struct HostStats: Equatable {
    var cpuPercent: Int?
    var memoryUsed: UInt64
    var memoryTotal: UInt64
    var diskFree: Int64?
    var diskTotal: Int64?
    /// The last `historyLength` samples, oldest first: CPU percent and memory used as a share of total.
    var cpuHistory: [Int] = []
    var memoryHistory: [Double] = []
    static let historyLength = 30

    /// Fixed numbers for demo captures, so screenshots do not change between runs.
    static let demo = HostStats(cpuPercent: 12, memoryUsed: 10_522_669_875, memoryTotal: 17_179_869_184,
                                diskFree: 212_000_000_000, diskTotal: 494_000_000_000,
                                cpuHistory: (0..<historyLength).map { [8, 14, 6, 22, 11, 9, 31, 12, 7, 18][$0 % 10] },
                                memoryHistory: (0..<historyLength).map { 0.58 + 0.03 * sin(Double($0) / 4) })

    /// "12%".
    static func cpuText(_ percent: Int?) -> String {
        percent.map { "\($0)%" } ?? "—"
    }

    /// "9.8/16 GB": binary gigabytes, as Activity Monitor counts memory.
    static func memoryText(used: UInt64, total: UInt64) -> String {
        let gib = 1_073_741_824.0
        let usedText = (Double(used) / gib).formatted(.number.precision(.fractionLength(1)))
        let totalText = (Double(total) / gib).formatted(.number.precision(.fractionLength(0...1)))
        return "\(usedText)/\(totalText) GB"
    }

    /// "212 GB": free space in decimal gigabytes, as Finder counts disk space.
    static func diskText(free: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
    }

    /// Share of the disk in use, 0...1, for the capacity bar.
    var diskUsedShare: Double? {
        guard let diskFree, let diskTotal, diskTotal > 0 else { return nil }
        return min(max(1 - Double(diskFree) / Double(diskTotal), 0), 1)
    }

    /// `history` with `value` appended, keeping the last `historyLength`.
    static func appending<T>(_ value: T, to history: [T]) -> [T] {
        Array((history + [value]).suffix(historyLength))
    }

    /// Busy share of the ticks between two cumulative CPU load samples (user, system, idle, nice).
    static func cpuPercent(from old: [UInt32], to new: [UInt32]) -> Int? {
        guard old.count == 4, new.count == 4 else { return nil }
        let delta = zip(new, old).map { Double($0 &- $1) }
        let total = delta.reduce(0, +)
        guard total > 0 else { return nil }
        return Int(((total - delta[2]) / total * 100).rounded())
    }
}

/// Samples `HostStats` every 2 s while the main window is on screen, and not at all while it is hidden. Until the
/// Models store exists it also reads the model server's status from the CLI every 10 s, so the footer shows a running
/// model from any mode without loading chat history.
@MainActor @Observable final class HostStatsStore {
    private(set) var stats: HostStats?
    private(set) var cliModelStatus: LocalModelStatus?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var modelTask: Task<Void, Never>?
    @ObservationIgnored private var lastTicks: [UInt32]?
    @ObservationIgnored private let host = mach_host_self()
    @ObservationIgnored private let dataPath: String
    @ObservationIgnored private let demo: Bool

    init(dataPath: String, demo: Bool) {
        self.dataPath = dataPath
        self.demo = demo
        if demo { stats = .demo }
    }

    func setVisible(_ visible: Bool) {
        guard !demo, visible != (task != nil) else { return }
        task?.cancel(); task = nil
        modelTask?.cancel(); modelTask = nil
        guard visible else { lastTicks = nil; return }
        modelTask = Task { [weak self] in
            // Once the Models store exists the footer reads it instead, so this loop ends.
            while !Task.isCancelled, ModelsPage.existingStore(demo: false) == nil {
                let status = await LocalModelStatus.loadFromCLI()
                if let self, status != cliModelStatus { cliModelStatus = status }
                try? await Task.sleep(for: .seconds(10), tolerance: .seconds(2))
            }
        }
        task = Task { [weak self] in
            while !Task.isCancelled {
                self?.sample()
                try? await Task.sleep(for: .seconds(2), tolerance: .milliseconds(500))
            }
        }
    }

    private func sample() {
        let ticks = cpuTicks()
        let cpu = lastTicks.flatMap { old in ticks.flatMap { HostStats.cpuPercent(from: old, to: $0) } }
        lastTicks = ticks
        let disk = try? URL(fileURLWithPath: dataPath)
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        let used = memoryUsed(), total = ProcessInfo.processInfo.physicalMemory
        let cpuNow = cpu ?? stats?.cpuPercent
        var next = HostStats(cpuPercent: cpuNow, memoryUsed: used, memoryTotal: total,
                             diskFree: disk?.volumeAvailableCapacityForImportantUsage,
                             diskTotal: disk?.volumeTotalCapacity.map(Int64.init))
        next.cpuHistory = cpu.map { HostStats.appending($0, to: stats?.cpuHistory ?? []) } ?? stats?.cpuHistory ?? []
        next.memoryHistory = HostStats.appending(total > 0 ? Double(used) / Double(total) : 0, to: stats?.memoryHistory ?? [])
        if next != stats { stats = next }
    }

    private func cpuTicks() -> [UInt32]? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return nil }
        let t = info.cpu_ticks
        return [t.0, t.1, t.2, t.3]
    }

    /// Activity Monitor's "Memory Used": app memory (anonymous minus purgeable) plus wired plus compressed.
    private func memoryUsed() -> UInt64 {
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let pages = UInt64(info.internal_page_count) - UInt64(min(info.purgeable_count, info.internal_page_count))
            + UInt64(info.wire_count) + UInt64(info.compressor_page_count)
        return pages * UInt64(getpagesize())
    }
}
