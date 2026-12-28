import Foundation
import Testing

// MARK: - Tags

extension Tag {
    /// Spawns processes, binds sockets or waits on real timers. Fast run: `swift test --package-path app --skip-tag slow`.
    @Tag static var slow: Self
}

// MARK: - Scratch paths

/// Where tests put their files, instead of the user's temp folder. One per test process: it goes away when the process
/// ends, and a run that was killed leaves its own to the next one. Short, because unix socket paths end at 104 bytes.
let testFolder: URL = {
    let parent = URL(fileURLWithPath: "/tmp"), prefix = "noodle-test."
    for name in (try? FileManager.default.contentsOfDirectory(atPath: "/tmp")) ?? [] where name.hasPrefix(prefix) {
        guard let pid = pid_t(name.dropFirst(prefix.count)), kill(pid, 0) == -1, errno == ESRCH else { continue }
        try? FileManager.default.removeItem(at: parent.appendingPathComponent(name))
    }
    let folder = parent.appendingPathComponent(prefix + String(getpid()), isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    atexit { try? FileManager.default.removeItem(at: testFolder) }
    return folder
}()

/// A fresh, unused path in testFolder. Nothing is created.
func scratchPath(_ name: String = "scratch") -> URL {
    testFolder.appendingPathComponent("noodle-\(name)-\(UUID().uuidString.prefix(8))")
}

/// A fresh, created directory in testFolder.
func scratchDir(_ name: String = "scratch") throws -> URL {
    let url = scratchPath(name)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

// MARK: - Waiting

/// Runs on the caller's actor, so main-actor conditions work. Polls until `condition` holds or `timeout` passes. Returns whether it held, so callers `#expect` or `#require` it.
@discardableResult
func waitUntil(timeout: Duration = .seconds(10), poll: Duration = .milliseconds(10), isolation: isolated (any Actor)? = #isolation,
               _ condition: () async throws -> Bool) async throws -> Bool {
    let deadline = ContinuousClock.now + timeout
    while try await !condition() {
        if ContinuousClock.now >= deadline { return false }
        try await Task.sleep(for: poll)
    }
    return true
}

/// Waits like `waitUntil` and ends the test when it takes too long, so a broken feature fails instead of hanging the run.
func reached(isolation: isolated (any Actor)? = #isolation, at location: SourceLocation = #_sourceLocation, _ condition: () async throws -> Bool) async throws {
    let held = try await waitUntil(timeout: .seconds(30), poll: .milliseconds(2), condition)
    try #require(held, "waited 30 seconds for this", sourceLocation: location)
}
