# NoodleImages

An OCI and Docker registry client and a content-addressed blob store, in plain Swift on `URLSession`. No Docker daemon, no containerd, no Go.

## What it does

- `RegistryClient` (an actor): token and basic auth (`DockerConfig`, credential helpers), manifest and index resolution for a platform, ranged and resumable blob downloads with digest checks, pushes, and Docker Hub search. Proxy settings come from Noodle settings, the environment or macOS (`NoodleCore/Proxy`); SOCKS5 goes through `ProxyResolver`.
- `BlobStore`: blobs stored by SHA-256 under the Noodle home, verified on write, with `PartialBlob` for resumed downloads. A layer the VM holds exactly leaves the store and comes back on demand (`ImageStore+Offload`, ADR 0030).
- `ImageStore` (an actor): pull, tag, inspect, history, remove, prune and `docker save`/`load` archives, with pinning so a running container's layers are never pruned.
- `Tar` (streaming reader and writer) and `Gzip` (zlib) for layers and archives.

## Use

```swift
import NoodleCore
import NoodleImages

let paths = NoodlePaths(root: home)
let store = ImageStore(paths: paths, registry: RegistryClient(tempDirectory: paths.root))
let pulled = try await store.pull("alpine:3.22", platform: Platform(architecture: "arm64"), progress: { print($0) })

let ref = try ImageReference.parse("ghcr.io/org/app@sha256:...")
```

## Numbers

Warm `docker pull -q alpine`, which only checks the manifest, took 645-654 ms over five runs once the HEAD fast path landed, against 1354-2198 ms before (single runs on a loaded machine). Cold pulls are network bound and still slow in the engine benchmark ([`bench/engine_bench.py`](../../bench/engine_bench.py)), at 2.56 s for alpine.

## Dependencies

`NoodleCore` for `NoodlePaths`, `Digest` and settings. System: Foundation, CFNetwork, CryptoKit, Compression, zlib.

## Tests

In `tests/NoodleEngineTests`: `ImageReferenceTests`, `ImagesTests`, `ImageBoundsTests`, `ImageCatalogSafetyTests`, `ImageCompatibilityTests`, `LayerOffloadTests`, `LayerMigrationTests`, `PartialBlobTests`, `PullTagRaceTests`, `RegistryHardeningTests`, `RegistrySafetyTests`, `ProxySettingsTests`, `TarPathStatTests`. These run against local fixtures, not a live registry.

## Boundary notes

`BlobStore` and `ImageStore` take `NoodlePaths`. A store root URL would make the module usable as a general registry client; that change is planned before the module is published on its own.
