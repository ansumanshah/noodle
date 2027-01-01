import Darwin
import Foundation
import NoodleModels

extension ModelRunner {
    struct Session: Codable {
        let id: String
        var model: String
        let host: String
        let port: Int
        let executable: String
        var backend: LocalModelBackend?
        var process: ProcessIdentity?
        var ownsProcessGroup: Bool?
        var namedRoute: ModelNameRoute.Lease?
        var namedBaseURL: URL?
        /// Set when saved, before the launch child registers. Absent in older session files.
        var created: Date?
        /// One idle eviction policy applies to the shared process.
        var keepAlive: LocalModelKeepAlive?
        /// Crash restarts by the launch supervisor, and the log tail of the latest crash.
        var restarts: Int?
        var lastCrash: String?
        /// Served by llama.cpp's llama-server (ADR 0025): one model per process, no rescan, load or unload calls.
        var llamaServer: Bool?
        /// Log modification time (seconds since 1970) right after the memory guard unloaded the model. Status reports the
        /// unload while the log is still unchanged; the next request writes it and the model reloads.
        var memoryUnloadedLog: Double?
        /// What the current launch decided, for status: context window, and on llama.cpp the expert layers on the CPU.
        var contextTokens: Int?
        /// The model's normal context, set when this launch was given a smaller one because memory was short.
        var fullContextTokens: Int?
        /// The context a person asked to keep: never stepped below.
        var chosenContext: Int?
        var budgetNote: String?
        var cpuMoELayers: Int?
        var expertLayers: Int?
        var allOnGPUBytes: UInt64?
        /// llama-server maps its weights (`--load-mode mmap`), which a process footprint leaves out.
        var mappedWeightBytes: UInt64?
        /// Physical footprint of the runner's process group before the current model was loaded.
        var footprintBeforeLoad: UInt64?
        /// Set when an mlx-serve server is restarted after an unload failed to release memory.
        var unloadRestartNote: String?
        /// The supervisor's HTTPS listener for other devices: its port, or why it is off. Both absent while network access is off.
        var httpsPort: Int?
        var httpsNote: String?
    /// The name and address in the running HTTPS certificate.
    var httpsHost: String?
    var httpsAddress: String?

        var resolvedBackend: LocalModelBackend { backend ?? .llamaCPP }
        var baseURL: URL? {
            URL(string: "http://\(host):\(port)/v1")
        }
        var workloadBaseURL: URL? {
            host == "127.0.0.1" ? nil : URL(string: "http://\(host):\(port)/v1")
        }

        func status(_ phase: LocalModelStatus.Phase, pinned: Bool? = nil, memoryNote: String? = nil,
                    residentBytes: UInt64? = nil,
                    load: LocalModelLoad? = nil) -> LocalModelStatus {
            LocalModelStatus(phase: phase, model: model, baseURL: baseURL, workloadBaseURL: workloadBaseURL,
                             backend: resolvedBackend, namedBaseURL: namedBaseURL,
                             restarts: restarts, lastCrash: lastCrash, pinned: pinned, memoryNote: memoryNote,
                             contextTokens: contextTokens, cpuMoELayers: cpuMoELayers, expertLayers: expertLayers,
                             residentBytes: residentBytes, load: load, fullContextTokens: fullContextTokens, allOnGPUBytes: allOnGPUBytes)
        }
    }

    struct ProcessIdentity: Codable, Equatable {
        let pid: Int32
        let seconds: UInt64
        let microseconds: UInt64

        static func read(_ pid: Int32) -> Self? {
            guard pid > 0 else { return nil }
            var info = proc_bsdinfo()
            let bytes = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, bytes) == bytes else { return nil }
            return Self(pid: pid, seconds: info.pbi_start_tvsec, microseconds: info.pbi_start_tvusec)
        }

        var isLive: Bool { Self.read(pid) == self }
    }

}
