import Foundation
import Testing
@testable import NoodleVM

@Suite struct StartRetryTests {
    private let invalid = NSError(domain: "VZErrorDomain", code: 2, userInfo: [NSLocalizedDescriptionKey: "The storage device attachment is invalid."])

    final class Counter: @unchecked Sendable {
        private let lock = NSLock(); private var n = 0
        func next() -> Int { lock.lock(); defer { lock.unlock() }; n += 1; return n }
        var value: Int { lock.lock(); defer { lock.unlock() }; return n }
    }

    @Test func recoversWhenDiskIsReleased() async throws {
        let calls = Counter(), seen = Counter()
        try await StartRetry().run(sleep: { _ in }, record: { _ in _ = seen.next() }, body: {
            if calls.next() < 4 { throw invalid }
        })
        #expect(calls.value == 4)
        #expect(seen.value == 3)
    }

    @Test func otherErrorsFailImmediately() async {
        let calls = Counter()
        do {
            try await StartRetry().run(sleep: { _ in }, body: { _ = calls.next(); throw VMError.missingAsset("kernel") })
            Issue.record("must throw")
        } catch { #expect("\(error)".contains("kernel")) }
        #expect(calls.value == 1)
    }

    /// Time only moves when the policy sleeps, so a loaded Mac cannot change the attempt count.
    final class FakeTime: @unchecked Sendable {
        private let lock = NSLock(); private var offset = Duration.zero; private let base = ContinuousClock.now
        var now: ContinuousClock.Instant { lock.lock(); defer { lock.unlock() }; return base + offset }
        func advance(_ d: Duration) { lock.lock(); offset += d; lock.unlock() }
    }

    @Test func giveUpKeepsEveryAttemptAsEvidence() async {
        let calls = Counter(), time = FakeTime()
        let policy = StartRetry(maxElapsed: .seconds(3), firstDelay: .milliseconds(10), maxDelay: .milliseconds(20))
        do {
            try await policy.run(now: { time.now }, sleep: { time.advance($0) }, body: { _ = calls.next(); throw invalid })
            Issue.record("must throw")
        } catch {
            let text = "\(error)"
            #expect(text.contains("stayed in use"))
            #expect(text.contains("#1 at 0 ms"))
            #expect(text.contains("#151 at 2990 ms"))
            #expect(text.contains("storage device attachment is invalid"))
        }
        #expect(calls.value == 151)
    }

    @Test func laterNonRetryableErrorMentionsEarlierAttachmentFailure() async {
        let calls = Counter()
        do {
            try await StartRetry().run(sleep: { _ in }, body: {
                if calls.next() == 1 { throw invalid }
                throw VMError.invalidConfiguration("kernel unreadable")
            })
            Issue.record("must throw")
        } catch {
            let text = "\(error)"
            #expect(text.contains("kernel unreadable"))
            #expect(text.contains("attachment is invalid"))
        }
    }
}
