import Foundation
import Virtualization
import NoodleCore
import os

public enum VMState: String, Sendable, Equatable {
    case stopped, starting, running, stopping
}

/// Which VM this is. The workload VM runs privileged and unconfined containers: it has its own disk and no Rosetta
/// share, and a Mac sharing device only when Kubernetes shared folders are on.
public enum VMRole: String, Sendable {
    case main, workload
}

public struct VMBootConfiguration: Sendable {
    public var role: VMRole
    public var kernel: URL
    public var initramfs: URL
    public var dataDisk: URL
    public var consoleLog: URL
    public var captureBootConsole: Bool
    public var cpus: Int
    public var memoryMiB: Int
    public var commandLine: String
    public var enableRosetta: Bool
    /// The `host` virtiofs device. Its share list holds only what containers bind (`setHostShares`).
    public var shareHostFolders: Bool
    /// Same address on every boot of this disk, so the Mac's DHCP server hands back the same lease instead of probing
    /// and binding a new address at each wake.
    public var macAddress: String

    public init(paths: NoodlePaths, settings: VMSettings, role: VMRole = .main, captureBootConsole: Bool? = nil) {
        self.role = role
        kernel = paths.kernel
        initramfs = paths.initramfs
        dataDisk = role == .main ? paths.dataDisk : paths.workloadDisk
        consoleLog = role == .main ? paths.vmLog : paths.workloadVMLog
        self.captureBootConsole = captureBootConsole ?? (ProcessInfo.processInfo.environment["NOODLE_BOOT_CONSOLE"] == "1"
            || FileManager.default.fileExists(atPath: paths.vmLog.path + ".enabled"))
        cpus = settings.cpus
        memoryMiB = settings.memoryMiB
        commandLine = GuestKernelArguments.commandLine(for: role)
        enableRosetta = role == .main
        shareHostFolders = role == .main || settings.workloadSharedFolders == true
        macAddress = Self.stableMACAddress(for: dataDisk.resolvingSymlinksInPath().path)
    }

    /// Locally administered unicast MAC from an FNV-1a hash of `key`.
    public static func stableMACAddress(for key: String) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in key.utf8 { h = (h ^ UInt64(b)) &* 0x100_0000_01b3 }
        let tail = (0..<5).map { String(format: "%02x", UInt8(truncatingIfNeeded: h >> (8 * $0))) }
        return (["02"] + tail).joined(separator: ":")
    }
}

public enum VMError: Error, CustomStringConvertible, Sendable {
    case missingAsset(String)
    case invalidConfiguration(String)
    case notRunning
    case connectFailed(String)
    case startFailed(String)

    public var description: String {
        switch self {
        case .missingAsset(let s): return "missing VM asset: \(s)"
        case .invalidConfiguration(let s): return "invalid VM configuration: \(s)"
        case .notRunning: return "VM is not running"
        case .connectFailed(let s): return "vsock connect failed: \(s)"
        case .startFailed(let s): return "VM start failed: \(s)"
        }
    }
}
