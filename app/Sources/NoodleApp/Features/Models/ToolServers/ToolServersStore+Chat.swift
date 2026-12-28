import CryptoKit
import Foundation

extension ToolServersStore {
    /// The tools a chat offers the model, in the form the chat API takes.
    var definitions: [[String: Any]] {
        offered.map { name, _, tool in
            let schema = (try? JSONSerialization.jsonObject(with: Data(tool.schema.utf8))) ?? ["type": "object", "properties": [String: Any]()]
            return ["type": "function", "function": ["name": name, "description": tool.description, "parameters": schema] as [String: Any]]
        }
    }

    /// Every tool chats get, under a name no other one has. Where two would share a name, both get a mark made from the server's
    /// id and the tool's own name, so the name means the same tool whatever else is added or turned off later.
    private var offered: [(name: String, server: ToolServer, tool: ToolServer.Tool)] {
        let all = servers.flatMap { server in server.offered.map { (name: server.callName($0.name), server: server, tool: $0) } }
        let counts = Dictionary(all.map { ($0.name, 1) }, uniquingKeysWith: +)
        var taken: Set<String> = []
        return all.compactMap { one in
            var one = one
            if counts[one.name, default: 0] > 1 {
                let mark = SHA256.hash(data: Data((one.server.id.uuidString + one.tool.name).utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
                one.name = one.name.prefix(55) + "_" + mark
            }
            return taken.insert(one.name).inserted ? one : nil
        }
    }

    /// The server and tool behind a name the model used. Only offered tools are found, so a tool that was turned off cannot run.
    func tool(named name: String) -> (server: ToolServer, tool: ToolServer.Tool)? {
        offered.first { $0.name == name }.map { ($0.server, $0.tool) }
    }
}
