import Darwin
import Foundation
import NoodleCore

/// Physical footprints of other processes: the model runner and the Virtualization helper that runs the Linux VM.
public enum ProcessMemory {
    public static func footprint(_ pid: Int32) -> UInt64? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? info.ri_phys_footprint : nil
    }

    /// The recorded runner pid is a supervisor; the runtime holding the weights is a child in its group.
    public static func groupFootprint(_ pid: Int32) -> UInt64? {
        var group = [pid_t](repeating: 0, count: 64)
        let bytes = proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(pid), &group, Int32(group.count * MemoryLayout<pid_t>.size))
        let pids = Set(group.prefix(max(0, Int(bytes)) / MemoryLayout<pid_t>.size).filter { $0 > 0 } + [pid])
        let sizes = pids.compactMap(footprint)
        return sizes.isEmpty ? nil : sizes.reduce(0, +)
    }

    private static func path(_ pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cBuffer: buffer) : ""
    }

    /// Footprints summed by the app responsible for each process, so a browser's helpers count toward the browser.
    /// Processes of other users are left out: the kernel does not report theirs. So are programs below `excluded`: a model
    /// started from Terminal would count as Terminal's memory.
    public static func footprintsByApp(excluding excluded: URL? = nil) -> [Int32: UInt64] {
        typealias Responsible = @convention(c) (pid_t) -> pid_t
        guard let symbol = dlsym(dlopen(nil, RTLD_NOW), "responsibility_get_pid_responsible_for_pid") else { return [:] }
        let owner = unsafeBitCast(symbol, to: Responsible.self)
        var pids = [pid_t](repeating: 0, count: 4096)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        return pids.prefix(max(0, count)).reduce(into: [:]) { total, pid in
            guard pid > 0, let bytes = footprint(pid) else { return }
            if let excluded, path(pid).hasPrefix(excluded.resolvingSymlinksInPath().path + "/") { return }
            total[owner(pid), default: 0] += bytes
        }
    }

    /// Footprint of the Virtualization.framework helper that runs noodled's VM; nil while it sleeps.
    /// The helper is a launchd service, so its owner is found through the responsible pid.
    public static func vmFootprint() -> UInt64? {
        typealias Responsible = @convention(c) (pid_t) -> pid_t
        guard let symbol = dlsym(dlopen(nil, RTLD_NOW), "responsibility_get_pid_responsible_for_pid") else { return nil }
        let owner = unsafeBitCast(symbol, to: Responsible.self)
        var pids = [pid_t](repeating: 0, count: 4096)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        let bytes = pids.prefix(max(0, count)).filter {
            path($0).hasSuffix("com.apple.Virtualization.VirtualMachine")
                && path(owner($0)).hasSuffix("/noodled")
        }.compactMap(footprint)
        return bytes.isEmpty ? nil : bytes.reduce(0, +)
    }
}
