import Foundation
import Testing
@testable import NoodleRunners

@Suite struct GitHubLogTests {
    @Test func jumpsToErrorBeforeCleanupEvenInSameSecond() throws {
        let start = "2026-01-01T00:00:01Z", end = "2026-01-01T00:00:05Z"
        let step = try #require(GitHubStep(["name": "Build", "number": 5, "conclusion": "failure",
                                            "started_at": start, "completed_at": end]))
        let skipped = try #require(GitHubStep(["name": "Skip", "number": 8, "status": "completed", "conclusion": "skipped"]))
        let log = GitHubJobLog("\u{feff}\(start) 🧪\r\n2026-01-01T00:00:05.1000000Z ##[error]Failed\r\n\(end) Clean", steps: [step, skipped])
        #expect(log.offsets[5] == 3)
        #expect(log.failure == 3)
        #expect(log.offsets[8] == nil)
        #expect(log.text == "🧪\n##[error]Failed\nClean\n")
    }

    @Test func aLongLogKeepsItsEndFromAWholeLine() {
        func tail(_ text: String) -> (String, Bool) {
            var tail = LogTail(limit: 10)
            for byte in text.utf8 { tail.append(byte) }
            let kept = tail.finish()
            return (kept, tail.isCut)
        }
        #expect(tail("one\ntwo") == ("one\ntwo", false))
        #expect(tail("123456789\n") == ("123456789\n", false))
        #expect(tail("first line\nsecond\nend") == ("end", true))
        #expect(tail(String(repeating: "long line\n", count: 9) + "é end\n") == ("é end\n", true))
    }

    @Test func onlyApprovedLogRedirectsWithoutCredentials() throws {
        let from = URL(string: "https://api.github.com/repos/o/r/actions/jobs/1/logs")
        let safe = URL(string: "https://example.blob.core.windows.net/log")
        let clean = try #require(GitHubLogRedirect.download(from: from, to: safe))
        #expect(clean.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(!clean.httpShouldHandleCookies)
        for unsafe in ["http://api.github.com/log", "https://evil.example", "https://blob.core.windows.net.invalid/",
                       "https://api.github.com:1234/log", "https://user@api.github.com/log"] {
            #expect(GitHubLogRedirect.download(from: from, to: URL(string: unsafe)) == nil)
        }
    }
}
