import Foundation

/// Names the program behind a request from its User-Agent and where it came from.
public enum ModelRequestClient {
    /// Matched in order against the lowercased User-Agent.
    private static let known: [(String, String)] = [
        ("claude-cli", "Claude Code"), ("claude-code", "Claude Code"), ("cursor", "Cursor"), ("opencode", "OpenCode"),
        ("codex", "Codex"), ("cline", "Cline"), ("aider", "Aider"), ("continue", "Continue"), ("copilot", "GitHub Copilot"),
        ("zed/", "Zed"), ("noodle", "Noodle"), ("anthropic", "Anthropic SDK"), ("openai", "OpenAI SDK"), ("ollama", "Ollama client"),
        ("curl/", "curl"), ("mozilla/", "Browser"),
    ]

    public static func name(userAgent: String?, container: Bool = false) -> String {
        let agent = userAgent?.trimmingCharacters(in: .whitespaces) ?? ""
        let lower = agent.lowercased()
        let match = known.first { lower.contains($0.0) }?.1
        let name = match ?? (agent.isEmpty ? nil : String(agent.prefix(60)))
        guard container else { return name ?? "Unknown client" }
        return name.map { "Container · \($0)" } ?? "Container"
    }
}
