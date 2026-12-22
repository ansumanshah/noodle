import AppKit
import NoodleModels

extension ModelsPageStore {
    var agentOn: Bool { agent.isOn(for: chat.current?.id) }

    /// The copy holds work that closing the process would lose: listed changes, a copy that could not be read, or a
    /// reply that is still running.
    var agentHasUnappliedWork: Bool {
        !agent.changes.isEmpty || agent.changesUnknown || (agent.phase == .ready && activity == .prompt)
    }

    /// On asks for a folder once, then copies it and starts the container. Off removes both.
    func setAgent(_ on: Bool) {
        guard on else { Task { await agent.end() }; return }
        guard !demo, let conversation = chat.current?.id ?? beginAgentConversation() else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = String(localized: "Use Folder")
        panel.message = String(localized: "The agent works on a copy of this folder inside a Linux container. Your folder changes only when you press Apply.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await agent.start(folder: url, conversation: conversation) }
    }

    /// A new chat has no id until its first message; Agent needs one to belong to.
    private func beginAgentConversation() -> UUID? {
        chat.beginNewConversation()
        return chat.current?.id
    }

    /// The agent's tools and runner for this turn, when Agent is on for the current chat.
    func agentToolRunner() -> ([[String: Any]], @MainActor (ModelToolRequest) async -> String)? {
        guard agentOn else { return nil }
        agent.beginTurn()
        tools.external = { [agent] request in try await agent.run(request) }
        return (ChatAgentTools.definitions(internet: agent.internet), { [tools] request in
            await tools.run(request, context: .init())
        })
    }

    /// Stop while Agent runs: end the reply and every process in the container.
    func stopAgentRun() {
        agent.stop()
        cancelPrompt()
    }
}
