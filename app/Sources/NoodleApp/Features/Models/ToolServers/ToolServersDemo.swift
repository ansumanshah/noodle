import Foundation

/// Sample servers for `--demo` and the renders. Nothing here starts a container.
@MainActor enum ToolServersDemo {
    static let store = make()

    static func make() -> ToolServersStore {
        func tool(_ name: String, _ description: String) -> ToolServer.Tool {
            .init(name: name, description: description, schema: #"{"type":"object","properties":{"query":{"type":"string"}}}"#)
        }
        let github = ToolServer(name: "github", image: "ghcr.io/github/github-mcp-server", variables: ["GITHUB_PERSONAL_ACCESS_TOKEN"],
                                network: .sites(["api.github.com"]),
                                tools: [tool("search_issues", "Search issues and pull requests across your repositories."),
                                        tool("get_file_contents", "Read a file or folder from a repository."),
                                        tool("create_issue", "Open a new issue in a repository.")], hidden: ["create_issue"])
        let notes = ToolServer(name: "filesystem", source: .npm, image: ToolServer.nodeImage,
                               command: ["@modelcontextprotocol/server-filesystem", "/Users/me/Notes"],
                               mounts: [.init(source: "/Users/me/Notes", target: "/Users/me/Notes")],
                               tools: [tool("read_text_file", "Read a file as text."), tool("search_files", "Find files by name.")], downloaded: true)
        let time = ToolServer(name: "time", source: .python, image: ToolServer.pythonImage, command: ["mcp-server-time"])
        return ToolServersStore(home: nil, secrets: .memory(), demo: true, servers: [github, notes, time],
                                phases: [github.id: .running, time.id: .failed(String(localized: "The server stopped."))],
                                logs: [github.id: ["GitHub MCP Server running on stdio"]],
                                rules: [.init(folder: "/Users/me/shop", action: .tool(server: github.id, name: "search_issues")),
                                        .init(folder: "/Users/me/shop", action: .command(["npm", "test"])),
                                        .init(folder: "/Users/me/shop", action: .agentWrite, answer: .ask),
                                        .init(folder: ToolRule.everywhere, action: .command(["git", "push"]), answer: .never)])
    }
}
