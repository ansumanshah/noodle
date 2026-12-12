import Foundation
import Testing
@testable import NoodleCore
@testable import NoodleRunners

/// Conditional-request cache and job-list paging, on the same stubbed GitHub session as `RunnersAPITests`.
extension RunnersAPITests {
    @Test func anUnchangedListCostsOnlyA304AndAChangedOneReplacesTheCache() async throws {
        nonisolated(unsafe) var tag = "a", runs = #"{"workflow_runs":[{"id":7,"status":"queued"}]}"#
        let api = stubbedAPI { r in
            let url = r.urlString
            guard url.contains("status=queued") else {
                if url.contains("/actions/runs?") { return (r.value(forHTTPHeaderField: "If-None-Match") == "e" ? 304 : 200, ["ETag": "e"], #"{"workflow_runs":[]}"#) }
                return (200, [:], #"{"total_count":1,"jobs":[{"id":1,"status":"queued","labels":["noodle"]}]}"#)
            }
            if r.value(forHTTPHeaderField: "If-None-Match") == tag { return (304, ["ETag": tag], "") }
            return (200, ["ETag": tag], runs)
        }
        #expect(try await api.queuedJobs("o/r").map(\.id) == [1])
        #expect(RunnersStub.seen.allSatisfy { $0.value(forHTTPHeaderField: "If-None-Match") == nil })
        RunnersStub.seen = []
        #expect(try await api.queuedJobs("o/r").map(\.id) == [1])  // the 304 reuses the cached run list
        let lists = RunnersStub.seen.filter { $0.urlString.contains("/actions/runs?") }
        #expect(lists.count == 4 && lists.allSatisfy { $0.value(forHTTPHeaderField: "If-None-Match") != nil })
        tag = "b"; runs = #"{"workflow_runs":[]}"#
        #expect(try await api.queuedJobs("o/r").isEmpty)  // a new ETag replaces the list
        RunnersStub.seen = []
        #expect(try await api.queuedJobs("o/r").isEmpty)
        #expect(RunnersStub.seen.first { $0.urlString.contains("status=queued") }?.value(forHTTPHeaderField: "If-None-Match") == "b")
    }

    @Test func anIdleTickWithUnchangedListsCostsOnly304s() async throws {
        nonisolated(unsafe) var codes: [Int] = []
        let api = stubbedAPI { r in
            let body = r.urlPath.hasSuffix("/runners") ? #"{"runners":[{"name":"noodle-linux-a","status":"online","busy":false}]}"# : #"{"workflow_runs":[]}"#
            let code = r.value(forHTTPHeaderField: "If-None-Match") == "e" ? 304 : 200
            codes.append(code)
            return (code, ["ETag": "e"], body)
        }
        for _ in 0..<2 { _ = try await api.queuedJobs("o/r"); _ = try await api.idleRunnerNames("o/r") }
        // The runners list is never conditional: its busy flag must be fresh.
        #expect(codes == [200, 200, 200, 200, 200, 304, 304, 304, 304, 200])
        #expect(RunnersStub.seen.filter { $0.urlPath.hasSuffix("/runners") }.allSatisfy { $0.value(forHTTPHeaderField: "If-None-Match") == nil })
        // Forgetting the sign-in or the repo drops the cached lists: the next ask is a full one.
        api.clearCaches(); codes = []
        _ = try await api.queuedJobs("o/r")
        #expect(codes == [200, 200, 200, 200])
        api.keepCaches(repos: ["o/other"]); codes = []
        _ = try await api.queuedJobs("o/r")
        #expect(codes == [200, 200, 200, 200])
        api.keepCaches(repos: ["o/r"]); codes = []
        _ = try await api.queuedJobs("o/r")
        #expect(codes == [304, 304, 304, 304])
    }

    @Test func aRunsJobsAreReusedUntilItChangesOrAMinutePasses() async throws {
        nonisolated(unsafe) var updated: String? = "T1"
        let api = stubbedAPI { r in
            let url = r.urlString
            if url.contains("status=queued") {
                let run = updated.map { #"{"id":7,"status":"queued","updated_at":"\#($0)"}"# } ?? ""
                return (200, [:], #"{"workflow_runs":["# + run + "]}")
            }
            if url.contains("/actions/runs?") { return (200, [:], #"{"workflow_runs":[]}"#) }
            return (200, [:], #"{"total_count":1,"jobs":[{"id":1,"status":"queued","labels":["noodle"]}]}"#)
        }
        func jobAsks(at now: TimeInterval) async throws -> Int {
            RunnersStub.seen = []
            #expect(try await api.queuedJobs("o/r", now: now).map(\.id) == [1])
            return RunnersStub.seen.filter { $0.urlPath.contains("/jobs") }.count
        }
        #expect(try await jobAsks(at: 0) == 1)
        #expect(try await jobAsks(at: 10) == 0)  // same status and updated_at: reused
        updated = "T2"
        #expect(try await jobAsks(at: 20) == 1)  // changed: asked again
        #expect(try await jobAsks(at: 20 + GitHubRunnersAPI.jobsReuse) == 1)  // too old: asked again
        updated = nil
        _ = try await api.queuedJobs("o/r", now: 100)
        #expect(api.etags.runJobs("o/r").isEmpty)  // a run no longer listed is dropped
    }

    /// A `needs` job queues inside an in-progress run without GitHub bumping the run's updated_at.
    @Test func aJobQueuedInsideAnUnchangedRunIsSeenWithinTheShortCap() async throws {
        nonisolated(unsafe) var second = "pending"
        nonisolated(unsafe) var first = "in_progress"
        let api = stubbedAPI { r in
            let url = r.urlString
            if url.contains("status=in_progress") {
                return (200, [:], #"{"workflow_runs":[{"id":7,"status":"in_progress","updated_at":"T1"}]}"#)
            }
            if url.contains("/actions/runs?") { return (200, [:], #"{"workflow_runs":[]}"#) }
            return (200, [:], #"{"total_count":2,"jobs":[{"id":1,"status":"\#(first)","labels":["noodle"]},"#
                + #"{"id":2,"status":"\#(second)","labels":["noodle"]}]}"#)
        }
        func queued(at now: TimeInterval) async throws -> [Int] { try await api.queuedJobs("o/r", now: now).map(\.id) }
        #expect(try await queued(at: 0).isEmpty)
        second = "queued"  // build finished, test queued; updated_at unchanged
        #expect(try await queued(at: 10).isEmpty)  // reused: at most the short cap late
        #expect(try await queued(at: GitHubRunnersAPI.jobsReuseUnsettled) == [2])
        // Every job settled: the list is kept for the long cap.
        first = "completed"; second = "completed"
        #expect(try await queued(at: 100).isEmpty)
        second = "queued"
        #expect(try await queued(at: 100 + GitHubRunnersAPI.jobsReuseUnsettled).isEmpty)
        #expect(try await queued(at: 100 + GitHubRunnersAPI.jobsReuse) == [2])
    }
}
