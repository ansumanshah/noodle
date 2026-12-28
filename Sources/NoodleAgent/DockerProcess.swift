import Foundation

/// The docker CLI pointed at Noodle's socket. Every child gets a scrubbed environment:
/// no ANTHROPIC_*, CLAUDE_*, OPENAI_* or CODEX_* variable from the caller can ride along into a container.
public struct DockerCLI: Sendable {
    public let executable: String
    public let environment: [String: String]

    public init(executable: String, socketPath: String, base: [String: String]) {
        self.executable = executable
        var e = Self.scrub(base)
        e["DOCKER_HOST"] = "unix://" + socketPath
        e["DOCKER_CONTEXT"] = nil
        self.environment = e
    }

    public static func scrub(_ env: [String: String]) -> [String: String] {
        env.filter { k, _ in !["ANTHROPIC_", "CLAUDE_", "OPENAI_", "CODEX_"].contains { k.hasPrefix($0) } && k != "NOODLE_AGENT_KEY_COMMAND" }
    }

    @discardableResult
    public func run(_ args: [String]) -> (code: Int32, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = args
        p.environment = environment
        p.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (127, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Starts a long-running docker command and delivers each output line (stdout and stderr) on a background thread.
    public func spawn(_ args: [String], withInput: Bool = false, onLine: @escaping @Sendable (String) -> Void) throws -> StreamingProcess {
        try StreamingProcess(executable: executable, args: args, environment: environment, withInput: withInput, onLine: onLine)
    }
}

public final class StreamingProcess: @unchecked Sendable {
    private let process = Process()
    private let input: Pipe?
    private let done = DispatchSemaphore(value: 0)

    init(executable: String, args: [String], environment: [String: String], withInput: Bool,
         onLine: @escaping @Sendable (String) -> Void) throws {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        input = withInput ? Pipe() : nil
        process.standardInput = input ?? FileHandle.nullDevice
        try process.run()
        let reader = output.fileHandleForReading
        let done = self.done
        Thread.detachNewThread {
            var pending = Data()
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { break }
                pending.append(chunk)
                while let nl = pending.firstIndex(of: 0x0A) {
                    let line = String(decoding: pending[pending.startIndex..<nl], as: UTF8.self)
                    pending.removeSubrange(pending.startIndex...nl)
                    onLine(line)
                }
            }
            if !pending.isEmpty { onLine(String(decoding: pending, as: UTF8.self)) }
            done.signal()
        }
    }

    /// Writes once to stdin and closes it. Used only for the proxy key line.
    public func send(_ data: Data) throws {
        guard let input else { return }
        try input.fileHandleForWriting.write(contentsOf: data)
        try input.fileHandleForWriting.close()
    }

    public var isRunning: Bool { process.isRunning }

    public func terminate() { if process.isRunning { process.terminate() } }

    /// Waits for exit and for the last output line.
    @discardableResult
    public func wait() -> Int32 {
        process.waitUntilExit()
        let first = lock.withLock { () -> Bool in defer { drained = true }; return !drained }
        if first { done.wait() }
        return process.terminationStatus
    }

    private let lock = NSLock()
    private var drained = false
}
