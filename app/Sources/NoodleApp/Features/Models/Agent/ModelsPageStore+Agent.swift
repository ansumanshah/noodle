import AppKit
import NoodleCore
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
        let promise = String(localized: "The agent works on a copy of this folder inside a Linux container. Your folder changes only when you press Apply.")
        guard let url = NSOpenPanel.folder(prompt: String(localized: "Use Folder"), message: promise) else { return }
        // The size is remembered from last time, and a larger model may be running now.
        let refusal = agentMemoryRefusal(agent.setup.memoryGiB)
        Task {
            if refusal != nil { agent.setup.memoryGiB = 1 }
            await agent.start(folder: url, conversation: conversation)
            if let refusal, agent.phase == .ready { agent.notice = refusal }
        }
    }

    func setAgentMemory(_ gib: Int) {
        if let refusal = agentMemoryRefusal(gib) { agent.notice = refusal; return }
        Task { await agent.change { $0.memoryGiB = gib } }
    }

    private func agentMemoryRefusal(_ gib: Int) -> String? {
        ChatAgentSetup.refusal(memoryGiB: gib, modelBytes: residentBytes ?? 0, vmMiB: VMSettings.load(paths: NoodlePaths.resolve()).memoryMiB)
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
        let folders = agent.folder.map { [$0.path] } ?? []
        return (ChatAgentTools.definitions(agent.setup) + (tools.servers?.definitions ?? []), { [tools] request in
            await tools.run(request, context: .init(folders: folders))
        })
    }

    /// Stop while Agent runs: end the reply and every process in the container.
    func stopAgentRun() {
        agent.stop()
        cancelPrompt()
    }
}
