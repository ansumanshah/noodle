<p align="center">
  <img src="website/public/brand/icon/noodle-app-icon-256.png" width="96" height="96" alt="Noodle app icon">
</p>

<h1 align="center">Noodle</h1>

<p align="center">
Run Docker containers, chat with local models, explore databases and host GitHub Actions jobs in one native Mac app.
</p>

<p align="center">
  <a href="https://github.com/ansumanshah/noodle/actions/workflows/ci.yml"><img alt="CI" src="https://img.shields.io/github/actions/workflow/status/ansumanshah/noodle/ci.yml?branch=main&label=CI&style=flat-square"></a>
  <a href="https://github.com/ansumanshah/noodle/releases"><img alt="Release" src="https://img.shields.io/github/v/release/ansumanshah/noodle?include_prereleases&label=release&style=flat-square"></a>
  <a href="LICENSE"><img alt="License: Apache 2.0" src="https://img.shields.io/badge/license-Apache%202.0-blue?style=flat-square"></a>
  <img alt="macOS 26 or later on Apple silicon" src="https://img.shields.io/badge/macOS%2026%2B-Apple%20silicon-111111?style=flat-square&logo=apple">
</p>

<p align="center">
  <a href="https://getnoodle.dev/docs/">Documentation</a> · <a href="docs/architecture/overview.md">Architecture</a> · <a href="https://github.com/ansumanshah/noodle/releases">Releases</a> · <a href="README.zh-CN.md">简体中文</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="website/public/media/containers-dark.webp">
  <img alt="A demo Compose project in Noodle with a running API container, its image and local port" src="website/public/media/containers-light.webp" width="100%">
</picture>

## Install

**Apple silicon · macOS 26 or later · Public beta**

[Download the disk image](https://github.com/ansumanshah/noodle/releases/latest) and drag Noodle into Applications before opening it. Choose Containers during setup. You can skip the model download.

Or install with Homebrew.

```sh
brew install --cask ansumanshah/tap/noodle
```

If Homebrew asks you to trust the tap, [review it](https://github.com/ansumanshah/homebrew-tap), run `brew trust ansumanshah/tap` if you trust it, then repeat the install.

## Run Redis

Use a new Terminal window after app setup. These commands keep your current Docker context. Noodle pulls the image on first use and prints a free port on `127.0.0.1`. If you already have a container called `noodle-demo`, use a different name throughout.

```sh
noodle setup --no-use
noodle container run redis:8-alpine --name noodle-demo --port 6379
noodle container exec noodle-demo -- redis-cli PING
```

Look for **`PONG`**. Open **Containers → noodle-demo** to see its port and logs. You can also run `docker --context noodle ps` with the standard Docker CLI.

When you're done, remove the demo container you created.

```sh
noodle container rm noodle-demo --yes
```

[Install guide](https://getnoodle.dev/docs/install/) · [Try Compose](https://getnoodle.dev/docs/containers/quickstart/) · [Compare tools](https://getnoodle.dev/compare/)

## Start services at login

By default, Noodle waits for a Docker connection after login. Run `noodle status` to check whether socket activation is configured. If it says manual, run `noodle start`.

For persistent services, `noodle startup --login` runs `noodle start` once when you sign in to macOS. Keep the data disk available at login. Use `noodle startup --no-login` to turn this off. Both commands leave the current engine and Docker socket settings alone.

On engine restart, eligible containers resume according to their restart policies. Compose checks `depends_on: condition: service_healthy` during `docker compose up`. Engine recovery can start services together. If a client gets a connection refusal, compare `docker --context noodle compose ps` with `docker --context noodle compose logs --timestamps` in the project directory. Have the client retry until the dependency is ready, with a bounded backoff.

Noodle fits a workflow where you run services and inspect their data on the same Mac. Keep a database editor for changes to rows or schemas. For an Intel Mac, [Docker Desktop](https://docs.docker.com/desktop/setup/install/mac-install/) offers an Intel build.

## What's inside

- **Containers.** Run `docker`, Compose and Buildx against a Docker-compatible engine on a local Unix socket. Containers run in a Linux VM with a Zig init process. The VM sleeps when idle. Noodle also supports amd64 images via Rosetta, Linux machines and single-node Kubernetes.
- **Models.** Run local MLX and GGUF models with an OpenAI- and Anthropic-compatible endpoint, or use chat in the app. Noodle uses mlx-serve for most models and llama.cpp for selected GGUF models. See [Local models](docs/architecture/models.md).
- **Tasks.** Run Claude Code or Codex on a copy of a folder in a disposable container. Review the resulting patch before applying it. Cloud tasks use your API key. See [Task isolation and limits](docs/architecture/overview.md#0010-disposable-coding-tasks).
- **Databases.** Browse tables and run read-only SQL without an AI service. Import connection details from DataGrip or DBeaver. Optional questions with Claude can send your question, schema details and sample values to Anthropic. [Preview what’s shared](https://getnoodle.dev/docs/models/data/#what-claude-is-told).
- **Runners.** Run single-use GitHub Actions runners in Linux containers or on macOS. Linux jobs can access the Docker socket. macOS jobs enabled for a repository run as your Mac user by default, with a disposable VM mode available experimentally. See [Runner security](https://getnoodle.dev/docs/runners/security/).
- **Development environments.** Start a repository's `devcontainer.json`, isolate Compose stacks across Git worktrees, or run a macOS machine with snapshots and suspend. Guest desktop and other MCP tools are described in the [architecture overview](docs/architecture/overview.md#0028-mcp-server).

For measured startup, build and idle behavior, see the [benchmarks](https://getnoodle.dev/docs/benchmarks/) and the [benchmark harness](bench/README.md).

### Local names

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

Noodle needs no root and edits no system files (no `/etc/resolver`, no `/etc/hosts`). Opening the app alone leaves the engine stopped. Container setup starts it.

- **`~/.noodle`**: VM disks, image blobs, logs, the Docker socket (`run/docker.sock`, mode `0600`) and downloaded tools (`NOODLE_HOME` moves it).
- **LaunchAgents** live in `~/Library/LaunchAgents`. Setup writes `dev.getnoodle.noodled.plist` for the engine. Only `noodle startup --login` adds `dev.getnoodle.noodled.login.plist`.
- **Docker context `noodle`**: selected by `noodle setup` only when no other engine is running (`--use` forces the switch, `--no-use` never does).
- **Home links**: `~/.local/bin/noodle`, a `docker` link if none exists, `kubectl` if missing, and plugin links in `~/.docker/cli-plugins`. Only `noodle setup --path` adds a PATH block.
- **Downloads**: fetched on first use into `~/.noodle/tools`, verified against pinned SHA-256 hashes. To prefetch them, for example before going offline, run `noodle setup --tools`.
- **HTTPS trust**: `noodle names trust` can add the local certificate to your Keychain. `noodle names untrust` removes it.

| Command | Removes | Stays |
| --- | --- | --- |
| `noodle uninstall` | LaunchAgent, Docker context, setup links, PATH block, `~/.local/bin/noodle`, socket | `~/.noodle` |
| `noodle uninstall --delete-data --yes` | Everything above and `~/.noodle` | Files outside it, keychain trust |
| `noodle tools remove` | Downloaded Docker tools and plugin links | Container data |

</details>

## Beta status

- The recorded v26.12.11 test run used a Mac mini M4 running macOS 27.2. It covered 599 Docker CLI end-to-end cases. That run did not cover macOS 26.
- The privileged-container VM device policy has had no independent security review. Do not use Noodle as a sandbox for untrusted code.
- Builds are not reproducible, and recovery after power loss is untested. End-to-end tests that download and run models are opt-in.
- Open work is tracked in [GitHub issues](https://github.com/ansumanshah/noodle/issues).

## Components

See the [architecture overview](docs/architecture/overview.md) for how these components fit together.

| Component | What it is |
|---|---|
| [NoodleGuest](guest/README.md) | Static Zig init process that runs containers inside the Linux guest |
| [NoodleImages](Sources/NoodleImages/README.md) | OCI registry client and content-addressed blob store in plain Swift |
| [NoodleVM](Sources/NoodleVM/README.md) | One Linux VM on Virtualization.framework, with vsock and idle sleep |
| [NoodleAPI](Sources/NoodleAPI/README.md) | The Docker Engine API on SwiftNIO over a unix socket |
| [NoodleEngine](Sources/NoodleEngine/README.md) | Docker semantics: containers, images, networks, volumes, builds |
| [NoodleCore](Sources/NoodleCore/README.md) | The host and guest wire contract and shared models |
| [NoodleModels](Sources/NoodleModels/README.md) | Local model catalog, memory fit checks and runtime supervision |
| [NoodleRunners](Sources/NoodleRunners/README.md) | GitHub Actions self-hosted runner store, health, policy and GitHub API client |
| [NoodleMachine](Sources/NoodleMachine/README.md) | One process per Linux machine VM, outside the daemon |

## Build from source

Install Xcode with Swift 6.2 or later, Python 3.11+, `mise` and `just`. Activate `mise` in your shell.
After reviewing the checkout, run `just setup` once to install the development tools and enable Git checks.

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
