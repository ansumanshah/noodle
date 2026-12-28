import Foundation
import Testing
@testable import NoodleCore

@Suite("ComposeErrors") struct ComposeErrorsTests {
    /// The stand-in Compose starts its plugin the way the real one does: the plugin's own error output is thrown away.
    @Test func aPluginCanPrintToTheErrorOutputOfCompose() throws {
        let root = testFolder.appendingPathComponent("noodle compose's-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = NoodlePaths(root: root)
        let compose = Tools.pluginDirectory(paths).appendingPathComponent("docker-compose")
        try FileManager.default.createDirectory(at: compose.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\nsh -c 'echo \"$1\" >&$\(ComposeErrors.variable)' sh \"$2\" 2>/dev/null\nexit 3\n".write(to: compose, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: compose.path)

        let process = Process(), errors = Pipe()
        process.executableURL = try ComposeErrors.linkTarget("docker-compose", paths: paths)
        process.arguments = ["compose", "two words"]
        process.standardError = errors
        try process.run()
        let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(text == "two words\n" && process.terminationStatus == 3)
        #expect(try ComposeErrors.linkTarget("docker-buildx", paths: paths).lastPathComponent == "docker-buildx")
    }

    @Test func onlyTheReasonIsPrintedAndOnce() throws {
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/awk")
        process.arguments = [ComposeErrors.filter]
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        let said = "docker-model 1.2.10: downloading\nModel pulled\n### 20%\r##### 100.0%\nError: No model x\nUsage:\n  model pull MODEL\n\nFlags:\n  -h\n\nNo model x\n"
        try input.fileHandleForWriting.write(contentsOf: Data(said.utf8))
        try input.fileHandleForWriting.close()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(text == "\r\nNo model x\r\n")
    }

    @Test func onlyCommandsWhoseOutputComposeDropsAreMoved() {
        #expect(ComposeErrors.applies(to: ["pull", "ai/x"]) && ComposeErrors.applies(to: ["configure", "ai/x"]))
        // Typed by a person: `docker model pull`. Read by Compose: ls and status.
        for arguments in [["model", "pull", "ai/x"], ["ls", "--json"], ["status", "--json"], []] { #expect(!ComposeErrors.applies(to: arguments)) }
    }
}
