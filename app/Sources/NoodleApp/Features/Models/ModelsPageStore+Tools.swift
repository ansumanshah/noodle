import AppKit
import NoodleCore
import NoodleModels

extension ModelsPageStore {
    /// Starts a turn: clears the live cards, returns the chat settings, tool definitions and the runner (none when tools are off).
    func toolRunner() -> (ModelChatSettings, [[String: Any]], (@MainActor (ModelToolRequest) async -> String)?) {
        tools.begin()
        tools.acceptsImages = acceptsImages
        tools.home = demo ? nil : NoodlePaths.resolve().root
        let settings = chat.current?.settings ?? .init()
        tools.external = nil
        if let agentTools = agentToolRunner() { return (settings, agentTools.0, agentTools.1) }
        guard settings.usesTools, let conversationID = chat.current?.id else { return (settings, [], nil) }
        let folders = chat.current?.folders ?? []
        return (settings, ModelTools.definitions(folders: folders), { [self] request in
            let current = chat.conversations.first { $0.id == conversationID }
            let context = ModelToolSession.Context(
                folders: current?.folders ?? [], alwaysWrite: current?.alwaysWriteFolders ?? [],
                allowAlways: { [self] folder in
                    let latest = chat.conversations.first { $0.id == conversationID }
                    chat.setFolders(latest?.folders ?? [], alwaysWrite: (latest?.alwaysWriteFolders ?? []) + [folder])
                })
            return await tools.run(request, context: context)
        })
    }

    /// A chat's profile only fits the model it was made for; switching models drops it.
    func dropProfileForSelection() {
        guard let settings = chat.current?.settings, settings.profile != nil else { return }
        let updated = settings.switching(to: selectedModelID, profiles: ModelProfiles.load(root: NoodlePaths.resolve().root))
        if updated != settings { chat.configure(assistantID: chat.current?.assistantID, settings: updated) }
    }

    var chatFolders: [String] { chat.current?.folders ?? [] }

    func addFolder(_ url: URL) {
        let path = url.standardizedFileURL.path
        guard !chatFolders.contains(path) else { return }
        chat.setFolders(chatFolders + [path])
    }

    /// Picks a folder to share with the model's file tools.
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = String(localized: "Add Folder")
        if panel.runModal() == .OK, let url = panel.url { addFolder(url) }
    }

    func removeFolder(_ path: String) {
        chat.setFolders(chatFolders.filter { $0 != path })
    }

    func undoTool(_ call: ModelToolCall) {
        guard let updated = tools.undoWrite(call), let id = chat.current?.id else { return }
        chat.updateTool(updated, in: id)
    }
}
