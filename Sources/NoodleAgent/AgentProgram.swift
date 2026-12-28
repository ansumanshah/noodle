import Foundation

/// The coding agent in the sandbox. The model decides which one: OpenAI's run in Codex, every other in Claude Code.
/// What both share (copy, networks, egress rules, limits, patch) knows nothing about this type.
public enum AgentProgram: String, Sendable, CaseIterable {
    case claude, codex

    public init(model: String) { self = AgentSandbox.codexModels.contains(model) ? .codex : .claude }

    public var name: String { self == .claude ? "Claude Code" : "Codex" }
    /// Who gets what the agent reads, and is paid.
    public var company: String { self == .claude ? "Anthropic" : "OpenAI" }

    /// The sandbox image, whose tag names the agent's version.
    public var image: String { self == .claude ? AgentSandbox.defaultImage : "noodle-agent-sandbox:codex-\(AgentSandbox.codexVersion)-1" }
    /// The image's part of tools/agent-sandbox/Dockerfile.
    public var buildTarget: String { rawValue }
    /// Where the gateway sends model calls.
    public var upstream: String { self == .claude ? AgentSandbox.modelUpstream : "https://api.openai.com" }
    /// The variable the agent reads its key from. In the container it holds a placeholder.
    public var keyVariable: String { self == .claude ? "ANTHROPIC_API_KEY" : "OPENAI_API_KEY" }

    /// The company's own sites are reached only through the metered gateway, and a ChatGPT login never.
    public func isOwnSite(_ host: String) -> Bool {
        let sites = self == .claude ? ["anthropic.com"] : ["openai.com", "chatgpt.com"]
        return sites.contains { host.lowercased() == $0 || host.lowercased().hasSuffix("." + $0) }
    }
}

extension AgentSandbox {
    /// Codex in its sandbox image. Changing it means building that image again.
    public static let codexVersion = "0.179.0"
    /// OpenAI models the gateway prices (tools/agent-sandbox/openai.mjs), the strongest first.
    public static let codexModels = ["gpt-6.3-astra", "gpt-6.2-sol", "gpt-6.1-terra", "gpt-6-luna"]
    /// Every model with a price. Any other is refused, or is one on this Mac.
    public static let pricedModels = claudeModels + codexModels
}

extension AgentSandboxPlan {
    /// The variables only this agent reads.
    var agentEnvironment: [String] {
        let key = "\(config.agent.keyVariable)=\(Self.placeholderKey)"
        // Codex has the gateway's address in the image's codex.toml.
        return config.agent == .claude ? ["ANTHROPIC_BASE_URL=\(Self.gatewayURL)", key] : [key]
    }

    /// Flags for the agent, appended to the image's entry point.
    public var agentArguments: [String] {
        guard config.agent == .codex else { return claudeArguments }
        return ["--model", config.model, "-c", "model_reasoning_effort=\(config.effort)"]
            // AGENTS.md. A project's own .codex settings are never loaded: Codex skips them in a folder nobody trusted.
            + (config.projectSettings ? [] : ["-c", "project_doc_max_bytes=0"])
    }
}
