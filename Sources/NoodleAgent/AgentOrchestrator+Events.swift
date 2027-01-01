import Foundation

// What the proxy and Claude Code report while a run goes on.
extension AgentOrchestrator {
    /// The CLI must authenticate with the (placeholder) API key the gateway swaps out. Any other
    /// source would mean an OAuth login or a subscription is being billed instead.
    public static let expectedKeySource = "ANTHROPIC_API_KEY"

    /// Each docker process is one stream. The agent can print anything, including lines that look
    /// like proxy events, so only the proxy's own stream may produce proxy events.
    func handle(_ line: String, from source: AgentEventSource, _ emit: @Sendable (AgentEvent) -> Void) {
        let events = source == .agent && config.agent == .codex ? AgentEvent.parseCodex(line) : AgentEvent.parse(line, from: source)
        lock.withLock {
            if let h = eventsHandle { try? h.write(contentsOf: Data((line + "\n").utf8)) }
        }
        for event in events {
            record(event)
            switch event {
            case .proxyReady: emit(event)
            // Claude Code has the screen. The lines are in events.ndjson, and the end of the run sums them up.
            case _ where config.interactive: break
            // Claude Code makes up a price for a local model.
            case .meter where config.local: break
            case .result(let subtype, let isError, _, let turns, let summary) where config.local:
                emit(.result(subtype: subtype, isError: isError, costUSD: 0, turns: turns, summary: summary))
            default: emit(event)
            }
        }
    }

    private func record(_ event: AgentEvent) {
        lock.withLock {
            switch event {
            case .proxyReady: proxyReady = true
            case .meter(_, _, let spent):
                let previous = meta?.gatewaySpentUSD ?? 0
                meta?.gatewaySpentUSD = max(previous, spent)
                if !config.local, spent >= config.budgetUSD, stopReason == nil { stopReason = .budgetExceeded }
            case .budgetExhausted(let spent):
                let previous = meta?.gatewaySpentUSD ?? 0
                meta?.gatewaySpentUSD = max(previous, spent)
                if stopReason == nil { stopReason = .budgetExceeded }
            case .egressDenied(let t):
                if meta?.blockedEgress.contains(t) == false { meta?.blockedEgress.append(t) }
            case .agentStart(_, let source) where source != Self.expectedKeySource:
                meta?.note = "Claude Code reported apiKeySource \(source.isEmpty ? "none" : source), expected \(Self.expectedKeySource); stopped"
                if stopReason == nil { stopReason = .failed }
            case .text(let text): lastMessage = text
            case .gatewayError(let message): proxyError = message
            case .result(let subtype, let isError, let cost, _, let summary):
                if config.local, isError, summary.hasPrefix("Prompt is too long") {
                    meta?.note = "The task needed to read more at once than \(config.model) can hold. Try a smaller task, or a larger model."
                }
                meta?.cliCostUSD = config.local || config.agent == .codex ? nil : cost
                // Codex has no summary of its own: its last message is one.
                meta?.summary = summary.isEmpty && config.agent == .codex ? lastMessage : summary
                if subtype == "error_max_budget_usd", stopReason == nil { stopReason = .budgetExceeded }
                if !config.local, cost >= config.budgetUSD, stopReason == nil { stopReason = .budgetExceeded }
            default: break
            }
        }
    }
}
