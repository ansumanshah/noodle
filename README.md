# Noodle

Docker-compatible containers and local AI models on Apple silicon, in one small native Mac app.

**Beta.** This is the first public release. It has run on one Mac so far, so expect rough edges and please report them.

<img alt="The Noodle window listing Compose projects and containers" src="website/public/media/containers-dark.webp">

Noodle serves the Docker Engine API from a Swift daemon, runs containers in one Linux VM through Virtualization.framework, and runs local models through an OpenAI-compatible endpoint. Your `docker` commands keep working. The app sleeps when nothing is running.

No telemetry and no account. Noodle sends no usage data and no crash reports. It talks to the services you use (image registries, Hugging Face, GitHub) and checks getnoodle.dev for a signed update.

## Install

```sh
brew install --cask ansumanshah/tap/noodle
```

Homebrew 7 asks you to trust a third-party tap first. If it refuses, run `brew trust ansumanshah/tap` and repeat the install.

Or download `Noodle-26.12.1.dmg` from [GitHub Releases](https://github.com/ansumanshah/noodle/releases), open it and drag Noodle to Applications.

## Quickstart

```sh
noodle setup
docker run --rm alpine echo hello
noodle model run qwen3.5-4b
```

`noodle setup` links the `docker` and `kubectl` CLIs (downloading them if missing), adds the `noodle` Docker context and starts the engine. Setup makes Noodle your Docker context when no other engine is running; otherwise run `noodle setup --use` once. `noodle setup --no-use` never switches it, and `noodle setup --tools` prefetches the plugins that otherwise download on first use. The first `noodle model run qwen3.5-4b` downloads Qwen 3.5 4B (3.06 GB, 4-bit MLX) and chats in the terminal.

## Skills for coding agents

Five skills teach Claude Code, Codex and other agents to drive Noodle. One of them, `optimize-dockerfile`, makes any Dockerfile build faster and its image smaller on any engine, with before and after numbers. In Claude Code:

```text
/plugin install noodle --marketplace ansumanshah/noodle
```

Other tools: copy the folders in [`.claude-plugin/skills`](.claude-plugin/skills). See [Scripts and AI tools](https://getnoodle.dev/docs/agents/#skills).

## Why Noodle

- **Fast starts.** `docker run --rm alpine true` through the CLI takes a median of 14.7 ms, and the same run through the Docker API takes 2.0 ms on bridge and 1.9 ms with `--network none`. The engine cold-starts in 0.34 s and a run after the VM slept takes 137 ms. Measured on a Mac mini M4 with 4 vCPUs and 2 GiB, 30 runs after warm-ups.
- **Small when idle.** The daemon's physical footprint is 6.6 to 7.1 MB after the benchmark's lifecycle, API and resource runs, and it causes 0 idle wakeups per second. The VM sleeps when nothing runs.
- **Quick edit loop.** A one-line rebuild takes 203 ms and swapping a running Compose service takes 342 ms, with the image export sending only the new layer.
- **One engine for containers and models.** Compose `models:` and `docker model` work on the same socket.
- **Models stay on the Mac.** Inference runs on the chip. Chats go nowhere, and the endpoint listens on `127.0.0.1` with a required key.
- **Plain Docker.** There is no new command to learn. `compose`, `buildx`, `build` and Kubernetes go through the `docker` CLI.

Where another engine was faster in the comparison: reads and small-file creates on bind mounts (Apple's virtiofs server costs four host round trips per create), and `docker run --network none` through the CLI at 14 ms. On local models, Qwen3 0.6B decoded about 1.3x slower than the fastest other local runtime we tested on a Mac mini M4, and used more memory. These runs shared the Mac with other apps and background work, so small gaps are noise.

### Against other engines, on the same Mac

<img alt="Noodle, Docker Desktop, OrbStack and Kiri measured on one Mac mini M4" src="website/public/media/compare.webp">

Every engine ran the same suite through the same `docker` CLI, one at a time, with 4 vCPUs and 2 GiB. Medians:

| | Noodle | Docker Desktop | OrbStack | Kiri |
|---|---:|---:|---:|---:|
| `docker run --rm alpine true` | **14.7 ms** | 124.1 ms | 169.5 ms | 51.8 ms |
| Container start through the Docker API | **2.0 ms** | 100.5 ms | 151.1 ms | 45.2 ms |
| Containers started per second | **153** | 18.5 | 12.1 | 27.2 |
| `docker build` without cache | **196 ms** | 404 ms | 679 ms | 509 ms |
| Wakeups per second while idle | **0** | 14.4 | 15.6 | 15.9 |
| `docker run --network none` | 14.0 ms | 89.0 ms | 118.2 ms | **13.0 ms** |
| Cached bind-mount reads | 7.6 GB/s | 4.6 GB/s | **31.9 GB/s** | 4.5 GB/s |

The [benchmarks page](https://getnoodle.dev/docs/benchmarks/#engines) has every row, Colima and Podman, and the rule for calling a win.

## What's inside

- **Noodle Containers** is the Docker-compatible runtime: containers, images, volumes, IPv6 networks, Compose, builds, amd64 images through Rosetta, `*.localhost` names with local HTTPS, single-node Kubernetes and Linux machines.
- **Noodle Models** runs GGUF and MLX models through one pinned [mlx-serve](https://github.com/ddalcu/mlx-serve) process. It has a chat page that takes images, video and audio, a Create tab for images, speech and video, a Control-Option-Space shortcut and Shortcuts actions, an OpenAI-compatible endpoint with embeddings and speech (`noodle model endpoint` prints the URL and key), optional access from other devices on your network (`noodle model network on`), a model folder you can move to an external drive, a keep-loaded setting and `docker model`. See the [local model guide](docs/architecture/models.md).
- **Noodle Runners** runs GitHub Actions self-hosted runners on your Mac, single-use, in Linux containers or (opt-in, trusted repos only) directly on macOS.

### Local names, no ports

Containers with a web port answer at `http://<name>.localhost` and `https://<name>.noodle.local`, Compose services too. A dev server already running on your Mac gets a name with one command:

```sh
noodle names add api.myapp 3000    # https://api.myapp.localhost
noodle names remove api.myapp
```

WebSockets and hot reload pass through, and names survive a restart. Run `noodle names trust` once so browsers accept HTTPS. No root, no `/etc/hosts` edit, and the listener accepts only connections from this Mac. If another app holds ports 80 or 443, Noodle uses 10080 and 10443 and says so. See the [networking docs](https://getnoodle.dev/docs/containers/networking/).

## What Noodle touches on your Mac

Noodle needs no root and edits no system files: no `/etc/resolver`, no hosts file. The app does not start the daemon on launch.

- **`~/.noodle`** holds VM disks, image blobs, logs, the Docker socket (`run/docker.sock`, mode 0600) and downloaded tools. `NOODLE_HOME` moves it.
- **LaunchAgent `~/Library/LaunchAgents/dev.getnoodle.noodled.plist`**, written by setup, lets `noodle start` run the daemon. `RunAtLoad` is off, so nothing starts at login.
- **Docker context `noodle`**, selected by setup when no other engine is running (the current context is `default` and nothing answers on `/var/run/docker.sock`). Otherwise your context stays; `--use` forces the switch and `--no-use` never does. `noodle uninstall` restores `default`.
- **Files in your home:** `~/.local/bin/noodle`, a `docker` link there if none exists, Compose and Buildx links in `~/.docker/cli-plugins`, and a PATH block in your shell profile only with `noodle setup --path`.
- **Downloads** go to `~/.noodle/tools` and must match a pinned SHA-256. Setup fetches a missing Docker CLI and kubectl. Compose, Buildx, BuildKit and the model runner download on first use.
- **Local names:** containers with a web port get `*.localhost` names on loopback port 80, or another port if 80 is taken. `NOODLE_LOCAL_NAMES=0` turns them off.
- **Keychain:** nothing by default. `noodle names trust` adds a local HTTPS authority and macOS asks for your password. `noodle names untrust` removes it.
- **Folders:** single-file bind mounts need `noodle share add FOLDER`.
- **Network:** containers reach the internet through the VM's NAT. Published ports bind `0.0.0.0` unless you give a host IP. See [security](docs/security.md).

### Uninstall

| Command | Removes | Stays |
| --- | --- | --- |
| `noodle uninstall` | LaunchAgent, Docker context, setup links, PATH block, the `noodle` copy in `~/.local/bin`, the socket | `~/.noodle` |
| `noodle uninstall --delete-data --yes` | All of the above and everything in `~/.noodle` | Files outside it, keychain trust |
| `noodle tools remove` | Downloaded Docker tools and the plugin links Noodle owns | Container data |

The app has the same under **Noodle > Uninstall Noodle…**. Run `noodle names untrust` first if you ran `noodle names trust`, and stop Linux machines before deleting data. Moving `Noodle.app` to the Trash alone leaves the LaunchAgent and `~/.noodle` in place; `~/.local/bin/noodle uninstall` still works afterward.

## Requirements

An Apple silicon Mac on macOS 26 or later. Intel Macs, Linux and Windows hosts are not supported.

## Status and limits

Noodle is v26.12.1, an early release.

- The device policy of the privileged-container VM has had no independent security review. Do not use it as a sandbox for untrusted code.
- The last full Docker CLI run on macOS 27.2 had 599 cases: 591 passed, 3 failed and 5 were skipped. The 3 failures have since been fixed and pass when run alone; the full run was not repeated. The skips are opt-in checks (a real public tunnel, Podman import, model downloads). macOS 26, the stated minimum, has not been run yet.
- Builds are not reproducible. Source availability does not verify the DMG you download.
- Recovery after power loss is untested. Killing the daemon during a native build corrupted a disposable disk once.
- `docker model` and Compose `models:` are implemented, and their end-to-end cases are still pending.

Open work is tracked in [GitHub issues](https://github.com/ansumanshah/noodle/issues).

## Components

Each part has its own README with what it does, how to use it, its numbers and its tests.

| Component | What it is |
|---|---|
| [guest agent](guest/agent/README.md) | PID 1 in Zig: a 361 KB static Linux binary that runs containers without containerd or runc |
| [NoodleImages](Sources/NoodleImages/README.md) | OCI registry client and content-addressed blob store in plain Swift |
| [NoodleVM](Sources/NoodleVM/README.md) | One Linux VM on Virtualization.framework, with vsock and idle sleep |
| [NoodleAPI](Sources/NoodleAPI/README.md) | The Docker Engine API on SwiftNIO over a unix socket |
| [NoodleEngine](Sources/NoodleEngine/README.md) | Docker semantics: containers, images, networks, volumes, builds |
| [NoodleCore](Sources/NoodleCore/README.md) | The host and guest wire contract and shared models |
| [noodle-machine](Sources/noodle-machine/README.md) | One process per Linux machine VM, outside the daemon |

## Build from source

Install Xcode with Swift 6.2 or later, `mise` and `just`, then `mise trust && mise install`.

```sh
just build     # noodled, noodle, noodle-machine (release)
just kernel    # guest kernel, about 10 minutes the first time
just tools     # pinned docker, compose and buildx
just run       # daemon in the foreground, home in build/dev-home
just app       # ad-hoc signed build/Noodle.app
```

`just kernel` needs Apple's `container` CLI with its service running. Set `NOODLE_KERNEL` to reuse an arm64 Linux kernel you already have. In a second terminal after `just run`:

```sh
build/tools/docker --host "unix://$PWD/build/dev-home/run/docker.sock" run --rm alpine:3.22 echo hello
```

Checks: `just test-unit` (Swift, Zig, ShellCheck, no VM), `just test-app`, `just e2e` (real Docker CLI against an isolated daemon, needs an Apple silicon host). The website is a Next.js and Fumadocs site in [website/](website/README.md).

## Contributing

Read [CONTRIBUTING.md](CONTRIBUTING.md). Report vulnerabilities through [SECURITY.md](SECURITY.md), not public issues. Changes to the release history are in [CHANGELOG.md](CHANGELOG.md).

## License

Apache-2.0. See [LICENSE](LICENSE). Third-party components keep their own licences; see [NOTICE](NOTICE).
