import Foundation

/// Changes in a run's patch that deserve a second look before `apply`: new symlinks, and files
/// that tools on the Mac execute or trust (hooks, editor tasks, CI, direnv, agent settings).
public enum AgentPatchReview {
    static let riskyPrefixes = [".claude/", ".codex/", ".cursor/", ".vscode/", ".idea/", ".github/workflows/", ".husky/", ".githooks/"]
    static let riskyNames = [".envrc", ".mcp.json", "hk.pkl", ".pre-commit-config.yaml", "lefthook.yml", ".lefthook.yml", "agents.md", "claude.md"]

    public struct Finding: Sendable, Equatable {
        public let path: String
        public let reason: String
    }

    public static func findings(in patch: String) -> [Finding] {
        var out: [Finding] = []
        var current: String?
        for line in patch.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("diff --git a/"), let range = line.range(of: " b/") {
                let path = String(line[range.upperBound...])
                current = path
                let name = (path as NSString).lastPathComponent
                // Lowercased: the Mac's disk ignores case, so `.Envrc` is `.envrc`.
                if riskyPrefixes.contains(where: { path.lowercased().hasPrefix($0) }) || riskyNames.contains(name.lowercased()) {
                    out.append(Finding(path: path, reason: "runs or configures tools on your Mac"))
                }
            } else if let path = current, line.hasPrefix("new file mode 120000") || line.hasPrefix("new mode 120000") {
                out.append(Finding(path: path, reason: "new symlink"))
            }
        }
        return out
    }
}
