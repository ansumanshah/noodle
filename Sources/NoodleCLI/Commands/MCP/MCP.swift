import Foundation
import NoodleCore

private let mcpUsage = "usage: noodle mcp [--machines] | noodle mcp install --client claude-code|codex|cursor [--remove] | noodle mcp folders list|add|rm <absolute-folder>"

func cmdMCP(_ args: [String]) {
    let folders = MCPFolders(file: paths.root.appendingPathComponent("mcp.json"), home: home)
    switch args.first {
    case nil: serveMCP(folders, input: false)
    case "--machines" where args.count == 1: serveMCP(folders, input: true)
    case "folders": mcpFolders(Array(args.dropFirst()), folders)
    case "install":
        var rest = Array(args.dropFirst())
        let remove = rest.contains("--remove")
        rest.removeAll { $0 == "--remove" }
        guard rest.count == 2, rest[0] == "--client", let client = MCPClient(rawValue: rest[1]) else { usageDie(mcpUsage) }
        do {
            out(try client.apply(command: selfDirectory() + "/noodle", remove: remove,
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
/// `--machines` adds click, type, key and scroll inside machines (ADR 0035); without it every tool only reads.
private func serveMCP(_ folders: MCPFolders, input: Bool) -> Never {
    let server = MCPServer(version: version, folders: { folders.usable }, machines: MCPMachineTools(home: paths.root, input: input))
    while let line = readLine(strippingNewline: true) {
        guard !line.trimmingCharacters(in: .whitespaces).isEmpty,
              let reply = try? blocking({ await server.reply(to: Data(line.utf8)) }) else { continue }
        try? FileHandle.standardOutput.write(contentsOf: reply + Data("\n".utf8))
    }
    exit(0)
}
