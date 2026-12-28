import Foundation
import NoodleCore

private let mcpUsage = """
usage: noodle mcp [--machines] [--containers] [--databases] | noodle mcp install --client claude-code|codex|cursor
       [--containers] [--databases] [--remove]
       | noodle mcp folders list|add|rm <absolute-folder>
"""

func cmdMCP(_ args: [String]) {
    let folders = MCPFolders(file: paths.root.appendingPathComponent("mcp.json"), home: home)
    let flags = Set(args)
    if flags.isSubset(of: ["--machines", "--containers", "--databases"]), flags.count == args.count {
        serveMCP(folders, input: flags.contains("--machines"), containers: flags.contains("--containers"), databases: flags.contains("--databases"))
    }
    switch args.first {
    case "folders": mcpFolders(Array(args.dropFirst()), folders)
    case "install":
        var rest = Array(args.dropFirst())
        let remove = rest.contains("--remove"), extra = MCPClient.extras.filter(rest.contains)
        rest.removeAll { $0 == "--remove" || MCPClient.extras.contains($0) }
        guard rest.count == 2, rest[0] == "--client", let client = MCPClient(rawValue: rest[1]) else { usageDie(mcpUsage) }
        do {
            out(try client.apply(command: selfDirectory() + "/noodle", remove: remove, extra: extra,
                                 home: URL(fileURLWithPath: home, isDirectory: true), environment: env))
            if !remove { out(folders.summary) }
        } catch { die(error.localizedDescription) }
    default: usageDie(mcpUsage)
    }
}

private func mcpFolders(_ args: [String], _ folders: MCPFolders) {
    do {
        switch (args.first, args.count) {
        case ("list", 1): for path in folders.usable { out(path) }
        case ("add", 2): out("Agents using `noodle mcp` can now read \(try folders.add(args[1])).")
        case ("rm", 2), ("remove", 2): out("Removed \(try folders.remove(args[1])). Agents lose access at their next call.")
        default: usageDie(mcpUsage)
        }
    } catch { die(error.localizedDescription) }
}

// shortcut: one request at a time, so a slow web read delays the next call; upgrade if clients send in parallel.
/// Reads one JSON-RPC message per line until the client closes stdin. Stdout carries only replies.
/// `--machines` adds click, type, key and scroll inside machines (ADR 0035) `--containers` the container tools
/// (ADR 0048) and `--databases` the database tools (ADR 0049); without them every tool only reads.
private func serveMCP(_ folders: MCPFolders, input: Bool, containers: Bool, databases: Bool) -> Never {
    let server = MCPServer(version: version, folders: { folders.usable }, machines: MCPMachineTools(home: paths.root, input: input),
                           containers: containers ? MCPContainerTools(socketPath: socketPath) : nil,
                           databases: databases ? MCPDatabaseTools(client: DatabaseClient(engine: ContainerEngine(socketPath: socketPath), opener: .agent)) : nil)
    while let line = readLine(strippingNewline: true) {
        guard !line.trimmingCharacters(in: .whitespaces).isEmpty,
              let reply = try? blocking({ await server.reply(to: Data(line.utf8)) }) else { continue }
        try? FileHandle.standardOutput.write(contentsOf: reply + Data("\n".utf8))
    }
    exit(0)
}
