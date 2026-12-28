# ADR 0010: Coding agents in disposable containers

Status: accepted. Left out of 26.11.1; enabled in the CLI in 26.12.8, after the proxy review ([verification/agent-proxy-review.md](../verification/agent-proxy-review.md)) and with egress enforced in the guest. Claude Code was the only agent until [ADR 0045](0045-codex-in-tasks.md) added Codex.

## The Tasks page (2026-12-25)

The app runs `noodle agent … --json` as a child process instead of linking the orchestrator, so the copy, the limits and the teardown have one implementation, and a task goes on when the app quits. Stop sends SIGINT and never kills, because the command has containers to remove. The app reads the same run records, so tasks started in Terminal are listed too, but can't be stopped from the page. Unlike the command, the page stores the API key: in the login Keychain, handed to the command in its environment. If it can't be read the task does not start, so another key is never spent instead.

## Context

Isolation is what Noodle sells, and a coding agent is the workload that most needs it. It runs code it just wrote, installs packages that run their own install scripts, and reads repository text that can talk it into doing something else. On a Mac it does all of that as the user, next to `~/.ssh`, the keychain, cloud credentials and every other checkout.

`noodle agent run <folder> --task "..."` copies the folder into a throwaway Linux container, runs headless Claude Code there with network, resource and spend limits, streams what it does, and hands back a patch. Nothing touches the real folder until the user applies the patch.

| Use case | Why a sandbox and not the Mac | Value |
|---|---|---|
| A. Untrusted or unfamiliar code: a cloned repo, a stranger's PR, a bug fix in a project you have not read. | Its tests, build scripts and `postinstall` hooks run with full access to your home directory. In the container they see only the copy. | High. This is the risk a worktree cannot touch. |
| B. Risky, dependency-heavy changes: a framework upgrade, bumping every dependency, a codemod, then build and test until it passes. | The agent has to `npm install` or `pip install` and run arbitrary package code. | High. It is the most common long agent task and the one that most often runs foreign code. |
| C. Parallel agents on one repo. | Each run has its own copy. | Medium. A worktree already gives this, and a 16 GB host limits it to one or two runs. |
| D. Trying a task cheaply and discarding it. | A failed attempt costs nothing. | Low. A worktree or `git stash` does this. |

The slice targets A and B, which share one flow: hand over a folder, a task and a budget, and get back a reviewable patch, the full event log and the agent's own summary of what passed and what it could not verify. C works but is capped at one run per host by a lock. D comes free.

**In:** an absolute folder, a task (`--task` or `--task-file`), a dollar budget (default $1), a wall-clock cap (default 20 minutes), optionally a model, effort, CPU and memory caps, and extra egress hosts.

**Out:** `~/.noodle/agent-runs/<id>/` with `changes.patch` (binary-safe git diff), `events.ndjson` (Claude Code's stream-json plus the proxy's egress and spend lines) and `meta.json` (status, gateway-metered spend, Claude Code's own cost estimate, changed files, blocked egress, summary). Structured test results are not parsed in v1. They are in the log and summary.

**Review and apply:** `noodle agent diff <id>`, then `noodle agent apply <id>` (`git apply --check`, then `git apply`, with `--index` when the index matches the folder). Apply never commits and never leaves conflict markers: if the files changed since, it refuses. `noodle agent undo <id>` puts back copies that `apply` keeps in the run's folder, merges around later edits elsewhere in a file, and refuses when the same places changed. It does not reverse the patch: git looks for matching text anywhere in a file, so in a file with repeated blocks it could rewrite the person's own lines. `noodle agent list`, `show` and `rm` manage records.

What must never happen:

1. **Host writes.** The agent never gets the live folder, `.git` included. The only host write is `apply`, by the user.
2. **Key leak.** The API key never sits in an image layer, container config or environment, `docker inspect`, `~/.noodle/state.json`, a bind mount, a log or a run record.
3. **Runaway cost.** Spend stops at the run's budget, enforced outside the agent, and the session's grant is never exceeded.
4. **Network exfiltration.** The agent reaches only the model gateway and an exact-hostname allow list.
5. **Leftovers.** Containers, the network and the copy are removed on every exit path, including kills and setup failures.

Compared with Claude Code in a git worktree:

| | Worktree on the Mac | Noodle sandbox |
|---|---|---|
| Uncommitted and untracked files | Missing; the worktree starts at a commit | Included (APFS clone of the folder as it is) |
| Commands and package scripts | Run as you, with your home directory, keychain, SSH agent and network | Run in a Linux container with only the copy, no capabilities, read-only rootfs |
| Network | Anything | Gateway plus allow list; denials logged |
| API key | In the agent's environment | Never in the container; the gateway adds it |
| Spend cap | `--max-budget-usd` inside the agent only | Gateway hard cap and host watchdog as well |
| Result | A branch with the agent's commits | One patch you review and apply |
| Cost | Free, instant | A ~400 MB image once, 2 GiB RAM while running, seconds to start |

A worktree is right for trusted code you are actively steering. The sandbox is for A and B.

Constraints:

- Noodle's Docker API is the container layer. Everything below is plain `docker` CLI against Noodle's socket, reusing tested behavior (`--internal` networks, multi-network attach, CPU, memory and pids limits, tmpfs, read-only rootfs, cap drop) instead of adding engine code.
- Noodle has no per-container egress allow list. `docker network create --internal` is the only verified egress block.
- Noodle persists each container's full config, including `Env`, in `~/.noodle/state.json`, and `docker inspect` shows it. A key passed with `docker run -e` would be written to disk.
- The host is a 16 GB Mac that also runs the VM, Xcode and other agents.
- No accounts, no telemetry. The key comes from the user's environment or a secret manager and is never stored.
- Claude Code ships under Anthropic's commercial terms and Noodle is Apache-2.0, so the repository must not vendor it.

## Decision

### Agent and orchestrator

Headless Claude Code runs in the container, driven by a Swift orchestrator on the host (`Sources/NoodleCLI/Commands/Agent`, Foundation only, behind `noodle agent`). The orchestrator never sees model traffic. The CLI (`@anthropic-ai/claude-code`, pinned 2.1.353) runs with `--output-format stream-json --verbose`, `--max-budget-usd`, `--model`, `--effort` and `--permission-mode bypassPermissions`. Bypassing permission prompts is acceptable only because the container is the sandbox, and it is never used on the host. All built-in tools act on the container's filesystem. The host parses the stream (`system/init`, `assistant`, `result`) and checks that `init.apiKeySource` is `ANTHROPIC_API_KEY`, so a run can never fall back to an OAuth login or subscription.

### Image

`noodle-agent-sandbox:<cli version>-<sandbox revision>`, built locally by `noodle agent build` from `tools/agent-sandbox/`:

- `node:22-bookworm-slim` (glibc, so the CLI's non-musl `linux-arm64` binary is used), plus `git`, `ca-certificates`, `ripgrep`, `bash` and `curl`.
- Claude Code installed by `npm ci` from a committed lockfile at build time on the user's machine. Nothing Anthropic-licensed is in the Noodle source tree or a release artifact.
- `run-claude.sh` (entry point), `sandbox-note.md` (appended system prompt telling the agent where it is) and `proxy.mjs` (egress proxy and model gateway). One image serves both containers.
- A non-root `agent` user (uid 1000). No secrets, key or user code in any layer.

### Mount strategy: an APFS clone, never the live checkout

1. `cp -c -Rp <folder> ~/.noodle/agent-runs/<id>/work` makes a copy-on-write APFS clone that includes uncommitted and untracked files and costs almost no disk until the agent writes.
2. If the folder is not a git repository, the copy gets `git init`. If `.git` is a pointer file (a worktree or submodule), the pointer is removed from the copy and a fresh repository made, so nothing can write through to the original object store.
3. Common dependency and build folders (`node_modules/`, `.venv/`, `target/`, `.build/` and others) are added to the copy's `.git/info/exclude`, so install output never lands in the patch.
4. Before the container starts, the host records a baseline tree with a private index (`GIT_INDEX_FILE=<run>/index/base.index git add -A && git write-tree`). The copy's own index is never touched.
5. The container sees `work` read-write at `/work`, `work/.git` read-only over `/work/.git`, and the prompt directory read-only at `/run/noodle`. The original folder path never appears in a bind. All binds are directories, which Noodle allows without share approval.

### Egress: an internal network plus a proxy container

Each run creates `noodle-agent-<id>` with `--internal`, and the agent container attaches only to it, so it has no route out. A second container from the same image runs `proxy.mjs`. It is created on the internal network with alias `proxy`, then connected to the default bridge. The order matters: Noodle gives the network attached last the default route, even when the other is `--internal`. (Fixed 2026-12-10: an internal network never gets the default route, so the order no longer matters.) The proxy serves two ports:

- **`:3128`, an HTTP CONNECT proxy** used through `HTTPS_PROXY` and `HTTP_PROXY`. Exact hostnames on the allow list, port 443 only, and plain-HTTP proxying is refused. The proxy answers the CONNECT, then reads the TLS ClientHello and dials only when its server name equals the requested host, so a tunnel to a shared CDN address cannot carry another customer's site. It dials the addresses the host pinned (below), never resolving names itself. Default list: `pypi.org`, `files.pythonhosted.org`, `index.crates.io`, `static.crates.io` (see "Package registries"). `--allow-host` adds more (exact names only; IP literals, wildcards and `*.anthropic.com` are refused). `--no-registries` drops the defaults and the npm mirror. Every denial is an event.
- **`:4873`, a read-only npm registry.** `GET` and `HEAD` go to `https://registry.npmjs.org` with a fixed host and a short header allow list; every other method is refused and logged. The agent gets `npm_config_registry=http://proxy:4873/`, and npm's default `replace-registry-host` sends tarball downloads there too.
- **`:8080`, the model gateway.** The agent's `ANTHROPIC_BASE_URL` is `http://proxy:8080` and `NO_PROXY=proxy`. The gateway forwards only `POST /v1/messages` and `POST /v1/messages/count_tokens` (optionally `?beta=true`) to `https://api.anthropic.com`. It drops the client's `x-api-key` and `authorization`, adds the real key, and meters usage. Because the agent can call the gateway directly with `curl`, the gateway checks every body: it must be a JSON object naming a priced model. `mcp_servers`, `container`, `speed`, `service_tier` and `inference_geo` are refused. Any tool whose `type` is not `custom` (server tools: web search, web fetch, code execution, MCP toolsets, computer use) is refused. Any content `source` in `system` or `messages`, nested ones included, that is not `base64`, `text` or `content` is refused, because Anthropic fetches `url` sources itself and `file` sources read the Files API. `max_tokens` must be a positive integer. `anthropic-beta` values for MCP, code execution, web tools, computer use, skills, files, fast mode, the advisor and 1M context are dropped. Bodies are capped at 32 MiB, and an upstream call is aborted after 15 minutes.

All three ports listen only on the proxy's address on the internal network, so other containers on the default bridge cannot use the key or the allow list.

### Egress enforced in the guest

The proxy is not the only control. Both containers carry the engine label `dev.getnoodle.egress`, and the guest agent installs table `noodle-egress` in each container's own network namespace before its workload runs: an output chain with policy drop that accepts loopback, replies and the listed IPv4 rules ([protocol.md](../architecture/protocol.md), "Egress policy"). The table dies with the namespace. The engine refuses the label with `--privileged` or `NET_ADMIN`, and the run's containers drop every capability, so neither can remove it.

- **Agent:** the proxy's address on 3128, 8080 and 4873, read with `docker inspect` once the proxy is ready. The VM's own address on the internal bridge and any other container are dropped, on top of the internal network's forward isolation.
- **Proxy:** before the run, the orchestrator resolves every allowed host, `registry.npmjs.org` and the model API on the Mac (IPv4, at most two addresses each, at most 32 rules in all) and passes them to the proxy as `NOODLE_PINS`. The proxy container may reach only those addresses, on 443 (the model upstream on its own port). The proxy dials the pinned addresses, so DNS cannot steer it, and an exploit of `proxy.mjs` or Node gains no new destination.

### Package registries

Decision: the default list holds only hosts that serve reads and nothing else on the same name, and npm goes through the read-only mirror.

- `proxy.golang.org` and `sum.golang.org` are off: they fetch modules from any origin a request names, so a plain GET carries data to an attacker's server without any account. Go modules need `--allow-host proxy.golang.org --allow-host sum.golang.org`, or vendored modules.
- `registry.npmjs.org` and `registry.yarnpkg.com` are off as tunnels: publishing and logging in use the same host, so a token planted in the repository would let the agent publish the code. The `:4873` mirror passes reads only. Yarn 1 lockfiles that name `registry.yarnpkg.com` fail; pnpm and npm work.
- `crates.io` is off: it hosts the publish API. Cargo builds use only `index.crates.io` and `static.crates.io`.
- `pypi.org` and `files.pythonhosted.org` stay: uploads go to `upload.pypi.org`, which is not on the list.

A full TLS-terminating mirror for every registry was rejected for now: it needs a CA inside the sandbox and per-registry rewriting.

The agent container never receives the Mac loopback relay of [ADR 0011](0011-host-loopback-access.md). It attaches only to the internal network, the guest skips internal networks when installing the relay redirect, an input guard drops connections to the relay listener that were not redirected, and the relay also checks the original destination against the VM gateway. The proxy sits on the bridge for its allow-listed egress, so this statement covers the agent container, not every process in the sandbox. An agent-specific e2e case for this remains open.

`api.anthropic.com` is reachable only through the gateway, never through CONNECT, so every model call is metered and the agent never holds a usable key. The image sets `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1`, `DISABLE_TELEMETRY=1`, `DISABLE_ERROR_REPORTING=1` and `DISABLE_AUTOUPDATER=1`. Anything else the CLI tries fails closed and is logged. `WebSearch` and `WebFetch` are disallowed, because server-side web tools would bypass the egress policy.

### Resource caps

Defaults for a 16 GB host that already gives the VM its own budget:

| Container | CPUs | Memory | pids | Other |
|---|---|---|---|---|
| agent | 2 | 2 GiB | 512 | `--cap-drop ALL`, `no-new-privileges`, read-only rootfs, tmpfs `/tmp` (512 MiB) and `/home/agent` (256 MiB) |
| proxy | 0.5 | 128 MiB | 64 | same hardening, no mounts |

`--cpus` and `--memory` override, refused above 4 CPUs or 6 GiB. One run runs at a time per host, enforced with `flock` on `~/.noodle/agent-runs/.lock`.

### API key injection

Passing `ANTHROPIC_API_KEY` through the container environment would put the key in `state.json` and `docker inspect`. Instead:

1. The orchestrator takes the key from `NOODLE_AGENT_KEY_COMMAND` (split on spaces, no shell, stdout read into memory), else `ANTHROPIC_API_KEY` in its own environment, else `fnox get ANTHROPIC_CREDITS_KEY`. `fnox` is resolved to an absolute path, because GUI-launched processes get a bare `PATH`. The key and its source redact themselves in descriptions.
2. The proxy container is created with `-i`, attached to the internal network, then started with `docker start -ai`. The orchestrator writes the key as the first line of that process's stdin and closes it. `proxy.mjs` reads one line, keeps it in the gateway closure and serves.
3. The agent container's environment holds `ANTHROPIC_API_KEY=noodle-gateway-placeholder`, so Claude Code reports `apiKeySource: ANTHROPIC_API_KEY` and bills the API key rather than a login. The gateway discards the placeholder.
4. `ANTHROPIC_*`, `CLAUDE_*` and `NOODLE_AGENT_KEY_COMMAND` are removed from the environment of every `docker` child process, so a key exported in the user's shell cannot ride along.

### Budget and wall-clock caps

Three independent layers, so no single bug overspends:

1. **Claude Code:** `--max-budget-usd`. It stops with `error_max_budget_usd` after it notices the overrun.
2. **Gateway hard cap.** The proxy reads `usage` from every response (JSON and SSE `message_start` and `message_delta`, also when the upstream stream breaks) and prices it by the requested, validated model, never the model string in the response. The per-model table covers input, output, cache read and cache write at the 1-hour rate. It refuses new requests with HTTP 400, not 429, which the CLI would retry. At most two requests are in flight, each reserves a worst-case input cost, and a new request is refused once spend plus in-flight reservations reaches the cap. `max_tokens` is clamped to 32,000 and the 1M-context beta is dropped, so the overrun is bounded by two requests: at worst about $2.25 each on Opus (200K input tokens priced as 1-hour cache writes plus 32K output), far less in practice. A stream that ends without its final usage is charged an upper bound from the bytes it streamed, capped at `max_tokens`. A model missing from the table is refused, so the table doubles as a model allow list.
3. **Host watchdog.** The orchestrator watches the gateway's meter lines and Claude Code's result. If either reaches the cap, if `apiKeySource` is wrong, or if the wall clock passes `--timeout`, it removes the agent container and kills the CLI process.

Default budget is $1.00 per run, maximum $20 without `--allow-large-budget`. Default model `claude-opus-5-6`, effort `medium`.

### Host-side git and apply

The host runs git on the copy before and after the run. Its `.git` is mounted read-only, and the host refuses to read it if `.git/config` changed during the run. It runs git with `--git-dir` and `--work-tree` set explicitly, `GIT_CONFIG_GLOBAL=/dev/null`, no system config, no hooks, `core.fsmonitor=false` and no attributes file, so a hostile config cannot run commands on the Mac. `.git` is checked with `lstat`, and a symlinked `.git` is treated like a pointer file and replaced.

`apply` refuses, unless `--allow-risky` is passed, a patch that adds a symlink or touches files that tools on the Mac execute or trust: `.claude/`, `.codex/`, `.cursor/`, `.vscode/`, `.idea/`, `.github/workflows/`, `.husky/`, `.githooks/`, `.envrc`, `.mcp.json`, `hk.pkl`, pre-commit and lefthook configs, `AGENTS.md` and `CLAUDE.md`.

### Streams, signals and teardown

- The proxy's and the agent's output are separate streams. Only the proxy's may produce meter, egress or budget events, so the agent cannot forge spend by printing proxy-shaped JSON. Terminal output is stripped of control sequences.
- The CLI ignores SIGPIPE and turns SIGINT, SIGTERM and SIGHUP into a cancel that runs the normal teardown, also checked between setup steps. Because runs hold an exclusive lock, any container or network still labelled `dev.getnoodle.agent-run` when a run starts belongs to a dead run and is removed first.
- After the agent exits or is killed, the host snapshots a second tree and writes `changes.patch` (`git diff --binary <base> <after>`), so partial work from a killed run still comes back. Then it removes the agent and proxy containers and the network, terminates both CLI processes and deletes the copy and its private indexes (`--keep` keeps the copy).

## Interactive sessions (2026-12-25)

`noodle agent run <folder> --interactive` gives a person Claude Code's own screen in the same sandbox: same copy, networks, egress rules, hardening, image, teardown, patch and `apply`. `--task` becomes the optional first message. The orchestrator adds `docker run -it` on the caller's terminal and leaves out `-p`, stream-json and `--max-budget-usd`, which work only in headless runs.

- **Budget.** Two layers instead of three: the gateway cap and the host watchdog on the gateway's meter lines. The default stays $1. The default time limit is 4 hours, the maximum. At either limit the session closes and the patch is still collected.
- **The key without the `apiKeySource` check.** There is no stream to read it from, and nothing depends on it: the check guards billing, not the key. The real key exists only in the proxy container's memory, and the gateway drops whatever credential the client sends and adds that key. So Claude Code cannot leak a key it never has, and a model call cannot be billed to a login.
- **No Pro or Max login.** No credential is mounted, and Claude variables are removed from docker's environment. `/login` and `/logout` are turned off, the sign-in sites are not on the allow list, and a session refuses to start when `claude.ai`, `claude.com` or a name under them was added to it.
- **First-run questions.** The home folder is new each time, and Claude Code 2.1.353 opens a setup that needs `api.anthropic.com` and exits without it. `run-claude.sh` writes the answers (setup done, placeholder key accepted, `/work` trusted, permission bypass accepted) before starting it.
- **Terminal.** Foundation's `Process` puts a child in a new process group, where reading the terminal stops it, so docker is started with `posix_spawn` in the caller's group and inherits only the terminal. Ctrl-C belongs to Claude Code. SIGTERM and SIGHUP cancel the run as before. The host saves the terminal modes and restores them after a kill. Docker's detach keys move from Ctrl-P Ctrl-Q, which would swallow Ctrl-P. Typing them ends the session as cancelled, although docker exits 0: the host asks whether the container still runs.
- **Ctrl-Z.** Claude Code 2.1.353 stops itself with it, and a `keybindings.json` that unbinds the key changes nothing. As process 1 it could not be stopped and the screen stayed stuck. `run-claude.sh` runs it as a job of a small shell that brings it back at once.
- **After a crash.** The host's time limit dies with `noodle`, so `timeout` in the container ends the session 30 seconds after that limit. The next run removes the containers and network a killed run left. That run's folder copy stays until `noodle agent rm`, and its patch is not collected.
- **Proxy events** go to `events.ndjson`, not to the screen. Spend, changed files and blocked sites are printed after the session. The conversation is not recorded.
- **Cost of this mode:** the container's output reaches the terminal unfiltered, as with any `docker run -it`. Hostile code in the sandbox can send it control sequences, such as setting the title or, where the terminal allows it, the clipboard. A task run strips these.

## Consequences

- Isolation rests on three engine features (`--internal`, container limits, the per-container egress policy), each covered by `tests/e2e/agent.sh`, and on a roughly 400-line proxy of our own, reviewed in [verification/agent-proxy-review.md](../verification/agent-proxy-review.md).
- `api.anthropic.com` is the only model endpoint. Bedrock or Vertex would need gateway routes. A model on this Mac is the one exception (see "Local models").
- The agent can read everything in the copied folder and send it to Anthropic, which is inherent to a hosted model. Read-only registries can still leak a little through what is fetched (download counts), and any `--allow-host` name is a way out. `--no-registries` closes the registries.
- `.git` is read-only, so the agent cannot commit or rewrite history. Its work comes back as one patch.
- Prices in the gateway table go stale. A model missing from it is refused, not metered at zero.
- The slice is CLI-first, and the app could reuse the agent code later by extracting it from the CLI target again.
- Pinned addresses are resolved once per run. A host whose addresses change during a long run fails closed until the next run.
- Acceptance: `tests/e2e/agent.sh` and, for interactive sessions, `tests/e2e/agent-in-a-terminal.sh` run the real CLI, engine, guest and proxy with a scripted fake `claude` and a fake model API, and checks the live folder, read-only `.git`, the key, egress from both containers, the budget stop, `diff` and `apply`. Unit tests cover config limits, plan mounts and networks, key handling, workspace copy and patch, stream-json parsing, orchestrator teardown, and budget, timeout and key-source kills against a fake docker. Tests under `tools/agent-sandbox` cover the allow list, key replacement, metering and budget refusal. A manual run against the real API must stay under its budget, show the gateway denying a blocked host, and produce a patch that applies cleanly.

## Alternatives considered

1. **`claude -p` in the container.** Chosen for v1. It needs no code in the image beyond a 10-line entry script.
2. **The Claude Agent SDK library in the container.** A later alternative. It wraps the same binary and earns its place when Noodle needs per-tool approval answered from the Mac app, custom MCP tools served by Noodle, or mid-run steering. Not needed for A and B.
3. **An agent loop on the host with tools forwarded into a container.** Rejected: it means re-implementing every built-in tool, and any tool we forget runs on the Mac, so the failure mode is a silent escape.
4. **A host-side proxy.** Rejected: an `--internal` network has no route to the Mac.
5. **DNS filtering.** Rejected: bypassable with literal IPs.
6. **nftables rules in the guest, instead of the proxy.** Taken as a second layer, not a replacement: the guest filters addresses and ports, the proxy filters names and TLS server names and meters model calls.

## Local models

`noodle agent run --local MODEL` and the Tasks page run the same Claude Code on a model of this Mac (2026-12-25). It came before Codex because it needs no key, costs nothing and sends no code to a model provider. The registries and any allowed site are still ways out, as in every run.

- The proxy forwards to Noodle's Docker Model Runner facade, not to the model server: the facade runs models and nothing else. Its address holds a 64-digit secret, given to the proxy over stdin like an API key. `host.docker.internal` is the only pinned address, on that port only.
- The gateway puts the local model's name in every request, caps a reply at 8,192 tokens and counts no cost. Claude Code is told the window the model was loaded with, and a model with less than 16,384 tokens is refused before anything starts. The default time limit is one hour.
- Claude Code gets six tools (Bash, Read, Edit, Write, Glob, Grep) and a short system prompt. Its first request is then 4,006 tokens, of the 32,768 most local models hold on a 16 GB Mac.

Checked on a 16 GB M4 with Qwen 3.5 4B, one run each, a small Node project, with tests the model never saw:

| Task | Time | Turns | Hidden tests |
| --- | --- | --- | --- |
| Fix two bugs | 62 s | 5 | pass |
| Add a function with tests | 217 s | 15 | fail: `{ other: 0 }` for an empty list instead of `{}` |
| Split a file, add a command and its test | 102 s | 13 | pass; left its test's temporary file in the patch |

A fourth task, reading eight files of about 5,000 tokens each, failed after 23 seconds: the model opened them all in one step, and Claude Code cannot shorten a single step. Since then the model is told to take one step at a time, one file read is capped at a quarter of the window, command output is capped too, and the run says that the task was too large. That change has not been tried on a real model.

So the app offers it for small, clear tasks and says so. From the proxy container only the model route opened; the model server, SSH and another web server on the Mac did not. From the agent container none of the four opened.

## Other agents

Codex runs with OpenAI's models since 2026-12-26 ([ADR 0045](0045-codex-in-tasks.md)). Another CLI needs the same: its own gateway route, a price table, body rules for its server-side tools and a stream parser. The image base, egress policy, workspace and review flow are reused unchanged.
