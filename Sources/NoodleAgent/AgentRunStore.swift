import Foundation

public enum AgentRunStatus: String, Sendable, Codable {
    case running, succeeded, failed, budgetExceeded = "budget_exceeded", timedOut = "timed_out", cancelled, applied
}

/// What a run leaves behind in `~/.noodle/agent-runs/<id>/meta.json`. Never holds the key.
public struct AgentRunMeta: Sendable, Codable, Equatable {
    public var id: String
    public var folder: String
    public var task: String
    public var model: String
    /// The model ran on this Mac, so nothing was paid. Nil on records from before that was possible.
    public var local: Bool?
    public var budgetUSD: Double
    public var timeoutSeconds: Int
    public var cpus: Double
    public var memoryMiB: Int
    public var allowHosts: [String]
    public var image: String
    public var status: AgentRunStatus
    public var startedAt: Date
    public var endedAt: Date?
    /// Spend metered by the gateway from real API usage.
    public var gatewaySpentUSD: Double = 0
    /// Claude Code's own estimate from its stream-json result.
    public var cliCostUSD: Double?
    public var agentExitCode: Int32?
    public var filesChanged: [String] = []
    public var patchBytes = 0
    public var blockedEgress: [String] = []
    public var summary: String?
    public var note: String?
    /// How the run ended, kept while its status says applied. Nil on an applied run means it cannot be undone.
    public var statusBeforeApply: AgentRunStatus?

    public init(id: String, folder: String, task: String, model: String, budgetUSD: Double, timeoutSeconds: Int, cpus: Double, memoryMiB: Int,
                allowHosts: [String], image: String, status: AgentRunStatus, startedAt: Date) {
        (self.id, self.folder, self.task, self.model) = (id, folder, task, model)
        (self.budgetUSD, self.timeoutSeconds, self.cpus, self.memoryMiB) = (budgetUSD, timeoutSeconds, cpus, memoryMiB)
        (self.allowHosts, self.image, self.status, self.startedAt) = (allowHosts, image, status, startedAt)
    }
}

public struct AgentRunStore: Sendable {
    public let root: URL

    public init(noodleRoot: URL) { root = noodleRoot.appendingPathComponent("agent-runs", isDirectory: true) }

    public func directory(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }
    public func metaFile(_ id: String) -> URL { directory(id).appendingPathComponent("meta.json") }
    public func patchFile(_ id: String) -> URL { directory(id).appendingPathComponent("changes.patch") }
    public func eventsFile(_ id: String) -> URL { directory(id).appendingPathComponent("events.ndjson") }
    public func workDir(_ id: String) -> URL { directory(id).appendingPathComponent("work", isDirectory: true) }
    public func scratchDir(_ id: String) -> URL { directory(id).appendingPathComponent("index", isDirectory: true) }
    public func inputDir(_ id: String) -> URL { directory(id).appendingPathComponent("input", isDirectory: true) }

    public static func newID(now: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let suffix = String(UInt32.random(in: 0...0xFFFF), radix: 16).leftPad(4)
        return f.string(from: now) + "-" + suffix
    }

    public func create(_ id: String) throws {
        try FileManager.default.createDirectory(at: inputDir(id), withIntermediateDirectories: true)
    }

    public func save(_ meta: AgentRunMeta) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(meta).write(to: metaFile(meta.id), options: .atomic)
    }

    private func undoCopies(_ meta: AgentRunMeta) -> AgentUndo {
        AgentUndo(folder: URL(fileURLWithPath: meta.folder), copies: directory(meta.id).appendingPathComponent("undo"))
    }

    /// Puts exactly these reviewed bytes into the run's folder, and keeps what `undo` needs.
    @discardableResult
    public func apply(_ patch: Data, of id: String) throws -> String {
        let meta = try load(id)
        guard meta.status != .applied || meta.statusBeforeApply == nil else {
            throw AgentError.workspace("already applied; `noodle agent undo \(id)` takes it out again")
        }
        // Saved first: if this process dies halfway, undo still knows there is something to put back.
        var applied = meta
        (applied.status, applied.statusBeforeApply) = (.applied, meta.status == .applied ? .succeeded : meta.status)
        try save(applied)
        do { return try undoCopies(meta).apply(patch) } catch { try save(meta); throw error }
    }

    /// Takes an applied run's changes out of its folder again. Nothing changes when the same places were edited since.
    /// Returns the files that are still staged with the run's changes.
    @discardableResult
    public func undo(_ id: String) throws -> [String] {
        var meta = try load(id)
        guard meta.status == .applied, let before = meta.statusBeforeApply else {
            throw AgentError.workspace(meta.status == .applied ? "it was applied before Noodle could undo" : "run \(id) is not applied, so there is nothing to undo")
        }
        let staged = try undoCopies(meta).undo()
        (meta.status, meta.statusBeforeApply) = (before, nil)
        try save(meta)
        return staged
    }

    public func load(_ id: String) throws -> AgentRunMeta {
        guard id.range(of: "^[0-9]{8}-[0-9]{6}-[0-9a-f]{4}$", options: .regularExpression) != nil else {
            throw AgentError.invalid("not a run id: \(id)")
        }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        do {
            return try dec.decode(AgentRunMeta.self, from: Data(contentsOf: metaFile(id)))
        } catch {
            throw AgentError.invalid("no agent run \(id)")
        }
    }

    public func list() -> [AgentRunMeta] {
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return ids.compactMap { try? load($0) }.sorted { $0.startedAt > $1.startedAt }
    }

    public func remove(_ id: String) throws {
        _ = try load(id)
        try FileManager.default.removeItem(at: directory(id))
    }

    /// One run at a time per host: the Mac mini cannot afford two 2 GiB agents next to the VM.
    public func lock() throws -> AgentRunLock {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let fd = open(root.appendingPathComponent(".lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw AgentError.busy("cannot open the agent run lock") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw AgentError.busy("another agent run is in progress; wait for it or stop it first")
        }
        return AgentRunLock(fd: fd)
    }
}

public final class AgentRunLock: @unchecked Sendable {
    private var fd: Int32
    init(fd: Int32) { self.fd = fd }
    public func release() { if fd >= 0 { flock(fd, LOCK_UN); close(fd); fd = -1 } }
    deinit { release() }
}

private extension String {
    func leftPad(_ n: Int) -> String { count >= n ? self : String(repeating: "0", count: n - count) + self }
}
