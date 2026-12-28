import Foundation
import NoodleCore

/// The docker commands for one run. Pure: building a plan touches nothing, so tests can assert on it.
/// No secret ever enters a plan; the key reaches the proxy over stdin (`AgentOrchestrator`).
public struct AgentSandboxPlan: Sendable, Equatable {
    public let runID: String
    public let config: AgentRunConfig
    /// Copy-on-write clone of the folder, mounted read-write at /work.
    public let workDir: URL
    /// Directory holding prompt.txt, mounted read-only at /run/noodle.
    public let inputDir: URL
    /// IPv4 addresses the Mac resolved for each host the proxy may dial (allow list, npm, model upstream).
    public let pins: [String: [String]]

    public static let label = "dev.getnoodle.agent-run"
    public static let gatewayURL = "http://proxy:8080"
    public static let proxyURL = "http://proxy:3128"
    public static let npmMirrorURL = "http://proxy:4873/"
    static let proxyPorts = [3128, 8080, 4873]
    public static let placeholderKey = "noodle-gateway-placeholder"

    public init(runID: String, config: AgentRunConfig, workDir: URL, inputDir: URL, pins: [String: [String]] = [:]) {
        self.runID = runID
        self.config = config
        self.workDir = workDir
        self.inputDir = inputDir
        self.pins = pins
    }

    /// The guest egress policy for the proxy: each pinned address on 443, the model upstream on its own port.
    /// Nothing else leaves the proxy container, even if proxy.mjs is compromised.
    public var proxyEgress: String {
        let upstream = URL(string: config.upstream)
        var rules: [String] = []
        for host in pins.keys.sorted() {
            let port = host == upstream?.host ? (upstream?.port ?? (upstream?.scheme == "http" ? 80 : 443)) : 443
            for ip in pins[host] ?? [] where !rules.contains("\(ip):\(port)") { rules.append("\(ip):\(port)") }
        }
        return rules.joined(separator: ",")
    }

    var pinsValue: String {
        pins.keys.sorted().map { "\($0)=\(pins[$0, default: []].joined(separator: "|"))" }.joined(separator: ",")
    }

    public var networkName: String { "noodle-agent-\(runID)" }
    public var agentName: String { "noodle-agent-\(runID)" }
    public var proxyName: String { "noodle-agent-\(runID)-proxy" }

    static let hardening = ["--cap-drop", "ALL", "--security-opt", "no-new-privileges"]

    public var createNetwork: [String] {
        ["network", "create", "--internal", "--label", "\(Self.label)=\(runID)", networkName]
    }

    /// Created with -i so `startProxy` can hand it the key on stdin. Created on the internal network and
    /// connected to the bridge second; the default route goes through the bridge, never the internal network.
    public var createProxy: [String] {
        ["create", "-i", "--name", proxyName, "--label", "\(Self.label)=\(runID)", "--network", networkName, "--network-alias", "proxy"]
            + Self.hardening
            + ["--read-only", "--cpus", "0.5", "--memory", "128m", "--pids-limit", "64",
               "-e", "NOODLE_PROXY_MAIN=1",
               "-e", "NOODLE_ALLOW_HOSTS=\(config.allowHosts.joined(separator: ","))",
               "-e", "NOODLE_BUDGET_USD=\(config.budgetUSD)",
               "-e", "NOODLE_UPSTREAM=\(config.upstream)",
               "-e", "NOODLE_PINS=\(pinsValue)",
               "-e", "NOODLE_PROVIDER=\(config.agent == .codex ? "openai" : "anthropic")",
               "-e", "NOODLE_LOCAL_MODEL=\(config.local ? config.model : "")",
               "-e", "NOODLE_NPM_UPSTREAM=\(config.registries ? AgentSandbox.npmRegistry : "")",
               "--label", "\(GuestEgressRule.label)=\(proxyEgress)",
               "--entrypoint", "node", config.image, "/opt/noodle-agent/proxy.mjs"]
    }

    public var connectProxy: [String] {
        ["network", "connect", "bridge", proxyName]
    }

    public var startProxy: [String] { ["start", "-ai", proxyName] }

    /// The agent may reach only the proxy's three ports, enforced by the guest on top of the internal network.
    public func runAgent(proxyIP: String) -> [String] {
        let proxyEnv = ["HTTPS_PROXY", "HTTP_PROXY", "https_proxy", "http_proxy"].flatMap { ["-e", "\($0)=\(Self.proxyURL)"] }
        let egress = Self.proxyPorts.map { "\(proxyIP):\($0)" }.joined(separator: ",")
        let npm = config.registries ? ["-e", "npm_config_registry=\(Self.npmMirrorURL)"] : []
        return ["run"] + (config.interactive ? Self.terminal : []) + ["--name", agentName, "--label", "\(Self.label)=\(runID)", "--network", networkName,
                "--label", "\(GuestEgressRule.label)=\(egress)"]
            + Self.hardening
            + ["--read-only",
               "--tmpfs", "/tmp:rw,mode=1777,size=512m",
               "--tmpfs", "/home/agent:rw,mode=1777,size=256m",
               "--cpus", Self.format(config.cpus), "--memory", "\(config.memoryMiB)m", "--pids-limit", "\(config.pidsLimit)",
               "-v", "\(workDir.path):/work",
               "-v", "\(workDir.path)/.git:/work/.git:ro",
               "-v", "\(inputDir.path):/run/noodle:ro",
               "-e", "HOME=/home/agent",
               "-e", "NO_PROXY=proxy", "-e", "no_proxy=proxy"]
            + agentEnvironment.flatMap { ["-e", $0] }
            + (config.interactive ? (Self.interactiveEnvironment + [sessionLimit]).flatMap { ["-e", $0] } : [])
            + proxyEnv + npm + (config.local ? localEnvironment.flatMap { ["-e", $0] } : [])
            + [config.image]
            + agentArguments
    }

    /// Docker's own keys for leaving a container start with Ctrl-P, which is the previous message in Claude Code.
    static let terminal = ["-it", "--detach-keys", "ctrl-^,ctrl-^,ctrl-^"]
    /// TERM and COLORTERM have no value here: docker reads them from the terminal's environment.
    static let interactiveEnvironment = ["TERM", "COLORTERM", "NOODLE_INTERACTIVE=1", "DISABLE_LOGIN_COMMAND=1", "DISABLE_LOGOUT_COMMAND=1"]

    /// The container ends itself a little after the host would have, for when `noodle` was killed.
    var sessionLimit: String { "NOODLE_SESSION_SECONDS=\(config.timeoutSeconds + 30)" }

    /// Flags for Claude Code, appended to the image's run-claude.sh entry point, which adds bypassPermissions (the
    /// container is the sandbox) and, for a headless run, -p and stream-json output.
    public var claudeArguments: [String] {
        (config.local
            ? ["--model", "local", "--tools", AgentLocalModel.tools.joined(separator: ","), "--system-prompt", AgentLocalModel.systemPrompt]
            : ["--model", config.model, "--effort", config.effort]
                // Works only in a headless run. The gateway and the host hold the budget of an interactive one.
                + (config.interactive ? [] : ["--max-budget-usd", String(format: "%.2f", config.budgetUSD)]))
        + ["--disallowedTools", AgentSandbox.disallowedTools.joined(separator: ","),
         // "user" resolves to the empty tmpfs home, so this loads nothing but the project when asked.
         "--setting-sources", config.projectSettings ? "project" : "user"]
    }

    /// Claude Code takes an unknown model for one with a large window, and would never shorten the conversation in time.
    var localEnvironment: [String] {
        let context = config.contextTokens ?? 32_768
        return ["CLAUDE_CODE_MAX_CONTEXT_TOKENS=\(context)", "CLAUDE_CODE_MAX_OUTPUT_TOKENS=\(min(8192, context / 4))", "CLAUDE_CODE_MAX_RETRIES=3",
                // No single result may take more than a quarter: Claude Code can only shorten what came before the last step.
                "CLAUDE_CODE_FILE_READ_MAX_OUTPUT_TOKENS=\(context / 4)", "BASH_MAX_OUTPUT_LENGTH=\(context / 2)",
                // Side requests (window title, suggested prompts, recap) would hold up the one model on this Mac for minutes.
                "CLAUDE_CODE_DISABLE_TERMINAL_TITLE=1", "CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=false", "CLAUDE_CODE_ENABLE_AWAY_SUMMARY=0"]
    }

    /// Idempotent; each command may fail harmlessly if the object is already gone.
    public var teardown: [[String]] {
        [["rm", "-f", agentName], ["rm", "-f", proxyName], ["network", "rm", networkName]]
    }

    public var killAgent: [String] { ["rm", "-f", agentName] }

    /// Prints `true` while the agent's container runs.
    var agentIsRunning: [String] { ["inspect", "-f", "{{.State.Running}}", agentName] }

    /// The proxy's address and the internal network's gateway, read once the proxy is running.
    public var inspectProxyIP: [String] {
        let n = "(index .NetworkSettings.Networks \"\(networkName)\")"
        return ["inspect", "-f", "{{\(n).IPAddress}} {{\(n).Gateway}}", proxyName]
    }

    /// Dials a closed port on `gateway`, which no rule allows, from inside the proxy. Prints `EPERM` when the guest's
    /// egress policy dropped it, `ECONNREFUSED` when nothing did (an engine that ignores the label).
    public func probeEgress(gateway: String) -> [String] {
        let js = "const s=require('net').connect(9,'\(gateway)');s.on('connect',()=>{console.log('open');process.exit()});"
            + "s.on('error',e=>{console.log(e.code);process.exit()});setTimeout(()=>{console.log('timeout');process.exit()},3000)"
        return ["exec", proxyName, "node", "-e", js]
    }

    /// The prompt, read by run-claude.sh. Not secret; it is mounted read-only.
    public var promptFile: Data { Data(config.task.utf8) }

    static func format(_ d: Double) -> String {
        d == d.rounded() ? String(Int(d)) : String(d)
    }
}
