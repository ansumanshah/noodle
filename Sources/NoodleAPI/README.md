# NoodleAPI

The Docker Engine API on SwiftNIO, served on a unix socket. The real `docker` CLI, Compose, Buildx and SDKs talk to it unchanged.

## What it does

- `DockerServer` binds the socket (`~/.noodle/run/docker.sock` by default) and runs an HTTP/1.1 pipeline on one event loop thread.
- `Router` and the `Routes+*.swift` files map `/containers`, `/images`, `/networks`, `/volumes`, `/exec`, `/build`, `/events`, `/system` and the Docker Model Runner paths onto [NoodleEngine](../NoodleEngine/README.md), and checks the client's version prefix against the supported API range.
- `RawConnection` handles connection hijacking for attach and exec (`Upgrade: tcp`), and `ResponseWriter` streams chunked and file bodies without buffering them.
- `ErrorMap` turns engine errors into the status codes and JSON messages the Docker CLI expects.

Blocking work never runs on the event loop: it goes to the engine's actors and queues.

## Use

```swift
import NoodleAPI
import NoodleEngine

let server = DockerServer(engine: Engine(paths: paths), socketPath: "/tmp/noodle.sock", threads: 1)
try await server.start()
// DOCKER_HOST=unix:///tmp/noodle.sock docker ps
```

`Sources/NoodleDaemon/NoodleDaemon.swift` is the full composition: engine, server, guest relay socket and signal handling, in about 100 lines.

## Numbers

From the engine benchmark ([`bench/engine_bench.py`](../../bench/engine_bench.py), Mac mini M4, 30 runs after 5 warm-ups): `docker run --rm alpine true` through the `docker` CLI took 14.99 ms. An API `exec` took 0.60 ms. The daemon's physical footprint was 6.6 to 7.1 MB after the bench's lifecycle, API and resources suites, under a 15 MB budget; `noodled` links no SwiftUI, AppKit or WebKit.

## Dependencies

`NoodleCore`, `NoodleEngine`, and from swift-nio: `NIOCore`, `NIOPosix`, `NIOHTTP1`. swift-nio is the only Swift package the daemon links.

## Tests

In `tests/NoodleEngineTests`: `APIRoutingTests`, `ClientCompatibilityTests`, `DockerSocketBindTests`, `ExitCodeTests`, `InputValidationTests`, `JSONOutputTests`, `SendFileTests`, `ModelRunnerAccessTests`. Client compatibility is proven by `tests/e2e.sh` with the real `docker` CLI, which is the bar for calling a Docker feature done.
