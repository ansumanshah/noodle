import SwiftUI
import Testing
@testable import NoodleApp

/// The Tools page as it looks: full, empty and the add sheet.
@MainActor @Suite(.serialized) struct ToolServersRenderTests {
    private func shot(_ name: String, _ size: CGSize, _ view: some View) async {
        _ = await RenderHarness.render(view.environment(\.productTone, Route.tools.tone).buttonStyle(.neutralAction)
            .frame(width: size.width, height: size.height).background(WorkspaceStyle.content), name: name, size: size)
    }

    @Test func page() async {
        let store = ToolServersDemo.make()
        await shot("models-tools", CGSize(width: 920, height: 760), ToolServersPage(store: store))
        await shot("models-tools-failed", CGSize(width: 920, height: 620), ToolServersPage(store: store, selected: store.servers.last?.id))
        await shot("models-tools-approvals", CGSize(width: 920, height: 620), ToolServersPage(store: store, selected: ToolServersPage.approvals))
        await shot("models-tools-empty", CGSize(width: 920, height: 520), ToolServersPage(store: ToolServersStore(home: nil, secrets: .memory(), demo: true)))
        ViewText(ToolServersPage(store: store), "tools").expect(shows: ["github", "Only api.github.com", "search_issues", "None of your folders", "Use in chats"])
    }

    @Test func sheet() async throws {
        let store = ToolServersDemo.make()
        var draft = ToolServerDraft(server: try #require(store.servers.first), notes: ["/x is not a folder on this Mac. Add the folder you want to share."])
        draft.server.mounts = [.init(source: "/Users/me/Notes", target: "/Users/me/Notes")]
        await shot("models-tools-add", CGSize(width: 520, height: 330), ToolServerSheet(store: store) { _ in })
        await shot("models-tools-check", CGSize(width: 520, height: 520), ToolServerSheet(store: store, draft: draft) { _ in })
        ViewText(ToolServerSheet(store: store) { _ in }, "add").expect(shows: ["Add Tools", "Paste the setup"])
        ViewText(ToolServerSheet(store: store, draft: draft) { _ in }, "check")
            .expect(shows: ["/x is not a folder", "/Users/me/Notes", "Can change files", "Keychain", "passes them to the server"])
    }

    @Test func approval() async {
        let tool = ModelToolApprovalCard(
            approval: .init(id: "1", path: "search_issues", folder: "/Users/me/shop", diff: "{\n  \"query\" : \"checkout fails\"\n}", creates: false, server: "github")) { _ in }
        await shot("models-tools-approval", CGSize(width: 620, height: 260), tool.padding(Space.panel))
        ViewText(tool, "tool").expect(shows: ["search_issues", "checkout fails", "Allow Once", "Always Allow This Tool", "Deny"])
        let command = ChatAgentApprovalCard(
            pending: .init(action: .run(command: "npm test"), detail: "npm test", always: .command(["npm", "test"]))) { _ in }
        await shot("models-agent-approval", CGSize(width: 620, height: 240), command.padding(Space.panel))
        ViewText(command, "command").expect(shows: ["Run this command in the container?", "npm test", "Allow Once", "Always Allow “npm test”", "Deny"])
    }
}
