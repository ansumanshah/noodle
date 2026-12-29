# Noodle architecture

Noodle runs on Apple silicon. The Docker CLI, Compose and Buildx use the Docker Engine API served by `noodled` on a Unix socket. The daemon manages images and container state on the Mac. A small Zig guest process runs containers in a Linux VM built with Apple Virtualization.framework. The SwiftUI app drives the same engine. Local inference and the GitHub Actions runner supervisor have separate lifecycles.

See the [Engine API](engine-api.md), [host and guest protocol](protocol.md), [guest networking](guest-kernel-networking.md), [local model runtime](models.md) and [macOS machines](macos-machines.md) for details. Numbered headings provide stable targets for the decision references in source comments.

## 0010 Disposable coding tasks

`noodle agent run` and Tasks run a coding agent in a container on a copy of the selected folder, including uncommitted files. The live folder changes when you apply the patch. The agent can reach only a proxy that serves approved package hosts and the model gateway. The Linux guest enforces the network restrictions, and the gateway holds the model credentials. Cloud tasks have spending and wall-clock limits. Local model tasks still have a time limit and can reach the package hosts unless they are disabled. See [Sandbox and limits](https://getnoodle.dev/docs/agent/sandbox/).

## 0011 Host loopback

Ordinary containers and build steps can reach Mac loopback TCP services through `host.docker.internal`. The relay is on by default, excludes Noodle-owned loopback listeners and is unavailable on internal networks or in the privileged workload VM. Local services that rely on loopback alone for access control become reachable by ordinary containers. Set `"host_loopback": false` in `vm.json` and restart the daemon to disable the relay. Model access has [its own rules](#0043-model-access-from-compose).

## 0019 GitHub Actions runners

An optional supervisor starts GitHub's just-in-time runner for one job at a time per runner. Linux jobs run in containers with access to the Docker socket. macOS jobs are enabled per repository and run as the signed-in Mac user by default, with access to everything that user can read or change. Use these runners with trusted repositories and workflows. Public repositories require an explicit opt-in. See [Runner security](https://getnoodle.dev/docs/runners/security/) and [disposable macOS runners](#0036-disposable-macos-runner-vms).

## 0021 Guest memory reclaim

The Linux VM can give memory back through its balloon while it is awake. After a quiet period the daemon samples guest use, leaves headroom and skips reclaim when the guest is busy. Guest-bound API activity deflates the balloon. The guest can also reclaim ballooned pages under memory pressure. Memory freed without API or container activity may wait until a later check.

## 0025 Local inference engines

The default pinned runtime, mlx-serve, serves MLX and most GGUF models. A separate pinned llama.cpp runtime handles selected GGUF architectures, models with a projector and some models that exceed mlx-serve's memory budget. Noodle downloads and verifies the required runtime on first use. It runs one of the two runtimes at a time and keeps the same endpoint when switching. See [Local models](models.md).

## 0026 Guest disk reclaim

The guest syncs and trims its ext4 data disk after batched removals and during quiet periods. This releases physical blocks from its sparse image on the Mac. Queued removals can wake the main VM. The privileged workload VM normally waits until its next start. Use `noodle disk reclaim` to apply queued removals and measure reclamation on demand.

## 0027 Image auto-pruning

`noodle disk autoprune DAYS` removes unused images after a configurable period based on last use. It defaults to off. Images referenced by any container and the BuildKit provider image are kept. The check runs at most daily during a quiet period after engine activity. Volumes are outside its scope.

## 0028 MCP server

`noodle mcp` serves MCP over standard input and output. The four web and folder tools read public HTTPS pages and list, read or search explicitly shared folders. Folder grants are separate from container bind approvals and chat attachments. The server also offers [guest desktop reads](#0035-guest-desktop-access). Guest input, [container tools](#0048-container-commands-and-tools) and [database tools](#0049-database-commands-and-tools) each have independent opt-ins. See [MCP setup](https://getnoodle.dev/docs/models/mcp/).

## 0030 Image layer storage

The guest can reconstruct and verify a layer's exact uncompressed tar from its unpacked files and a tar index. Once the guest has verified the layer and the host has saved its catalog entry, Noodle can discard a redundant host blob if the blob can be recovered. Locally generated compressed blobs that cannot be reproduced remain on the Mac. Pushing a pulled layer preserves its original registry digest.

## 0031 Public HTTPS links

`noodle link` opens a Cloudflare quick tunnel through a local proxy for every link. Password protection is optional. `--password` generates a password. Use `--password-stdin` or `--auth -` for your own password to keep it out of the process list. An inline `--auth VALUE` is visible in command arguments. The daemon keeps a salted password hash in memory. The proxy supports browser sessions and HTTP Basic auth. Changing authentication on a live link keeps its URL and ends its sessions. Cloudflare terminates HTTPS and can see requests, including credentials.

## 0032 SOCKS5 proxy

Noodle can route host-side registry traffic, downloads and build base-image fetches through SOCKS5. An explicit Noodle setting takes precedence, followed by `ALL_PROXY` and the applicable macOS SOCKS setting. This setting does not route traffic generated inside containers or build steps.

## 0034 Compose stacks per worktree

`noodle stacks isolate` gives a worktree its own Compose project name through `.env`. It prints the setting for you to apply if the file is tracked. `--remap-ports` opts the repository into choosing a free host port on a bind conflict. Docker clients see the actual port in `docker compose port` and inspect results. Explicit names and external volumes or networks can still be shared across worktrees. See [Worktree stacks](https://getnoodle.dev/docs/containers/worktree-stacks/).

## 0035 Guest desktop access

A helper inside a supported guest provides the accessibility tree and screenshots through a per-machine socket. `noodle mcp --machines` adds clicks, typing, keys and scrolling inside that guest. On macOS, the helper needs Accessibility and Screen Recording permissions inside the guest. Use a disposable machine when delegating desktop access. See [macOS setup](https://getnoodle.dev/docs/containers/computer-use/) and the [Linux desktop helper](../../guest/computer/README.md).

## 0036 Disposable macOS runner VMs

The experimental `noodle runners macos-vm` mode is off by default. It boots a fresh APFS clone of a prepared macOS machine for each job and deletes the clone afterward. While enabled, a VM start failure leaves the job queued. Jobs have NAT network access, including access to listening host services. See [macOS runner VMs](https://getnoodle.dev/docs/runners/macos-vm/).

## 0043 Model access from Compose

In the main VM, a Compose project can use the Model Runner API at `model-runner.docker.internal` without a key if it is authorized through the app's Connections settings or provisions a model through Compose. The relay identifies the calling container and uses its project name and folder. Access is limited to listing models and making inference requests. Revocation applies to new requests. Callers the relay cannot identify may need the keyed address from Connections.

## 0044 Docker option compatibility

Noodle implements supported Docker options and reports unsupported options by name when they would affect isolation or resource behavior. For example, bridge host binding and MTU are supported. Unsupported gateway modes and unknown bind-mount mode words are refused. Some metadata options are accepted and kernel-specific options can produce warnings. See the [Engine API](engine-api.md).

## 0045 Codex in Tasks

Selecting an OpenAI model in Tasks runs Codex. Selecting Claude or a local model runs Claude Code. Codex requires a separate setup and an OpenAI API key. Both agents share the folder copy, egress controls and patch review flow. The gateway uses OpenAI's Responses API for Codex with response storage disabled. Interactive and local-model sessions use Claude Code.

## 0047 Databases in the app

The Databases sidebar connects to supported database containers, outside servers and SQLite files. Connections saved in the app stay in the Keychain. Each database keeps its own tables, tabs and chat. Browsing and charts work without an AI key. For a question sent to Anthropic, Claude proposes structured query choices, which Noodle validates and turns into a read query.

Claude receives the question and schema details, including table and column names, types, links, estimated row counts and eligible notes, common values or enum labels. Noodle screens values and notes for likely private details and uses the same filters for a correction. These checks are heuristic. Review **Preview what's sent** before sending. Result rows stay in the app. See [Ask your data](https://getnoodle.dev/docs/models/data/).

## 0048 Container commands and tools

`noodle container` and `noodle image` provide basic container lifecycle and image operations directly over the Docker Engine API. `noodle mcp --containers` adds container tools for agents. They can publish only on loopback and cannot request host mounts, privileged mode or host networking. Exec and removal require a container marked as created by MCP. Logs and listing also see other containers. An exec that times out can keep running until its container stops.

## 0049 Database commands and tools

`noodle database list|tables|query` and the opt-in `noodle mcp --databases` tools read supported running containers with a published port and a discoverable login. App-saved connections are outside their scope. Each request runs in a short-lived helper process. Discovered logins stay bound to the original container ID and reach it through the engine socket. A missing or replaced container makes the connection fail without falling back to its published host port.

Query results are limited to 1,000 rows. Read controls vary by database. Use credentials limited to reading, since a privileged account can call functions with side effects. Rows returned over MCP can reach the agent's model. See [Database commands](https://getnoodle.dev/docs/cli/) and [MCP setup](https://getnoodle.dev/docs/models/mcp/).

## 0050 Managed settings and audit records

Managed macOS preferences can restrict cloud AI, database hosts, database CLI and MCP access, public links, non-loopback port publishing and updates. Checks run when the operation is requested. Database policy is checked before an open and again before the CLI or MCP returns schema, rows or a detailed error. Database opening records include connection metadata and the decision. Passwords, account names, questions, queries and rows are excluded. A record write failure does not block an otherwise permitted open. See [Company Macs](https://getnoodle.dev/docs/company-macs/).
