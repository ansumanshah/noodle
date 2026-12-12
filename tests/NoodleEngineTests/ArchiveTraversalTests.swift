import Foundation
import Testing
import NoodleCore
@testable import NoodleImages

/// `docker load` takes an untrusted tar: entry names and link targets must never become host paths.
@Suite struct ArchiveTraversalTests {
    @Test func parentEntriesAndSymlinksStayInsideTheArchive() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let src = root.appendingPathComponent("src")
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
        let store = ImageStore(paths: NoodlePaths(root: root.appendingPathComponent("home")))
        let secret = root.appendingPathComponent("secret")
        try Data("host secret".utf8).write(to: secret)

        var cfg = ImageConfig()
        cfg.rootfs = .init(type: "layers", diffIDs: [Digest.sha256(Data("host secret".utf8))])
        let config = try JSONEncoder().encode(cfg)

        // A `../` entry: it must not be written where the name points.
        let dotted = root.appendingPathComponent("dotted.tar")
        let w = try TarWriter(url: dotted)
        try w.addFile("../../escaped", data: Data("x".utf8))
        try w.addFile("config.json", data: config)
        try w.addFile("manifest.json", data: JSONSerialization.data(
            withJSONObject: [["Config": "config.json", "Layers": ["../../secret"]]]))
        try w.finish()
        await #expect(throws: ImageError.self) { _ = try await store.load(from: dotted) }

        // A layer that is a symlink to a host file, by absolute and by relative target.
        for (i, target) in [secret.path, "../../secret"].enumerated() {
            let dir = src.appendingPathComponent("\(i)")
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try config.write(to: dir.appendingPathComponent("config.json"))
            try fm.createSymbolicLink(atPath: dir.appendingPathComponent("layer.tar").path, withDestinationPath: target)
            try JSONSerialization.data(withJSONObject: [["Config": "config.json", "Layers": ["layer.tar"]]])
                .write(to: dir.appendingPathComponent("manifest.json"))
            let archive = root.appendingPathComponent("link\(i).tar")
            let tar = Process()
            tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            tar.arguments = ["-cf", archive.path, "-C", dir.path, "config.json", "layer.tar", "manifest.json"]
            try tar.run()
            tar.waitUntilExit()
            #expect(tar.terminationStatus == 0)
            await #expect(throws: ImageError.self) { _ = try await store.load(from: archive) }
        }

        #expect(!store.blobs.has(Digest.sha256(Data("host secret".utf8))))
        #expect(!fm.fileExists(atPath: root.appendingPathComponent("escaped").path))
        #expect(!fm.fileExists(atPath: root.appendingPathComponent("home/escaped").path))
        #expect(await store.all().isEmpty)
    }
}
