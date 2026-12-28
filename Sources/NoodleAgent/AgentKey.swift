import Foundation
import NoodleCore

/// An API key held only in memory. It never prints, encodes or appears in a description.
public struct AgentAPIKey: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    private let value: [UInt8]

    public init(validating raw: String) throws {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AgentError.key("the key command printed nothing") }
        guard trimmed.count >= 20, trimmed.count <= 512,
              trimmed.unicodeScalars.allSatisfy({ $0.isASCII && $0.value > 32 && $0.value < 127 }) else {
            throw AgentError.key("the key command did not print a single API key line")
        }
        value = Array(trimmed.utf8)
    }

    /// Whether this is plainly another company's key. Sent to the wrong one, it would be known there.
    public func isForeign(to agent: AgentProgram) -> Bool {
        (agent == .codex ? ["sk-ant-"] : ["sk-proj-", "sk-svcacct-"]).contains { value.starts(with: Array($0.utf8)) }
    }

    /// One line for the proxy's stdin.
    public var stdinLine: Data { Data(value + [0x0A]) }

    /// For tests that assert the key never leaks. Never log this.
    public func appears(in text: String) -> Bool { text.contains(String(decoding: value, as: UTF8.self)) }

    public var description: String { "<api key redacted>" }
    public var debugDescription: String { description }
}

/// Where the key comes from: the key command (default `fnox get ANTHROPIC_CREDITS_KEY`), whose stdout is read into
/// memory, or `ANTHROPIC_API_KEY` in the caller's environment. Neither is ever written anywhere.
public struct AgentKeySource: Sendable, CustomStringConvertible {
    public let command: [String]
    private let inline: String?

    public init(command: [String]) { self.command = command; inline = nil }
    private init(environmentKey: String, variable: String = environmentKeyName) { command = []; inline = environmentKey; self.variable = variable }
    private var variable = environmentKeyName

    public static let defaultKeyName = "ANTHROPIC_CREDITS_KEY"
    public static let environmentKeyName = "ANTHROPIC_API_KEY"

    public var description: String { inline != nil ? "$\(variable)" : (command.first.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "none") }

    /// `NOODLE_AGENT_KEY_COMMAND` (split on spaces, no shell), then `ANTHROPIC_API_KEY`, then fnox resolved to an
    /// absolute path, since GUI-launched processes get a bare PATH.
    public static func resolve(environment: [String: String], home: String) -> AgentKeySource? {
        if let custom = environment["NOODLE_AGENT_KEY_COMMAND"], !custom.isEmpty {
            return AgentKeySource(command: custom.split(separator: " ").map(String.init))
        }
        if let key = environment[environmentKeyName], !key.isEmpty { return AgentKeySource(environmentKey: key) }
        guard let fnox = findExecutable("fnox", environment: environment, home: home) else { return nil }
        return AgentKeySource(command: [fnox, "get", defaultKeyName])
    }

    /// Codex takes `OPENAI_API_KEY` and nothing else. The key command and fnox's name are for an Anthropic key, which
    /// would otherwise go to OpenAI.
    public static func resolve(for agent: AgentProgram, environment: [String: String], home: String) -> AgentKeySource? {
        guard agent == .codex else { return resolve(environment: environment, home: home) }
        return environment[agent.keyVariable].flatMap { $0.isEmpty ? nil : AgentKeySource(environmentKey: $0, variable: agent.keyVariable) }
    }

    public func fetch(environment: [String: String] = ProcessInfo.processInfo.environment) throws -> AgentAPIKey {
        if let inline { return try AgentAPIKey(validating: inline) }
        guard let exe = command.first else { throw AgentError.key("empty key command") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe.hasPrefix("/") ? exe : (findExecutable(exe, environment: environment, home: NSHomeDirectory()) ?? exe))
        p.arguments = Array(command.dropFirst())
        p.environment = environment
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { throw AgentError.key("cannot run key command \(exe): \(error.localizedDescription)") }
        // Drain stderr on its own thread so a chatty key command cannot fill the pipe and hang us.
        let errReader = err.fileHandleForReading
        let drained = DispatchSemaphore(value: 0)
        Thread.detachNewThread { _ = errReader.readDataToEndOfFile(); drained.signal() }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        drained.wait()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw AgentError.key("key command \(URL(fileURLWithPath: exe).lastPathComponent) exited \(p.terminationStatus); is \(Self.defaultKeyName) stored in fnox?")
        }
        return try AgentAPIKey(validating: String(decoding: data, as: UTF8.self))
    }
}
