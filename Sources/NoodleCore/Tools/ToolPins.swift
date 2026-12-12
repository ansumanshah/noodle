import Foundation

/// The Docker client tools Noodle can fetch on first use. Pinned versions and SHA-256 sums; keep in
/// sync with scripts/fetch-tools.sh (`tests/tools.sh` checks that they agree). Nothing is installed
/// globally: files live under `<root>/tools` and are only linked into a Docker config on request.
public struct ToolPin: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case tarball(member: String), plugin, binary }
    public let name: String          // file name in tools (docker) or cli-plugins
    public let version: String
    public let sha256: String        // of the downloaded file (the tarball for docker)
    public let file: String          // download file name, appended to the base URL
    public let upstream: String
    public let kind: Kind

    public func url(mirror: String?) -> String {
        (mirror.map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 } ?? upstream) + "/" + file
    }
}

public enum Tools {
    public static let modelVersion = "1.2.9"
    public static let modelPlugin = "docker-model"
    public static var pluginNames: [String] {
        pins.filter { $0.kind == .plugin }.map(\.name)
    }

    public static let pins: [ToolPin] = [
        ToolPin(name: "docker", version: "29.10.2",
                sha256: "d014808f55a299eb8f61c8c13c47fc673bf8092a92ff87c48b33dc975fe895f6",
                file: "docker-29.10.2.tgz", upstream: "https://download.docker.com/mac/static/stable/aarch64",
                kind: .tarball(member: "docker/docker")),
        ToolPin(name: "docker-compose", version: "5.8.1",
                sha256: "775ddf9cfad37b21a29dd83707481d3806c2a83ed2139bc5f19543857d341d81",
                file: "docker-compose-darwin-aarch64", upstream: "https://github.com/docker/compose/releases/download/v5.8.1",
                kind: .plugin),
        ToolPin(name: "docker-buildx", version: "0.39.1",
                sha256: "7a7f10602f0826d36b046e8db012b4cbfaa4ba56f9d2a5d374fe5bb7ae864fc4",
                file: "buildx-v0.39.1.darwin-arm64", upstream: "https://github.com/docker/buildx/releases/download/v0.39.1",
                kind: .plugin),
        // Official Docker Desktop 4.99.0 arm64 CLI, signed by Docker (Team 9BNSXJN65R).
        // OCI module byte equivalence has not been exercised; every extracted binary must match.
        // `file` is the raw binary's mirror label; upstream is resolved as OCI, never as a direct URL.
        ToolPin(name: "docker-model", version: "1.2.9",
                sha256: "347a6bdf2edc4abcd2ce9d738122e3ed9d800c089e83aa6affe4e30809dced8a",
                file: "docker-model-v1.2.9.darwin-arm64", upstream: "https://registry-1.docker.io/v2/docker/docker-model-cli-desktop-module",
                kind: .plugin),
    ]

    /// Optional tools, fetched only when named (`noodle tools install act`) and linked into
    /// ~/.local/bin when that name is free. Never part of a bare `noodle tools install`; setup names kubectl only.
    public static let extras: [ToolPin] = [
        ToolPin(name: "act", version: "0.2.99",
                sha256: "53e650238211e6af86458c252e896dac30497eb16fecf08dd7fef4d9ce6eec5b",
                file: "act_Darwin_arm64.tar.gz", upstream: "https://github.com/nektos/act/releases/download/v0.2.99",
                kind: .tarball(member: "act")),
        // Setup fetches this one when no kubectl is on PATH. Hash is the upstream kubectl.sha256 asset.
        ToolPin(name: "kubectl", version: "1.37.4",
                sha256: "8d1fa50cc2f7d4bce004a0fd91c3e4d25cb4f8af4ba72c0ca2f6087c594b4e70",
                file: "kubectl", upstream: "https://dl.k8s.io/release/v1.37.4/bin/darwin/arm64",
                kind: .binary),
    ]

    public static func directory(_ paths: NoodlePaths) -> URL { paths.root.appendingPathComponent("tools", isDirectory: true) }
    public static func docker(_ paths: NoodlePaths) -> URL { directory(paths).appendingPathComponent("docker") }
    public static func pluginDirectory(_ paths: NoodlePaths) -> URL { directory(paths).appendingPathComponent("cli-plugins", isDirectory: true) }

    /// Plugins to expose in `<dockerConfig>/cli-plugins`. A name that already exists there (Docker
    /// Desktop's links, a user's own binary) is left alone; only absent names get a link.
    public static func linksToCreate(existing: Set<String>) -> [String] {
        pluginNames.filter { !existing.contains($0) }
    }
}
