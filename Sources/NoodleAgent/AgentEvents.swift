import Foundation

public enum AgentEventSource: Sendable { case proxy, agent }

/// One line from the proxy or the runner, already parsed. Unknown lines become `.raw`.
public enum AgentEvent: Sendable, Equatable {
    case proxyReady(allowHosts: [String])
    case meter(model: String, costUSD: Double, spentUSD: Double)
    case budgetExhausted(spentUSD: Double)
    case egressDenied(target: String)
    case egressAllowed(host: String)
    case gatewayDenied(String)
    case gatewayError(String)
    case agentStart(model: String, apiKeySource: String)
    case text(String)
    case tool(name: String, detail: String)
    case result(subtype: String, isError: Bool, costUSD: Double, turns: Int, summary: String)
    case raw(String)
    case status(String)

    /// Parses one output line. Proxy lines carry `"src":"proxy"`; everything else is Claude Code's
    /// `--output-format stream-json` (system init, assistant messages, result). One assistant message
    /// can hold several blocks, so a line yields zero or more events.
    public static func parse(_ line: String, from source: AgentEventSource) -> [AgentEvent] {
        guard let data = line.data(using: .utf8),
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = o["type"] as? String else { return line.isEmpty ? [] : [.raw(line)] }
        let s = { (k: String) in o[k] as? String ?? "" }
        let d = { (k: String) in (o[k] as? NSNumber)?.doubleValue ?? 0 }
        if o["src"] as? String == "proxy" {
            guard source == .proxy else { return [.raw(line)] }
            switch type {
            case "ready": return [.proxyReady(allowHosts: o["allow_hosts"] as? [String] ?? [])]
            case "meter": return [.meter(model: s("model"), costUSD: d("cost_usd"), spentUSD: d("spent_usd"))]
            case "budget_exhausted": return [.budgetExhausted(spentUSD: d("spent_usd"))]
            case "egress_deny": return [.egressDenied(target: s("target"))]
            case "egress_allow": return [.egressAllowed(host: s("host"))]
            case "gateway_deny": return [.gatewayDenied(s("path").isEmpty ? s("reason") + " " + s("model") : s("method") + " " + s("path"))]
            case "gateway_error", "fatal": return [.gatewayError(s("message"))]
            default: return [.raw(line)]
            }
        }
        switch type {
        case "system" where s("subtype") == "init":
            return [.agentStart(model: s("model"), apiKeySource: s("apiKeySource"))]
        case "assistant":
            let blocks = (o["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            return blocks.compactMap { b in
                switch b["type"] as? String {
                case "text":
                    let t = (b["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    return t.isEmpty ? nil : .text(t)
                case "tool_use":
                    return .tool(name: b["name"] as? String ?? "?", detail: toolDetail(b["input"]))
                default: return nil
                }
            }
        case "result":
            return [.result(subtype: s("subtype"), isError: o["is_error"] as? Bool ?? false, costUSD: d("total_cost_usd"),
                            turns: (o["num_turns"] as? NSNumber)?.intValue ?? 0, summary: s("result"))]
        default:
            return []   // tool results, stream deltas and other stream-json chatter
        }
    }

    static func toolDetail(_ input: Any?) -> String {
        guard let i = input as? [String: Any] else { return "" }
        for k in ["command", "file_path", "pattern", "path", "description"] { if let v = i[k] as? String { return clip(v, 200) } }
        return ""
    }

    static func clip(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n)) + "…" : s }

    /// Removes terminal control sequences (C0 except tab and newline, DEL, C1) so agent output
    /// cannot set the clipboard, retitle the window or forge hyperlinks.
    public static func printable(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.filter { c in
            c == "\n" || c == "\t" || !(c.value < 0x20 || c.value == 0x7F || (0x80...0x9F).contains(c.value))
        }))
    }

    /// One NDJSON line for `--json`: the event kind and its terminal text.
    public var jsonLine: String {
        let kind = String(describing: self).prefix { $0 != "(" }
        let o: [String: String] = ["event": String(kind), "text": display ?? ""]
        let data = (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// One line for a terminal.
    public var display: String? {
        switch self {
        case .proxyReady(let hosts): "sandbox ready, it can reach \(hosts.isEmpty ? "no sites" : hosts.joined(separator: ", "))"
        case .meter(let model, let cost, let spent): String(format: "model call %@ $%.4f (run total $%.4f)", model, cost, spent)
        case .budgetExhausted(let spent): String(format: "budget reached at $%.4f; gateway refusing further calls", spent)
        case .egressDenied(let t): "blocked egress to \(t)"
        case .egressAllowed: nil
        case .gatewayDenied(let s): "gateway refused \(s)"
        case .gatewayError(let s): "gateway error: \(s)"
        case .agentStart(let m, _): "agent started" + (m == "local" ? "" : " (\(m))")
        case .text(let t): "› " + Self.clip(t, 400)
        case .tool(let n, let d): "  \(n) \(d)"
        case .result(let sub, let isError, let cost, let turns, _): "agent finished: \(isError && sub == "success" ? "error" : sub)" + (turns > 0 ? ", \(turns) turns" : "") + (cost > 0 ? String(format: ", $%.4f reported by Claude Code", cost) : "")
        case .raw(let s): s.isEmpty ? nil : s
        case .status(let s): s
        }
    }
}
