import Foundation

// Coding agents in disposable containers.
// Foundation only: the CLI drives Noodle through the docker CLI, so nothing here links the engine.

public enum AgentSandbox {
    /// Claude Code CLI version in the sandbox image. Changing it means rebuilding the image.
    public static let cliVersion = "2.1.353"
    public static let defaultImage = "noodle-agent-sandbox:\(cliVersion)"
    public static let defaultModel = "claude-opus-5-6"
    /// Read-only package hosts reachable through the CONNECT proxy by default. Exact hostnames, port 443.
    /// Hosts that take writes on the same name (registry.npmjs.org, crates.io) or fetch from any origin the request
    /// names (proxy.golang.org, sum.golang.org) are not here: see ADR 0010, "Package registries".
    public static let defaultRegistryHosts = ["pypi.org", "files.pythonhosted.org", "index.crates.io", "static.crates.io"]
    /// npm is served by the proxy's read-only mirror (GET and HEAD only), never a tunnel.
    public static let npmRegistry = "https://registry.npmjs.org"
    public static let modelUpstream = "https://api.anthropic.com"
    /// Addresses pinned per allowed host. The guest policy holds at most 32 rules in all.
    public static let maxPinsPerHost = 2
    /// Models the gateway prices. Anything else is refused there too.
    public static let pricedModels = ["claude-opus-5-6", "claude-sonnet-5-6", "claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5", "claude-haiku-4-5", "claude-fable-5-2"]
    public static let efforts = ["low", "medium", "high", "xhigh", "max"]
    public static let maxCPUs = 4.0
    public static let maxMemoryMiB = 6 * 1024
    public static let maxBudgetUSD = 20.0
    /// Server-side web tools would bypass the egress policy.
    public static let disallowedTools = ["WebFetch", "WebSearch"]
}

public enum AgentError: Error, LocalizedError, Equatable {
    case invalid(String)
    case busy(String)
    case key(String)
    case docker(String)
    case workspace(String)

    public var errorDescription: String? {
        switch self {
        case .invalid(let s), .busy(let s), .key(let s), .docker(let s), .workspace(let s): s
        }
    }
}

public struct AgentRunConfig: Sendable, Codable, Equatable {
    public var folder: String
    public var task: String
    public var model = AgentSandbox.defaultModel
    public var effort = "medium"
    public var budgetUSD = 1.0
    public var timeoutSeconds = 20 * 60
    public var cpus = 2.0
    public var memoryMiB = 2048
    public var pidsLimit = 512
    public var registries = true
    public var extraHosts: [String] = []
    /// Load the project's `.claude/` settings and CLAUDE.md inside the sandbox.
    public var projectSettings = true
    public var image = AgentSandbox.defaultImage
    /// Where the gateway sends model calls. Only tests point it elsewhere (NOODLE_AGENT_UPSTREAM).
    public var upstream = AgentSandbox.modelUpstream
    /// Keep the copied workspace after the run.
    public var keep = false
    public var allowLargeBudget = false

    public init(folder: String, task: String) {
        self.folder = folder
        self.task = task
    }

    public var allowHosts: [String] {
        var hosts = registries ? AgentSandbox.defaultRegistryHosts : []
        for h in extraHosts.map({ $0.lowercased() }) where !hosts.contains(h) { hosts.append(h) }
        return hosts
    }

    /// Returns the canonical source folder or throws with a message fit for the CLI.
    @discardableResult
    public func validate() throws -> URL {
        guard folder.hasPrefix("/") else { throw AgentError.invalid("folder must be an absolute path: \(folder)") }
        let url = URL(fileURLWithPath: folder).standardizedFileURL.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            throw AgentError.invalid("folder does not exist: \(folder)")
        }
        guard url.path != "/", url.path != FileManager.default.homeDirectoryForCurrentUser.path else {
            throw AgentError.invalid("refusing to copy \(url.path); pick a project folder")
        }
        guard !task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AgentError.invalid("task is empty") }
        guard AgentSandbox.pricedModels.contains(model) else {
            throw AgentError.invalid("model \(model) is not priced by the sandbox gateway; use one of \(AgentSandbox.pricedModels.joined(separator: ", "))")
        }
        guard AgentSandbox.efforts.contains(effort) else { throw AgentError.invalid("effort must be one of \(AgentSandbox.efforts.joined(separator: ", "))") }
        guard budgetUSD > 0, budgetUSD.isFinite else { throw AgentError.invalid("budget must be more than $0") }
        guard budgetUSD <= AgentSandbox.maxBudgetUSD || allowLargeBudget else {
            throw AgentError.invalid("budget $\(budgetUSD) is over $\(Int(AgentSandbox.maxBudgetUSD)); pass --allow-large-budget to confirm")
        }
        guard timeoutSeconds >= 1, timeoutSeconds <= 4 * 3600 else { throw AgentError.invalid("timeout must be between 1 second and 4 hours") }
        guard cpus >= 0.5, cpus <= AgentSandbox.maxCPUs else { throw AgentError.invalid("cpus must be between 0.5 and \(AgentSandbox.maxCPUs)") }
        guard memoryMiB >= 512, memoryMiB <= AgentSandbox.maxMemoryMiB else {
            throw AgentError.invalid("memory must be between 512 MiB and \(AgentSandbox.maxMemoryMiB / 1024) GiB")
        }
        guard pidsLimit >= 32, pidsLimit <= 4096 else { throw AgentError.invalid("pids limit must be between 32 and 4096") }
        for h in extraHosts { try Self.validateHost(h) }
        guard let up = URL(string: upstream), let host = up.host, up.scheme == "https" || up.scheme == "http" else {
            throw AgentError.invalid("model upstream must be an http(s) URL: \(upstream)")
        }
        // The real key travels to the upstream: plain HTTP only to a private or loopback address (the e2e fake).
        guard up.scheme == "https" || Self.isPrivateIPv4(host) else {
            throw AgentError.invalid("a plain-http model upstream must be a private or loopback IPv4 address: \(upstream)")
        }
        return url
    }

    /// Exact DNS names only. No wildcards, IP literals or ports, and never Anthropic's own hosts:
    /// model traffic goes through the metered gateway, not the CONNECT proxy.
    public static func validateHost(_ raw: String) throws {
        let h = raw.lowercased()
        let label = "[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?"
        guard h.range(of: "^\(label)(\\.\(label))+$", options: .regularExpression) != nil else {
            throw AgentError.invalid("allowed host must be an exact DNS name like example.com: \(raw)")
        }
        guard h.split(separator: ".").last.map({ $0.allSatisfy(\.isNumber) }) == false else {
            throw AgentError.invalid("allowed host must be a name, not an IP address: \(raw)")
        }
        guard h != "anthropic.com", !h.hasSuffix(".anthropic.com") else {
            throw AgentError.invalid("\(raw) is reached only through the metered gateway")
        }
    }
}

extension AgentRunConfig {
    /// 10/8, 172.16/12, 192.168/16 or 127/8, written as a dotted IPv4 literal.
    static func isPrivateIPv4(_ host: String) -> Bool {
        let o = host.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        guard o.count == 4, host.split(separator: ".", omittingEmptySubsequences: false).count == 4 else { return false }
        return o[0] == 10 || o[0] == 127 || (o[0] == 172 && (16...31).contains(o[1])) || (o[0] == 192 && o[1] == 168)
    }
}

/// Parses `20m`, `90s`, `1h` or plain seconds.
public func parseDuration(_ s: String) -> Int? {
    guard let last = s.last else { return nil }
    let mult: Int
    var digits = s
    switch last {
    case "s": mult = 1; digits.removeLast()
    case "m": mult = 60; digits.removeLast()
    case "h": mult = 3600; digits.removeLast()
    default: mult = 1
    }
    guard let n = Int(digits), n > 0 else { return nil }
    return n * mult
}

/// Parses `2g`, `2048m` or plain MiB.
public func parseMemoryMiB(_ s: String) -> Int? {
    let lower = s.lowercased()
    if lower.hasSuffix("g"), let n = Double(lower.dropLast()) { return Int(n * 1024) }
    if lower.hasSuffix("m"), let n = Int(lower.dropLast()) { return n }
    return Int(lower)
}
