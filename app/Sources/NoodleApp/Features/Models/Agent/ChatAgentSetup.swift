import Foundation
import NoodleCore
import NoodleModels

/// What the agent's container comes with. The person picks it: a project that chose its own image could make Noodle
/// download and run anything.
enum ChatAgentToolchain: String, CaseIterable, Identifiable, Sendable {
    case basic, node, python, go
    var id: String { rawValue }

    /// Official images, pinned to what was tested. Debian for Node and Python: most prebuilt packages need its C library.
    var image: String {
        switch self {
        case .basic: DebugShell.image
        case .node: "docker.io/library/node:26-bookworm-slim@sha256:91800df00693b328158b9ed5ed77eb28d63afdba500fed37789eed57dc17e214"
        case .python: "docker.io/library/python:3.15-slim@sha256:0f67aa500f18586fe4e9bb124c4431661e28e5254fddab76027fc8b8fc751b8a"
        case .go: "docker.io/library/golang:1.27-alpine@sha256:8a75a689dd0c842764e6df05ff6d8a06fd2c2824f3668352f747bef28e6b39fa"
        }
    }

    var label: String {
        switch self {
        case .basic: String(localized: "Basic tools")
        case .node: "Node.js 26"
        case .python: "Python 3.15"
        case .go: "Go 1.27"
        }
    }

    /// Said to the model, so it does not try to install what is there.
    var described: String {
        switch self {
        case .basic: "Alpine, with sh and the usual small tools"
        case .node: "Debian, with Node.js 26 and npm"
        case .python: "Debian, with Python 3.15 and pip"
        case .go: "Alpine, with Go 1.27"
        }
    }

    /// The download, in MB, said before it starts.
    var megabytes: Int {
        switch self {
        case .basic: 4
        case .node: 85
        case .python: 45
        case .go: 72
        }
    }

    /// The root is read-only, so everything a package manager keeps goes to /tmp.
    var environment: [String] {
        switch self {
        case .basic: []
        case .node: ["npm_config_cache=/tmp/npm", "npm_config_update_notifier=false"]
        case .python: ["PYTHONUSERBASE=/tmp/python", "PIP_CACHE_DIR=/tmp/pip", "PYTHONDONTWRITEBYTECODE=1", "PIP_DISABLE_PIP_VERSION_CHECK=1",
                       "PATH=/tmp/python/bin:/usr/local/bin:/usr/local/sbin:/usr/sbin:/usr/bin:/sbin:/bin"]
        case .go: ["GOCACHE=/tmp/go-build", "GOPATH=/tmp/go", "GOTOOLCHAIN=local"]
        }
    }
}

/// Everything fixed when the container is made. Changing any of it swaps the container; the copy stays.
struct ChatAgentSetup: Equatable, Sendable {
    static let sizes = [1, 2, 3, 4]

    var toolchain = ChatAgentToolchain.basic
    var memoryGiB = 1
    var internet = false

    var bytes: UInt64 { UInt64(memoryGiB) << 30 }

    /// Installing packages and first builds take minutes; a plain command that long is stuck.
    func commandSeconds(_ limits: ChatAgentLimits) -> Int { toolchain == .basic ? limits.commandSeconds : limits.buildSeconds }

    /// Why this much memory cannot be promised, or nil. 1 GB is always allowed. Every container shares the Linux VM, so
    /// one that may take all of it would bring the others down before its own limit stops it.
    static func refusal(memoryGiB: Int, modelBytes: UInt64, vmMiB: Int, totalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> String? {
        if memoryGiB > 1, memoryGiB * 1024 > vmMiB - 512 {
            return String(localized: "\(memoryGiB) GB for Agent does not fit: all containers together have \((Double(vmMiB) / 1024).formatted(.number.precision(.fractionLength(0...1)))) GB. Raise the memory in Settings > Resources first.")
        }
        let free = ModelMemoryBudget.free(totalMemory: totalMemory, containerBytes: modelBytes)
        guard memoryGiB > 1, UInt64(memoryGiB) << 30 > free else { return nil }
        return modelBytes > 0
            ? String(localized: "\(memoryGiB) GB for Agent does not fit beside the running model. Stop the model or pick a smaller one first.")
            : String(localized: "\(memoryGiB) GB for Agent does not fit on this Mac.")
    }
}
