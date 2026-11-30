# NoodleEngine

Docker semantics on top of one VM: containers, images, networks, volumes, builds, events and streams, kept as state on the Mac and executed by the guest agent over vsock. It holds no HTTP code; [NoodleAPI](../NoodleAPI/README.md) maps the Docker Engine API onto it.

## What it does

`Engine` (in `Lifecycle/`) is the entry point. One instance owns:

| Folder | Owns |
|---|---|
| `Containers/`, `State/` | Create, start, stop, wait, remove, rename, update, health checks, restart policies, persisted container state |
| `Guest/`, `Transport/`, `Streams/` | The control connection, stream connections, attach, exec, logs and stats framing ([protocol.md](../../docs/architecture/protocol.md)) |
| `Images/`, `Transfers/` | Image pull, push, save, load and `docker cp` archives, on [NoodleImages](../NoodleImages/README.md) |
| `Networking/`, `Names/` | Bridge and user networks, IPv6, published ports, DNS, `*.localhost` names with local HTTPS |
| `Volumes/`, `HostShares/` | Named volumes and approved Mac folders |
| `Build/` | `docker build` through BuildKit in the guest |
| `Events/`, `Filtering/` | `docker events` and Docker's filter grammar |
| `Models/`, `PublicLinks/`, `Finder/`, `System/` | Docker Model Runner forwarding, Cloudflare quick tunnels, the read-only Finder view, `info`, `df` and prune |

## Use

```swift
import NoodleCore
import NoodleEngine

let engine = Engine(paths: NoodlePaths(root: home))
// noodled hands this engine to NoodleAPI's DockerServer; tests drive it directly.
```

## Numbers

The engine benchmark ([`bench/engine_bench.py`](../../bench/engine_bench.py), Mac mini M4, 4 vCPUs and 2 GiB, 30 runs after 5 warm-ups) measured create, start, wait and remove through the API in 2.01 ms on bridge and 1.76 ms with `--network none`. Parallel starts ran at 161 per second. `docker build` failed in that run and cold pulls are slow, so those are open.

## Dependencies

`NoodleCore`, `NoodleVM`, `NoodleImages`. System: Network, Security, dnssd, CoreServices, os. No Swift packages.

## Tests

Most of `tests/NoodleEngineTests` (75 files), for example `EngineTests`, `EngineDockerSemanticsTests`, `HostileGuestTests`, `CancellationTests`, `PersistenceSafetyTests` and `FilterMatchingTests`, with a fake guest where no VM is needed. Docker-visible behaviour is asserted again through the real `docker` CLI in `tests/e2e.sh`.

## Boundary notes

The engine is the module least likely to stand alone: it is Noodle's product logic. Its value outside Noodle is as a reference for Docker semantics on a single VM.
