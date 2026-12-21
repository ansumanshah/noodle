# Changelog

All notable changes are listed here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versions are date-based: year, month, then the release number in that month.

## [Unreleased]

### Fixed

- The Linux VM could stay awake with nothing running. When a container or build ended on a busy Mac, an older "busy" report could arrive after the newer "idle" one and stick.
- macOS runner jobs now keep SwiftPM and Xcode caches in the job's scratch home. They used the real home before, so a job could hang when a cache there sat on an external drive.

## [26.12.9]

### Added

- **Chat on Your Phone…** in Settings > Models shows a code that opens a chat page on your phone, answered by the model on this Mac over HTTPS. **Use Tailscale** makes it work away from home with no certificate to install.
- With network access on, other devices can also reach the model server over HTTPS, on the model port plus one (11346 by default). It uses its own certificate authority, limited to this Mac's name and private addresses, which you trust by hand on the other device.
- Muse Glimmer 1.5 30B in the model library, as an 8.9 GB 2-bit file that runs on a 16 GB Mac at about 8 tokens a second. Text only, and it thinks for a minute or two before each answer.
- `noodle model status` shows the last lines of a model server crash.
- **Open in Finder** mounts the Finder view first when it is not mounted.

### Changed

- Model engines updated: mlx-serve 26.12.6 and llama.cpp b13494.

### Fixed

- `mongo:8` starts under Testcontainers for Java: an `exec` or `attach` without an `Upgrade` header no longer announces chunked encoding.
- A file replaced or deleted on the Mac inside a shared folder is current for the next `docker run`, read-only folders included. It could be missing or stale for 1 to 2 seconds.
- Deleting shared folders no longer restarts the Linux VM. After about 17 deleted folders, the next few container starts crashed it and stopped every running container.
- A container no longer fails with `open bind source ... errno 2` when it is the first to use a folder after several hundred others were shared.
- Removing a container frees its log's disk space at once. An exec session open in another container could hold the space until it ended.
- `docker logs -f` no longer skips a whole file of output when a size-limited log rotates at the wrong moment.
- `noodle kubernetes shared-folders on` and `off` wait for the VM to restart instead of reporting that the engine cannot be reached.
- On macOS 27.3 a failed tool or runner download says so instead of reporting a checksum mismatch.
- Runner job folders with read-only Go modules are deleted instead of filling the disk.
- Opening a terminal tab no longer freezes the window while the app looks for docker.
- The sidebar starts right under the window buttons; the empty band and the line above its first row are gone.

## [26.12.8]

### Added

- `noodle agent` runs Claude Code in a sandbox on a copy of a folder, with egress limited in the guest, and you review the patch before `apply`.
- `noodle dev up` starts a repository's `devcontainer.json` with the official devcontainers CLI.
- Testcontainers suites for Java and Python run in the end-to-end tests; an empty `Cmd` or `Entrypoint` keeps the image's command.
- The app's Compose view shows a service graph with per-service logs.
- `noodle stacks`, `stacks isolate [--remap-ports]` and `stacks down [--volumes]`: one Compose stack per git worktree.
- macOS machines take snapshots, undo the last run, suspend and duplicate (app only).
- `noodle mcp` offers `machine_tree` and `machine_screenshot` inside machines; `noodle mcp --machines` adds click, type, key and scroll.
- `noodle runners macos-vm` runs macOS jobs in a throwaway VM (`noodle-runner-vm`, experimental).
- Containers and models share one memory budget (`noodle memory budget`).
- The Models page shows staged load progress, a reasoning block and mlx-serve's memory refusal reason.
- `noodle link --password` and `--password-stdin` put a login page in front of a public link.
- SOCKS5 proxy for pulls, pushes, builds and downloads, from the macOS setting or `ALL_PROXY`.
- `docker ps` filters `publish`, `expose`, `before`, `since` and `is-task`; `--mount` `volume-subpath`; `docker update` takes `-1` for unlimited.

### Changed

- Each image layer is stored once, on the VM disk.
- Repeat builds skip registry lookups for bases already on the Mac, and the builder stays up five minutes after a build.
- New volume disks use 72 MB instead of 1,149 MB.
- Compose and Testcontainers create requests with an empty `Cmd` keep the image's command.
- Testcontainers for Java starts: its privileged Ryuk reaper runs as an ordinary container, so it can reach the Docker socket.

### Fixed

- A failed `exec` names its errno.
- An idle mlx-serve whose memory stays resident after an unload is restarted once.
- Linux runner jobs no longer drop HTTPS requests during bursts of DNS lookups.
- The app's background sync no longer crashes when its environment goes away.

## [26.12.7]

### Fixed

- Linux machines start when a boot step stalls in `sysinit.target`.
- The footer's status items show a count with a text label.
- A mistyped `noodle` command prints one line naming the likely command instead of the whole help.
- `noodled` frees memory after `docker build`. Every base-image layer BuildKit read through the daemon stayed in memory, about 60 MB for `node:22-alpine`.
- Runners pick up a re-run's queued jobs. GitHub's queued-runs filter leaves out a re-run attempt, so the helper never saw its jobs and started no runner.
- The app's status bar reads free disk space with `statfs` too, so it no longer waits on the purgeable-space query on the main thread.
- Runners, model starts and uploads read free disk space with `statfs`. The macOS purgeable-space query they used could hang while disk images or simulators were busy, which left queued CI jobs with no runner.

## [26.12.6]

### Fixed

- The chat box's model name is a menu when two or more chat models are installed; the toolbar picker was hidden in narrow windows, including the default size.
- The assistant menu marks the current assistant and profile with a checkmark.
- Library speed for Qwen 4 uses its measured speed (about 25 words a second on an M4, not 65).
- Library rows that stream from disk say so; a model too big for the Mac shows one memory figure, and the reason wraps instead of being cut off.
- The Library's pin switch is now "Never unload", so it no longer reads like the keep-alive setting.
- Settings > Models explains keep-alive and requests at once under each control.
- Connections lines up the Cursor row with the others; the toolbar no longer draws an empty chip; chats in the sidebar line up with Create and Library.
- Tool cards keep their lines tight with a gap above the panel; the composer no longer repeats the model name under the picker.
- The menu bar names the running model the way the rest of the app does, and its Ask field always shows a placeholder.
- The assistant menu has a VoiceOver label.
- Chat images left by a cancelled turn are removed at the next launch.

## [26.12.5]

### Added

- Chat tools pass images they read (folder files, image links) to models that take images, with a thumbnail in the transcript.
- `noodle mcp` `read_file` returns images as MCP image content, up to 5 MB.

### Fixed

- `noodle mcp` tools time out (20 s web, 10 s search, 5 s reads) instead of hanging the agent.

## [26.12.4]

### Added

- Qwen 4 35B-A3B in the catalog at three sizes: 1-bit from 16 GB, 2-bit from 24 GB, 4-bit from 48 GB, served by llama.cpp with Qwen's sampling defaults. Qwen 4 gets a 32K context on 16 GB and 128K from 48 GB; other llama.cpp models get 32K from 24 GB.
- Gemma 4 12B and 26B-A4B in the catalog.
- Inkling 2 Mini 2-bit GGUF in the catalog for 16 GB Macs, served by llama.cpp.
- Model chat can read web pages and folders, write files after you approve, and undo the write. It also reads attached PDFs and text files and searches past chats.
- `noodle mcp`: an MCP server over stdio with read-only web page, folder list, file read and folder search tools, limited to folders added with `noodle mcp folders add`. `noodle mcp install --client claude-code|codex|cursor` adds it to the agent's config with a backup, and `--remove` takes it out.
- Model profiles: named sampling, thinking and system prompt settings for a model, from `noodle model profile`, picked in the chat's assistant menu.
- `noodle model pin` keeps a model loaded. On mlx-serve, an idle model unloads when swap grows by 512 MB since it loaded or pressure turns critical; a pinned one only at critical.
- `noodle model parallel N` sets how many requests a model serves at once (`-np` with a shared cache on llama.cpp, `--max-concurrent` on mlx-serve).
- Pin, rename and export chats to Markdown.
- The Library sorts models by fit for this Mac, shows expected speed, and says why a model is too big before the download.
- Menu bar panel with the local model, Start or Stop, memory used and an Ask field.
- Connect Continue from the Models page, with backup and undo.
- Disk space comes back to your Mac. After you remove images, containers or volumes, the Linux disk file (`~/.noodle/data.img`) shrinks by itself about 2 seconds later. `noodle disk reclaim` does it at once, and so does Clean Up in the app. Linux machines give deleted space back too, from their next start.
- `noodle disk autoprune 7`, or the switch in Settings > Resources, removes images that no container has used for 7 days. It is off until you turn it on, and it never touches volumes.

### Fixed

- Claude Code set up by Noodle failed with 401 when `ANTHROPIC_API_KEY` was set in the shell.
- `docker run` during an image cleanup waits for it instead of failing with "an image is being removed".
- `docker image inspect` and `docker history` report the same size whether or not a layer has been unpacked yet.
- `noodle disk reclaim` against an older guest counts it as nothing trimmed instead of failing.
- Retrying a chat message with audio reuses its transcript.
- Model errors say "model server" instead of "model runner".

## [26.12.3]

### Changed

- First run starts with a model picked for your Mac, then offers Containers and Runners.
- Docker setup leaves your default engine alone unless you choose otherwise, and asks which engine before it downloads the Docker tools.
- On new installs, ports published with `-p` listen on this Mac only. Turn on "Let other devices on my network reach published ports" in setup, or run `noodle setup --lan`, to open them to your network. Existing installs keep their current behaviour.
- New app icon: an amber noodle on a soft gray tile.
- Kubernetes shared folders start off for new clusters too. Turn them on with `noodle kubernetes shared-folders on`.
- Chat message actions (Copy, Regenerate, Delete) are also in a right-click menu and as VoiceOver actions.

### Fixed

- Containers that reach Docker through the socket inside the VM, such as CI jobs, can bind only folders you shared with Noodle, and can't mount runner caches or the SSH agent.
- macOS runner jobs get a fresh home folder, so they no longer see your git, SSH or GitHub settings.
- Local names answer only `.localhost` and `.noodle.local` hosts, and the not-found page no longer lists every name.
- First run asks you to move Noodle out of the disk image, checks free disk space before a model download, and explains network and disk errors plainly.
- `noodle doctor` flags an older `noodle` earlier on your PATH.
- VoiceOver names for unlabeled controls in Settings, chat and Create; the Kubernetes pods table and setup pages fit their space.

## [26.12.2]

### Changed

- New app icon: a flat navy tile with the container and noodle centred, matching the padding of the other apps in the family.

### Fixed

- The engine ran at background priority, which added about 6 ms to every `docker run` (19.8 ms against 14.1 ms). New installs run it at standard priority, and `noodle start` or `noodle doctor --fix` moves an existing install over.

## [26.12.1]

### Added

- First public beta release on GitHub (`v26.12.1`), signed DMG and Homebrew cask (`ansumanshah/tap/noodle`).
- Standalone `NoodleModels` and `NoodleRunners` library targets, plus `NoodleCLI`, `NoodleDaemon`, `NoodleMachine` and `NoodleGuest` layout.
- Site pages for moving from Docker Desktop, OrbStack, Ollama and LM Studio, and for Docker, local models and GitHub Actions runners on a Mac.
- Simplified Chinese README (`README.zh-CN.md`).

### Changed

- Removed the `Apps` screen from the Models sidebar so Models focuses on Chat, Create, Library and Connections.
- Unified memory and disk units in Settings (`GB`) and added a copy button to the Overview quickstart command.

### Fixed

- Library now shows a loading state on first open instead of flashing "No models yet" before the catalog finishes loading.
- Connections stopped state now directs users to start a model from Library.

## [26.11.9]

### Changed

- Published ports share one relay into the VM per port and keep guest connections ready.
- `docker build` uses the local base image unless `--pull`, exports only new layers and keeps BuildKit warm for 30 seconds.
- The guest keeps bind-mount page cache across opens when size and modification time match.
- Wake reuses the VM's network lease.
- A status bar under every page replaces the sidebar card. The menu bar shows Models, Containers and Runners.

### Fixed

- The first `docker build` no longer times out while BuildKit downloads.
- `noodle` exits with its error code instead of aborting when stderr is closed.
- Starting a model too big for free memory says so; Start picks an installed model that fits.
- Container logs with no output, Run Image naming, the Images In use column, the hidden sidebar's toggle, search across tabs and pages under the status bar.

## [26.11.8]

### Added

- `noodle doctor` prints a fix for every issue it cannot repair itself, and reports a Docker credential helper that is named in the Docker config but missing from PATH.
- `publish_address` in the settings file: a port published without an address (`-p 8080:80`) binds to that Mac address. Unset keeps Docker's default of every interface.
- `docker run --gpus driver=noodle-models` gives a container the local model endpoint. Plain `--gpus all` fails with Docker's own error and a hint, because containers get no GPU device on a Mac.
- `noodle memory reclaim` unloads an idle model and puts the idle VM to sleep. `noodle status --json` reports memory.

### Changed

- The website is shorter and lays out correctly on wide screens and phones.

## [26.11.7]

### Fixed

- Set Up for Claude Code and Codex works: MLX models now get a 32,768-token context. With the earlier 4,096 limit an agent's first request was refused as too long. GGUF models keep 4,096.

## [26.11.6]

### Added

- Set Up for Claude Code and Codex on the Connections page: one Noodle-owned settings file each, and the command that starts the agent on the local model.

### Changed

- The app icon drops the ground shadow and the three streaks.
- Container rows show the status as a dot and never clip the image name; a project shows only the start or stop button that applies until hovered.

## [26.11.5]

### Fixed

- Hovering a row on Overview shows a soft rounded highlight; the row's status no longer shows clipped behind its buttons.
- The first-container card closes on its own after 20 seconds and no longer says a container that has already exited is running.

### Changed

- The empty Containers page drops the glow and shows plain `docker run` when Docker already points at Noodle.

## [26.11.4]

### Fixed

- The window header no longer slides under the window buttons or the sidebar in a narrow window.

### Changed

- `noodle setup` prints aligned status rows in a terminal; piped output is unchanged.

## [26.11.3]

### Added

- App updates through a signed feed. Earlier versions need one manual upgrade.
- Bonsai 2 27B in the model catalog: Qwen 3.8 27B at 2 bits, the strongest chat model that loads on a 16 GB Mac.
- Inkling 2 Mini (2.5-bit for 24 GB Macs, 4-bit for 32 GB) and Inkling Small (128 GB) in the model catalog.

### Changed

- The model runtime is mlx-serve 26.11.4.

## [26.11.2]

### Added

- A welcome on first launch: pick Models, Containers or Runners, then download a starter model, connect the Docker tools and add a repo from one screen.

## [26.11.1]

First public release.

### Added

- Docker Engine API served from a Swift daemon over a Unix socket, with containers running in one Linux VM through Virtualization.framework and a static Zig guest agent as PID 1.
- Containers, images, volumes, IPv6 networks, Compose, Buildx and BuildKit builds through the standard `docker` CLI (`docker run --rm alpine echo hello`; setup selects the `noodle` context when no other engine is running, otherwise use `--context noodle`), plus amd64 images through Rosetta.
- Local HTTPS, single-node Kubernetes, Linux machines, pods, import from other Docker-compatible engines, and public links.
- Local names with no ports and local HTTPS: containers and Compose services answer at `NAME.localhost` and `NAME.noodle.local` on ports 80 and 443 without root, and `noodle names add NAME PORT` names a dev server already running on your Mac.
- Noodle Models: GGUF and MLX models through one pinned mlx-serve process, a chat page, an OpenAI-compatible endpoint with a required key, `noodle model run`, and `docker model` with Compose `models:`.
- Noodle Runners: GitHub Actions self-hosted runners on your Mac, single-use, in Linux containers or, opt-in for trusted repos, directly on macOS.
- A native SwiftUI window and menu bar app, and the `noodle` CLI (`setup`, `doctor`, `uninstall` and others).
- Apache-2.0 source for the engine, CLI, guest, Mac app and website.

### Known limits

- No independent security review of the privileged-container VM device policy.
- Tested on macOS 27.2. macOS 26, the stated minimum, has not been run.
- Builds are not reproducible.
- `docker model` and Compose `models:` end-to-end cases are pending.

[26.11.8]: https://github.com/ansumanshah/noodle/releases/tag/v26.11.8
[26.11.7]: https://github.com/ansumanshah/noodle/releases/tag/v26.11.7
[26.11.6]: https://github.com/ansumanshah/noodle/releases/tag/v26.11.6
[26.11.5]: https://github.com/ansumanshah/noodle/releases/tag/v26.11.5
[26.11.4]: https://github.com/ansumanshah/noodle/releases/tag/v26.11.4
