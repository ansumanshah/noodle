import Foundation
import Testing
@testable import NoodleCore

@Suite struct LazyToolPluginTests {
    private func fixture() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-lazy-tool-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @Test func metadataMatchesDockerPluginProtocol() throws {
        for name in ["docker-compose", "docker-buildx"] {
            let text = try #require(LazyToolPlugin.metadata(name))
            let fields = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: String])
            #expect(fields["SchemaVersion"] == "0.1.0")
            #expect(fields["Vendor"] == "Docker Inc.")
            let pin = try #require(Tools.pins.first { $0.name == name })
            #expect(fields["Version"] == "v" + pin.version)
            #expect(fields["ShortDescription"] == (name == "docker-compose" ? "Docker Compose" : "Docker Buildx"))
        }
        #expect(LazyToolPlugin.metadata("docker") == nil)
        #expect(LazyToolPlugin.metadata("other") == nil)
    }

    @Test func detectsStubThroughLinkAndReplacesAtomically() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = NoodlePaths(root: root)
        let stub = root.appendingPathComponent("stub")
        try LazyToolPlugin.script("docker-compose", cli: root.appendingPathComponent("noodle"), paths: paths)
            .write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        let link = root.appendingPathComponent("docker-compose")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: stub)
        #expect(LazyToolPlugin.isStub(link, name: "docker-compose"))
        #expect(!LazyToolPlugin.isStub(link, name: "docker-buildx"))
        let real = root.appendingPathComponent("real")
        try "#!/bin/sh\nexit 0\n".write(to: real, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: real.path)
        try LazyToolPlugin.replace(link, with: real)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == real.path)
        #expect(!LazyToolPlugin.isStub(link, name: "docker-compose"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).allSatisfy { !$0.hasPrefix(".noodle-plugin-") })
    }

    @Test func discoveryDoesNotExecuteStubOrDocker() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let config = root.appendingPathComponent("config/cli-plugins")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        let paths = NoodlePaths(root: root)
        let cli = root.appendingPathComponent("home/.local/bin/noodle")
        try FileManager.default.createDirectory(at: cli.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\nexit 87\n".write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        let managed = LazyToolPlugin.directory(paths)
        try FileManager.default.createDirectory(at: managed, withIntermediateDirectories: true)
        let stub = managed.appendingPathComponent("docker-compose")
        try LazyToolPlugin.script("docker-compose", cli: cli, paths: paths)
            .write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        let link = config.appendingPathComponent("docker-compose")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: stub)
        let receipt = ["link:" + link.path: stub.path, "cli-sha256": try Digest.sha256(file: cli)]
        try JSONEncoder().encode(receipt).write(to: root.appendingPathComponent("setup.json"))
        let discovery = ToolDiscovery(env: ["HOME": root.path + "/home", "DOCKER_CONFIG": config.deletingLastPathComponent().path], paths: paths)
        #expect(discovery.lazyPlugin("docker-compose") == link.path)
        #expect(discovery.compatible(link.path, name: "docker-compose"))
        #expect(discovery.plugin("docker-compose", worksUnder: "/does/not/exist"))
        try FileManager.default.removeItem(at: cli)
        #expect(discovery.lazyPlugin("docker-compose") == nil)
        #expect(!discovery.compatible(link.path, name: "docker-compose"))
        #expect(!discovery.plugin("docker-compose", worksUnder: "/does/not/exist"))
        try "#!/bin/sh\nexit 88\n".write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        #expect(!discovery.compatible(link.path, name: "docker-compose"))
    }

    @Test func stubQuotesInstallationPathsAndPreservesInput() throws {
        let root = try fixture().appendingPathComponent("a space and a ' quote")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let cli = root.appendingPathComponent("noodle")
        try "#!/bin/sh\nprintf '%s\\n' \"$@\" \"$TOOL_TEST_VALUE\"\nexec /bin/cat\n"
            .write(to: cli, atomically: true, encoding: .utf8)
        let stub = root.appendingPathComponent("docker-compose")
        try LazyToolPlugin.script("docker-compose", cli: cli, paths: NoodlePaths(root: root))
            .write(to: stub, atomically: true, encoding: .utf8)
        for file in [cli, stub] { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path) }
        let process = Process(), output = Pipe(), input = Pipe()
        process.executableURL = stub
        process.arguments = ["compose", "-f", "-", "an argument with spaces"]
        process.environment = ["TOOL_TEST_VALUE": "environment preserved"]
        process.standardOutput = output; process.standardInput = input
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: Data("stdin preserved\n".utf8))
        try input.fileHandleForWriting.close()
        let result = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect(String(decoding: result, as: UTF8.self) ==
            "__tool-plugin\ndocker-compose\n\(root.path)\n\(stub.path)\ncompose\n-f\n-\nan argument with spaces\nenvironment preserved\nstdin preserved\n")
    }

    @Test func installLockExcludesAnotherDescriptorAndReleasesOnClose() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = NoodlePaths(root: root.appendingPathComponent("noodle"))
        let other = open(ToolInstallLock.file(paths).path, O_CREAT | O_RDWR, 0o600)
        #expect(other >= 0)
        defer { close(other) }
        do {
            let lock = try ToolInstallLock(paths: paths)
            withExtendedLifetime(lock) {
                #expect(flock(other, LOCK_EX | LOCK_NB) == -1)
                #expect(errno == EWOULDBLOCK)
            }
        }
        #expect(flock(other, LOCK_EX | LOCK_NB) == 0)
    }

    @Test(arguments: [false, true]) func linkOwnershipSurvivesReceiptFailure(afterRename: Bool) throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let link = root.appendingPathComponent("docker-compose")
        let original = root.appendingPathComponent("stub")
        let real = root.appendingPathComponent("real")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: original)
        var receipt = ["link:" + link.path: original.path]
        do {
            try LazyToolPlugin.replaceOwned(link, with: real, receipt: receipt) { key, value in
                if key.hasPrefix(afterRename ? "link:" : "pending-link:") { throw POSIXError(.ENOSPC) }
                receipt[key] = value
            }
            Issue.record("receipt failure was not injected")
        } catch { #expect(error is POSIXError) }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == (afterRename ? real.path : original.path))
        #expect(LazyToolPlugin.owns(link, receipt: receipt))
        if LazyToolPlugin.owns(link, receipt: receipt) { try FileManager.default.removeItem(at: link) }
        #expect(!FileManager.default.fileExists(atPath: link.path))
    }

    @Test func lockKeepsTheSameInodeAfterDataRemoval() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = NoodlePaths(root: root.appendingPathComponent("noodle"))
        let lock = try ToolInstallLock(paths: paths)
        try FileManager.default.createDirectory(at: Tools.directory(paths), withIntermediateDirectories: true)
        let file = ToolInstallLock.file(paths)
        let inode = try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber
        try FileManager.default.removeItem(at: paths.root)
        try FileManager.default.createDirectory(at: Tools.directory(paths), withIntermediateDirectories: true)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber == inode)
        let second = open(file.path, O_RDWR)
        defer { close(second) }
        withExtendedLifetime(lock) { #expect(flock(second, LOCK_EX | LOCK_NB) == -1) }
    }

    @Test func linksIntoTheDataFolderFollowItWhenItMoves() throws {
        let fm = FileManager.default
        let box = fm.temporaryDirectory.appendingPathComponent("retarget-" + UUID().uuidString)
        defer { try? fm.removeItem(at: box) }
        let old = box.appendingPathComponent("old"), new = box.appendingPathComponent("new")
        try fm.createDirectory(at: new, withIntermediateDirectories: true)
        let ours = box.appendingPathComponent("docker-compose").path, theirs = box.appendingPathComponent("docker-buildx").path
        let outside = box.appendingPathComponent("docker").path
        try fm.createSymbolicLink(atPath: ours, withDestinationPath: old.path + "/tools/lazy-plugins/docker-compose")
        try fm.createSymbolicLink(atPath: theirs, withDestinationPath: "/somewhere/else") // replaced by the user since setup
        try fm.createSymbolicLink(atPath: outside, withDestinationPath: "/usr/local/bin/docker")
        let receipt = new.appendingPathComponent("setup.json")
        try JSONEncoder().encode(["link:" + ours: old.path + "/tools/lazy-plugins/docker-compose",
                                  "link:" + theirs: old.path + "/tools/lazy-plugins/docker-buildx",
                                  "link:" + outside: "/usr/local/bin/docker"]).write(to: receipt)

        LazyToolPlugin.retargetLinks(receiptFile: receipt, from: old, to: new)

        let after = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: receipt))
        #expect(try fm.destinationOfSymbolicLink(atPath: ours) == new.path + "/tools/lazy-plugins/docker-compose")
        #expect(after["link:" + ours] == new.path + "/tools/lazy-plugins/docker-compose")
        #expect(try fm.destinationOfSymbolicLink(atPath: theirs) == "/somewhere/else")
        #expect(after["link:" + theirs] == old.path + "/tools/lazy-plugins/docker-buildx")
        #expect(try fm.destinationOfSymbolicLink(atPath: outside) == "/usr/local/bin/docker")
    }
}
