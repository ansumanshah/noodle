# ADR 0028: Noodle's chat tools as an MCP server

Status: accepted. File writes are left for a later decision; opt-in container tools were added by [ADR 0048](0048-containers-without-docker.md).

## Context

The model chat has tools: read a web page, list and read files in folders added to the chat, and write a file after the user approves it in the chat, with undo. Coding agents (Claude Code, Codex, Cursor) speak MCP. Osaurus ships `osaurus mcp install --client cursor|claude-code|codex`. The same tools should reach those agents without a new port or dependency.

## Decision

- **Transport.** `noodle mcp` is a stdio MCP server: one JSON-RPC 2.0 message per line, replies on stdout, nothing else on stdout. The agent launches it, so there is no listener and nothing runs when no agent does. It handles `initialize`, `ping`, `tools/list` and `tools/call`; notifications get no reply. It answers with the client's protocol version when it knows it (2025-11-25, 2025-06-18, 2025-03-26, 2024-11-05), else the newest. Requests are handled one at a time.
- **Tools.** `read_web_page`, `list_folder`, `read_file` and `search_folder`, all read-only. The first three run the chat's own code; `search_folder` is new and reads every file through the same `read_file` path, so it inherits its limits. It stops at 5,000 files, 200 MB read or 200 matches and says which cap stopped it. Tool failures come back as `isError` results; an unknown tool is JSON-RPC error -32602.
- **Folders.** The file tools see only their own list, `directories` in `$NOODLE_HOME/mcp.json`, empty until the user runs `noodle mcp folders add <folder>` (`list`, `rm`). It is separate from `approved_directories` in `vm.json`, so approving a folder for container binds does not hand it to every agent, and the chat's folders belong to single conversations the CLI cannot see. `/` and the home folder itself are refused. A stored folder is used only while its canonical spelling is unchanged (the engine's `canonicalDirectory(root) == root` rule), so a folder later replaced by a symlink drops out. The list is read on every call, so `rm` applies at once.
- **File reads.** Paths go through `ModelToolFiles.resolve` (`realpath`), so `..` and links that leave a folder are refused. The read itself opens the path with `O_NOFOLLOW | O_NONBLOCK`, checks the descriptor with `fstat` (regular file, at most 1 MB) and `F_GETPATH` (still inside a folder), and reads from that descriptor, so a path swapped for a symlink or a FIFO after the check is refused instead of followed or waited on. The app's chat uses the same code.
- **Web reads.** The chat's model path: https only, private and local hosts refused by name, by DNS answer, on every redirect and by the address actually connected.
- **Shared code.** `ModelToolFiles`, `ModelToolError` and the fetch, private-address guard and readability parts of `ModelWebPage` moved from the app into `NoodleModels`, so the app and the CLI run the same checks. The app keeps the pasteboard and chat document parts in an extension. Behaviour and text in the app are unchanged.
- **Writes: left out.** The chat's approval is a card in the transcript that the model's turn waits on, and its undo entries belong to that conversation. Reusing it from a CLI process would need a new channel from `noodle mcp` to the app (a socket or XPC service) and an app that is running. That is a new mechanism, and the agents already have their own file writes with their own approvals.
- **Install.** `noodle mcp install --client codex|cursor [--remove]` adds or removes only the `noodle` entry: `[mcp_servers.noodle]` between marker comments at the end of `~/.codex/config.toml` (`$CODEX_HOME` respected), and `mcpServers.noodle` in `~/.cursor/mcp.json`. A config that is a symlink (stow, chezmoi) is changed at its target, so the link stays. Before the first change the user's file is copied, permissions included, to `<name>.noodle-backup`; an existing backup is never replaced. A config that exists but cannot be read or parsed is refused and left untouched. Codex removal and reinstall touch the block only when it is exactly what Noodle writes (markers, table, `command`, `args`); a `noodle` server the user defined in any TOML spelling (table header, quoted, dotted key, inline table) is refused. Install ends by naming the folders agents can read, or how to add one. For `claude-code` it prints `claude mcp add --scope user noodle -- <noodle> mcp` (and `claude mcp remove --scope user noodle`), because `~/.claude.json` is rewritten by running sessions. The command is the absolute path of the running `noodle`, since agents may start it with a bare PATH.

## Consequences

- Agents read nothing from disk until the user adds a folder with `noodle mcp folders add`. Every agent with Noodle installed sees the same list.
- Each call has a time limit: 20 s for `read_web_page`, 10 s for `search_folder`, 5 s for `list_folder` and `read_file`. A call over its limit is cancelled and answers with an `isError` result naming the tool. Work stuck in a blocking system call cannot be interrupted and is left behind, so a hung mount can still pin a thread until the agent exits.
- `read_file` returns png, jpg, gif and webp files up to 5 MB as MCP `image` content (base64 data and `mimeType`); a larger image is an `isError` result. Chat tools in the app pass images to vision models the same way.
- Cursor's file is rewritten with sorted keys and two-space indent; its content is kept.
- `MCPServerTests`, `MCPFolderSafetyTests`, `MCPInstallTests` and `MCPInstallSafetyTests` cover the protocol, the folder list, FIFO and symlink refusals, search caps, address refusals and config changes that keep other servers, links, backups and unreadable files.
- The readability pass is regex based with no time bound. A hostile page is capped at 500 KB for tool reads but could still make a read slow.

## Alternatives considered

1. **Reuse `vm.json` `approved_directories`.** Less code, but approving a folder for a single-file container bind would also expose it to every agent. Rejected in security review.
2. **HTTP transport on the model server.** Needs a port, auth and a running server; stdio needs none of these.
3. **Writes approved in the app.** See above; revisit once the app has a channel the CLI can reach.
