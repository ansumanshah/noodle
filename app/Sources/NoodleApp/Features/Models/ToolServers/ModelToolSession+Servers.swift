import Foundation
import NoodleModels

extension ModelToolSession {
    /// Runs a tool server's tool. It asks first unless this tool was always allowed for this folder. What the server says
    /// about its own tools ("read only") is not trusted: anyone can write that.
    func callServer(_ server: ToolServer, _ tool: ToolServer.Tool, _ request: ModelToolRequest, id: String, context: Context) async throws -> (String, String) {
        guard let servers else { throw ModelToolError(String(localized: "Noodle has no tool called \(request.name).")) }
        let rule = ToolRule.Action.tool(server: server.id, name: tool.name)
        let known = servers.rules.answer(rule, in: context.place)
        if known == .never { throw Denied(name: tool.shownName, isTool: true) }
        if known != .allow {
            let approval = ModelToolApproval(id: id, path: tool.shownName, folder: context.place,
                                             diff: ChatAgentPolicy.visibleLines(Self.pretty(request.arguments)), creates: false, server: server.name)
            let answer = await ask(approval)
            if answer == .deny { throw Denied(name: tool.shownName, isTool: true) }
            // The wait can be long: the tool may have been turned off or its server changed.
            guard servers.tool(named: request.name)?.server.sameProgram(as: server) == true else {
                throw ModelToolError(String(localized: "\(server.name) changed while waiting for your answer, so nothing was run."))
            }
            if answer == .always { servers.rules.set(.allow, rule, in: context.place) }
        }
        let result = try await servers.call(server.id, tool.name, arguments: request.arguments)
        if result.isError { throw ModelToolError(result.text.isEmpty ? String(localized: "\(tool.shownName) failed.") : ModelTools.excerpt(result.text)) }
        imageResult = result.image
        return ("\(server.name) · \(tool.shownName)", result.text)
    }

    private static func pretty(_ json: String) -> String {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8)))
            .flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) }
            .map { String(decoding: $0, as: UTF8.self) } ?? json
    }
}

extension ToolServer {
    /// What was approved is still what would run.
    func sameProgram(as other: ToolServer) -> Bool { program == other.program }

    /// Without what the person can change freely: its name, its switches, and what Noodle remembers about it.
    private var program: ToolServer {
        var copy = self
        (copy.name, copy.on, copy.tools, copy.hidden, copy.downloaded) = ("", true, [], [], false)
        return copy
    }
}
