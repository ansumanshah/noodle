# NoodleCore

The host and guest wire contract plus the value types every other Noodle target shares. It is the one library product the root package exports, so the Mac app consumes it too.

## What it holds

- **Wire protocol.** `Frames.swift` (`NoodleWire`: ports, frame limits, big-endian framing), `GuestMessages.swift`, `GuestResults.swift` and `GuestSpecTypes.swift` encode the JSON ops and stream frames described in [protocol.md](../../docs/architecture/protocol.md). Change that document first, then both sides.
- **Shared models.** `ContainerSpec`, `JSONValue`, `LabelFilter`, `ISO8601`, `Paths` (`NoodlePaths`, the `NOODLE_HOME` layout) and `Settings`.
- **Host helpers that more than one executable needs.** Digests, tar manifests, the local CA, host share keys, private file writes, redaction and download resume.
- **Product families** shared by the CLI and the app: `Setup/`, `Tools/` (pinned first-use downloads), `Update/`, `Runners/`, local model and mlx-serve launch rules, disk migration and Podman import planning.

## Use

```swift
import NoodleCore

// A control request on port 1032: u32 big-endian length, then compact JSON.
let ping = LengthPrefixed.encode(Data(#"{"id":1,"op":"ping"}"#.utf8))

// Stream frames on port 1033.
let resize = StreamFrame.resize(rows: 40, cols: 120).encoded()

// Read replies incrementally.
var decoder = ControlFrameDecoder()
decoder.append(replyBytes)

let paths = NoodlePaths(root: URL(filePath: "/tmp/noodle-home"))
```

## Dependencies

No Swift packages. System frameworks only: Foundation everywhere, CryptoKit in `Digest.swift` and `Update/UpdateFeed.swift`, Darwin in the disk migration files and `Runners/RunnerStore.swift`.

## Tests

`tests/NoodleCoreTests` (48 files) imports only `NoodleCore` and needs no VM, network or daemon: `swift test --filter NoodleCoreTests`. `VsockPortContractTests` and `CodecTests` pin the wire contract.

## Boundary notes

The product families (setup, tools, updates, runners, models) sit here because both the CLI and the app read them. They are due to move to their own targets, so Core becomes the wire contract and shared models only.
