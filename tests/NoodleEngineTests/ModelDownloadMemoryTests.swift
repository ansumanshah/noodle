import Foundation
import Testing
@testable import NoodleCLI
import NoodleCore
import NoodleModels

/// A download once held every byte it received until it ended: 4.8 GB for a 5.7 GB model.
@Suite(.serialized) struct ModelDownloadMemoryTests {
    private let megabytes = 600

    /// The most this process grew while `work` ran, sampled from another thread.
    private func growth(during work: () throws -> Void) rethrows -> Int64 {
        let own = getpid(), before = Int64(ProcessMemory.footprint(own) ?? 0)
        let peak = Peak(), sampler = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        sampler.schedule(deadline: .now(), repeating: .milliseconds(5))
        sampler.setEventHandler { peak.note(Int64(ProcessMemory.footprint(own) ?? 0)) }
        sampler.resume()
        defer { sampler.cancel() }
        try work()
        peak.note(Int64(ProcessMemory.footprint(own) ?? 0))
        return peak.value - before
    }

    /// Other tests run in this process and their memory counts too. A kept download grows it every time, so the best of three decides.
    @Test func aLargeDownloadIsNotKeptInMemory() throws {
        var least = Int64.max
        for _ in 0..<3 where least >= 200 << 20 { least = min(least, try growthOfOneDownload()) }
        #expect(least < 200 << 20, "grew by at least \(least >> 20) MB each time while copying \(megabytes) MB")
    }

    private func growthOfOneDownload() throws -> Int64 {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-download-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        try #require(fd >= 0)
        defer { close(fd) }
        let source = Process(), pipe = Pipe()
        source.executableURL = URL(fileURLWithPath: "/bin/dd")
        source.arguments = ["if=/dev/zero", "bs=1m", "count=\(megabytes)"]
        source.standardOutput = pipe
        source.standardError = FileHandle.nullDevice
        try source.run()
        let grown = try growth { try ModelStore.copy(pipe.fileHandleForReading, to: fd) }
        source.waitUntilExit()
        var info = stat()
        #expect(fstat(fd, &info) == 0 && info.st_size == off_t(megabytes) << 20)
        return grown
    }
}

private final class Peak: @unchecked Sendable {
    private let lock = NSLock()
    private var highest: Int64 = 0
    var value: Int64 { lock.withLock { highest } }
    func note(_ bytes: Int64) { lock.withLock { highest = max(highest, bytes) } }
}
