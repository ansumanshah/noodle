# NoodleCore

The host and guest wire contract plus the value types every other Noodle target shares. Exported as a library product alongside `NoodleModels` and `NoodleRunners`, so the Mac app consumes them too.

## What it holds

- **Wire protocol.** `Frames.swift` (`NoodleWire`: ports, frame limits, big-endian framing), `GuestMessages.swift`, `GuestResults.swift` and `GuestSpecTypes.swift` encode the JSON ops and stream frames described in [protocol.md](../../docs/architecture/protocol.md). Change that document first, then both sides.
- **Shared models.** `ContainerSpec`, `JSONValue`, `LabelFilter`, `ISO8601`, `Paths` (`NoodlePaths`, the `NOODLE_HOME` layout) and `Settings`.
- **Host helpers that more than one executable needs.** Digests, tar manifests, the local CA, host share keys, private file writes, redaction and download resume.
- **Product families** shared by the CLI and the app: `Setup/`, `Tools/` (pinned first-use downloads), `Update/`, disk migration and Podman import planning. Local models moved to `NoodleModels` and GitHub runners moved to `NoodleRunners`.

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

No Swift packages. System frameworks only: Foundation everywhere, CryptoKit in `Digest.swift` and `Update/UpdateFeed.swift`, Darwin in the disk migration files.

## Tests

`tests/NoodleCoreTests` imports `NoodleCore`, `NoodleModels` and `NoodleRunners` and needs no VM, network or daemon: `swift test --filter NoodleCoreTests`. `VsockPortContractTests` and `CodecTests` pin the wire contract.

## Boundary notes

Setup, tools and updates still sit here because both the CLI and the app read them. Local models (`NoodleModels`) and GitHub runners (`NoodleRunners`) already moved to their own targets.
