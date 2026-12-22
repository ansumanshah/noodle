<p align="center">
  <img src="website/public/brand/icon/noodle-app-icon-256.png" width="128" height="128" alt="Noodle app icon">
</p>

<h1 align="center">Noodle</h1>

<h3 align="center">Your <code>docker</code> commands and your local models, on a 7 MB engine</h3>

<p align="center">
Docker-compatible containers, local AI models and GitHub Actions runners on Apple silicon, in one small native Mac app. It idles at about 7 MB with zero wakeups, works with the <code>docker</code> CLI, Compose and buildx you already use, and needs no account. No telemetry.
</p>

<p align="center">
  <a href="https://github.com/ansumanshah/noodle/actions/workflows/ci.yml"><img alt="CI" src="https://img.shields.io/github/actions/workflow/status/ansumanshah/noodle/ci.yml?branch=main&label=CI&style=flat-square"></a>
  <a href="https://github.com/ansumanshah/noodle/releases"><img alt="Release" src="https://img.shields.io/github/v/release/ansumanshah/noodle?include_prereleases&label=release&style=flat-square"></a>
  <a href="LICENSE"><img alt="License: Apache 2.0" src="https://img.shields.io/badge/license-Apache%202.0-blue?style=flat-square"></a>
  <img alt="macOS 26 or later on Apple silicon" src="https://img.shields.io/badge/macOS%2026%2B-Apple%20silicon-111111?style=flat-square&logo=apple">
  <a href="https://getnoodle.dev/docs/benchmarks/"><img alt="Benchmarks" src="https://img.shields.io/badge/benchmarks-same%20Mac%2C%20raw%20data-8a4fff?style=flat-square"></a>
</p>

<p align="center">
  <a href="https://getnoodle.dev">Website</a> · <a href="https://getnoodle.dev/docs/benchmarks/">Benchmarks</a> · <a href="https://github.com/ansumanshah/noodle/releases">Releases</a> · <a href="README.zh-CN.md">简体中文</a>
</p>

<img alt="The Noodle window listing Compose projects and containers" src="website/public/media/containers-dark.webp">

```sh
brew install --cask ansumanshah/tap/noodle
noodle setup
docker run --rm alpine echo hello
noodle model run qwen3.5-4b
```

Apple silicon, macOS 26 or later (beta). Or download `Noodle-26.12.10.dmg` from [GitHub Releases](https://github.com/ansumanshah/noodle/releases). Homebrew 7 asks you to trust a third-party tap first (`brew trust ansumanshah/tap`).

## Against other engines, on the same Mac

<img alt="Noodle, Docker Desktop, OrbStack and Kiri measured on one Mac mini M4" src="website/public/media/compare.webp">

Every engine ran the same suite through the same `docker` CLI, one at a time, on a Mac mini M4 with 4 vCPUs and 2 GiB. Medians:

| | Noodle | Docker Desktop | OrbStack | Kiri |
|---|---:|---:|---:|---:|
| `docker run --rm alpine true` | **14.7 ms** | 124.1 ms | 169.5 ms | 51.8 ms |
| Container start through the Docker API | **2.0 ms** | 100.5 ms | 151.1 ms | 45.2 ms |
| Containers started per second | **153** | 18.5 | 12.1 | 27.2 |
| `docker build` without cache | **196 ms** | 404 ms | 679 ms | 509 ms |
| Wakeups per second while idle | **0** | 14.4 | 15.6 | 15.9 |
| `docker run --network none` | 14.0 ms | 89.0 ms | 118.2 ms | **13.0 ms** |
| Cached bind-mount reads | 7.6 GB/s | 4.6 GB/s | **31.9 GB/s** | 4.5 GB/s |

Where another engine is faster: reads and small-file creates on bind mounts (Apple's virtiofs costs four host round trips per create), `docker run --network none` through the CLI, and small-model GGUF decode (Ollama decodes Qwen3 0.6B ~1.3x faster). Every row, including Colima and Podman, is on the [benchmarks page](https://getnoodle.dev/docs/benchmarks/#engines).

## What's inside

- **Noodle Containers:** SwiftNIO Docker Engine API over a unix socket, one Linux VM via Virtualization.framework, and a 361 KB static Zig PID 1 inside the guest (no containerd or runc). `docker`, Compose, Buildx, amd64 via Rosetta, `*.localhost` names with local HTTPS, single-node Kubernetes, and Linux machines. The VM sleeps when idle (~7 MB daemon footprint, 0 wakeups).
- **Noodle Models:** GGUF and MLX models served through one pinned [mlx-serve](https://github.com/ddalcu/mlx-serve) process on an OpenAI and Anthropic compatible endpoint (`noodle model endpoint`). Native chat with image, video and audio input, a Create tab for images, speech and clips, a Control-Option-Space question box over any app, external drive storage, and `docker model`. See [docs/architecture/models.md](docs/architecture/models.md).
- **Noodle Agent** (command line): runs headless Claude Code on a copy of a folder in a throwaway container, with egress limited to the model gateway and read-only package registries (enforced in the Linux VM) and a hard spend cap. `noodle agent run FOLDER --task "..."`, then `noodle agent diff ID` before `apply`.
- **Noodle Runners:** Ephemeral GitHub Actions self-hosted runners on your Mac, in Linux containers or (opt-in, trusted repos only) directly on macOS.
- **Dev containers and stacks:** `noodle dev up` starts a repository's `devcontainer.json`, `noodle stacks` runs one Compose stack per git worktree without name or port clashes, and the app's Compose view draws the service graph. Testcontainers suites for Java and Python run against it.
- **macOS machines:** snapshots, undo of the last run, suspend and duplicate in the app. Agents can read and drive a desktop inside a machine over MCP (`noodle mcp --machines` for input), and macOS runner jobs can run in a throwaway VM (experimental).

### Local names, no ports

Web containers and Compose services answer at `http://<name>.localhost` and `https://<name>.noodle.local`. Give a local Mac dev server a name too:

```sh
noodle names add api.myapp 3000    # https://api.myapp.localhost
noodle names remove api.myapp
```

No root, no `/etc/hosts` edit, and the listener accepts connections only from this Mac. Run `noodle names trust` once so browsers accept local HTTPS. See the [networking docs](https://getnoodle.dev/docs/containers/networking/).

### Skills for coding agents

Five skills teach Claude Code, Codex and other agents to drive Noodle, including `optimize-dockerfile` (works on any Docker engine):

```text
/plugin install noodle --marketplace ansumanshah/noodle
```

Other tools: copy [`.claude-plugin/skills`](.claude-plugin/skills). See [Scripts and AI tools](https://getnoodle.dev/docs/agents/#skills).

<details>
<summary><strong>What Noodle touches on your Mac &amp; how to uninstall</strong></summary>

Noodle needs no root and edits no system files (no `/etc/resolver`, no `/etc/hosts`). The app does not start the daemon on launch.

- **`~/.noodle`**: VM disks, image blobs, logs, the Docker socket (`run/docker.sock`, mode `0600`) and downloaded tools (`NOODLE_HOME` moves it).
- **LaunchAgent `~/Library/LaunchAgents/dev.getnoodle.noodled.plist`**: written by `noodle setup`, `RunAtLoad` is off.
- **Docker context `noodle`**: selected by `noodle setup` only when no other engine is running (`--use` forces the switch, `--no-use` never does).
- **Home links**: `~/.local/bin/noodle`, a `docker` link if none exists, Compose and Buildx links in `~/.docker/cli-plugins`, and a PATH block only with `noodle setup --path`.
- **Downloads**: fetched on first use into `~/.noodle/tools`, verified against pinned SHA-256 hashes. To prefetch them, for example before going offline, run `noodle setup --tools`.
- **Keychain**: untouched unless you run `noodle names trust` (`noodle names untrust` removes it).

| Command | Removes | Stays |
| --- | --- | --- |
| `noodle uninstall` | LaunchAgent, Docker context, setup links, PATH block, `~/.local/bin/noodle`, socket | `~/.noodle` |
| `noodle uninstall --delete-data --yes` | Everything above and `~/.noodle` | Files outside it, keychain trust |
| `noodle tools remove` | Downloaded Docker tools and plugin links | Container data |

</details>

## Status and limits (v26.12.10 beta)

- Verified on a Mac mini M4 running macOS 27.2 against 599 Docker CLI end-to-end cases. macOS 26 (the stated minimum) has not been tested yet.
- The privileged-container VM device policy has had no independent security review. Do not use Noodle as a sandbox for untrusted code.
- Builds are not reproducible, recovery after power loss is untested, and `docker model` / Compose `models:` end-to-end cases are still pending.
- Open work is tracked in [GitHub issues](https://github.com/ansumanshah/noodle/issues).

## Components

Each part has its own README with what it does, how to use it, its numbers and its tests.

| Component | What it is |
|---|---|
| [NoodleGuest](guest/README.md) | PID 1 in Zig: a 361 KB static Linux binary that runs containers without containerd or runc |
| [NoodleImages](Sources/NoodleImages/README.md) | OCI registry client and content-addressed blob store in plain Swift |
| [NoodleVM](Sources/NoodleVM/README.md) | One Linux VM on Virtualization.framework, with vsock and idle sleep |
| [NoodleAPI](Sources/NoodleAPI/README.md) | The Docker Engine API on SwiftNIO over a unix socket |
| [NoodleEngine](Sources/NoodleEngine/README.md) | Docker semantics: containers, images, networks, volumes, builds |
| [NoodleCore](Sources/NoodleCore/README.md) | The host and guest wire contract and shared models |
| [NoodleModels](Sources/NoodleModels/README.md) | Local model catalog rules, memory fit checks and mlx-serve launch supervision |
| [NoodleRunners](Sources/NoodleRunners/README.md) | GitHub Actions self-hosted runner store, health, policy and GitHub API client |
| [NoodleMachine](Sources/NoodleMachine/README.md) | One process per Linux machine VM, outside the daemon |

## Build from source

Install Xcode with Swift 6.2 or later, `mise` and `just`, then `mise trust && mise install`.

```sh
just build     # noodled, noodle, noodle-machine (release)
just kernel    # guest kernel, about 10 minutes the first time
just tools     # pinned docker, compose and buildx
just run       # daemon in the foreground, home in build/dev-home
just app       # ad-hoc signed build/Noodle.app
```

Checks: `just test-unit` (Swift, Zig, ShellCheck, no VM), `just test-app`, `just e2e` (real Docker CLI against an isolated daemon). The website is in [website/](website/README.md).

## Contributing & License

Read [CONTRIBUTING.md](CONTRIBUTING.md). Report vulnerabilities via [SECURITY.md](SECURITY.md). Release history is in [CHANGELOG.md](CHANGELOG.md).

Apache-2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
