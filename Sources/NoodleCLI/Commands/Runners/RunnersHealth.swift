import Darwin
import Foundation
import NoodleRunners

/// Reads the real Mac: one resource read and one sysctl, no timer.
struct SystemRunnerHealth: RunnerHealthProbe {
    /// The fuller of the two disks jobs write to: Noodle's own and the runner folder's.
    func freeBytes() -> Int64? {
        var disks = [runnerStore.directory.path]
        if runnerStore.folderReady { disks.append(runnerStore.macDirectory.path) }
        return disks.compactMap(RunnerHealth.freeBytes(near:)).min()
    }
    func pressure() -> RunnerPressure {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return .normal }
        return RunnerPressure(rawValue: Int(level)) ?? (level > 2 ? .critical : .normal)
    }
}

extension SystemRunnerHealth {
    /// The running VM's own report. A sleeping VM, a stopped engine or an older guest has no number, so it is unknown.
    func guestFreeBytes() -> Int64? { guestDisk()?.free }
    func guestTotalBytes() -> Int64? { guestDisk()?.total }

    private func guestDisk() -> (free: Int64, total: Int64)? {
        guard let reply = httpGet("/noodle/vm/status?usage=1", timeoutSeconds: 2), reply.status == 200,
              let json = try? JSONSerialization.jsonObject(with: reply.body) as? [String: Any],
              let usage = json["usage"] as? [String: Any], let free = (usage["diskFree"] as? NSNumber)?.int64Value,
              let total = (usage["diskTotal"] as? NSNumber)?.int64Value else { return nil }
        return (free, total)
    }
}

/// Remembers the last decision, which the recovery margin depends on.
struct RunnerHealthGate {
    private(set) var hold: RunnerHold?
    private(set) var linuxHold: RunnerHold?
    mutating func check(_ probe: RunnerHealthProbe) -> RunnerHold? {
        hold = RunnerHealth.decide(freeBytes: probe.freeBytes(), pressure: probe.pressure(), previous: hold)
        return hold
    }

    /// Holds Linux jobs only. Asked only when the Mac itself is not holding, so a busy Mac costs no engine call.
    mutating func checkLinux(_ probe: RunnerHealthProbe) -> RunnerHold? {
        linuxHold = RunnerHealth.decideLinux(guestFreeBytes: probe.guestFreeBytes(), guestTotalBytes: probe.guestTotalBytes(), previous: linuxHold)
        return linuxHold
    }
}
