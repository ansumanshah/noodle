import Foundation

extension AgentEvent {
    /// One line of `codex exec --json`, as the events a Claude Code run has.
    static func parseCodex(_ line: String) -> [AgentEvent] {
        guard let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any], let type = o["type"] as? String else {
            return line.isEmpty ? [] : [.raw(line)]
        }
        let item = o["item"] as? [String: Any] ?? [:]
        switch (type, item["type"] as? String) {
        case ("item.started", "command_execution"):
            return [.tool(name: "Bash", detail: clip(command(item["command"] as? String ?? ""), 200))]
        case ("item.completed", "file_change"):
            return (item["changes"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String }
                .map { .tool(name: "Edit", detail: clip($0.replacingOccurrences(of: "/work/", with: ""), 200)) }
        case ("item.completed", "agent_message"):
            let text = (item["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? [] : [.text(text)]
        case ("turn.completed", _):
            // The last message is the summary (AgentOrchestrator.record), and only the gateway knows the cost.
            return [.result(subtype: "success", isError: false, costUSD: 0, turns: 0, summary: "")]
        case ("turn.failed", _):
            return [.result(subtype: "error", isError: true, costUSD: 0, turns: 0, summary: reason((o["error"] as? [String: Any])?["message"] as? String ?? ""))]
        default:
            return []   // what a command printed, reasoning, and warnings about Codex's own settings
        }
    }

    /// `/bin/bash -lc 'npm test'` as `npm test`.
    private static func command(_ text: String) -> String {
        guard let match = text.wholeMatch(of: /\S*sh -lc (.+)/.dotMatchesNewlines()) else { return text }
        let inner = String(match.1)
        for quote in ["'", "\""] where inner.count > 1 && inner.hasPrefix(quote) && inner.hasSuffix(quote) { return String(inner.dropFirst().dropLast()) }
        return inner
    }

    /// Codex quotes a refusal as the whole JSON answer it got.
    private static func reason(_ message: String) -> String {
        let answer = (try? JSONSerialization.jsonObject(with: Data(message.utf8))) as? [String: Any]
        return (answer?["error"] as? [String: Any])?["message"] as? String ?? message
    }
}
