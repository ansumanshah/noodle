import Foundation
import Testing
@testable import NoodleRunners

@Suite struct WorkflowSuggestTests {
    static let yaml = """
    # CI for the web app
    name: ci
    on:
      pull_request:
      push:
        branches: [main]

    # Every job below
    jobs:
      test:
        runs-on: ubuntu-latest # fast enough
        steps:
          - uses: actions/checkout@v5
          - uses: actions/setup-node@v4
            with:
              node-version: 22
          - run: npm ci
          - run: npm test
      lint:
        runs-on: [self-hosted, noodle]
        timeout-minutes: 10
        steps:
        - run: echo lint
    """

    func suggestion(_ kind: WorkflowSuggestion.Kind, job: String? = nil, in yaml: String = yaml) throws -> WorkflowSuggestion {
        try #require(WorkflowSuggest.suggestions(yaml: yaml, file: "ci.yml").first { $0.kind == kind && $0.job == job })
    }

    /// The lines the edit removed; every other line, comments included, is kept as it was.
    func removed(_ s: WorkflowSuggestion) -> [String] {
        LineDiff.ops(s.before.components(separatedBy: "\n"), s.after.components(separatedBy: "\n")).compactMap {
            if case .removed(let line) = $0 { return line }
            return nil
        }
    }

    @Test func movesAHostedJobToThisMacAndKeepsTheComment() throws {
        let s = try suggestion(.runHere, job: "test")
        #expect(s.after.contains("    runs-on: [self-hosted, noodle] # fast enough\n"))
        #expect(!s.after.contains("ubuntu-latest"))
        #expect(s.id == "ci.yml:run-here:test")
        #expect(removed(s) == ["    runs-on: ubuntu-latest # fast enough"])
    }

    @Test func fallbackUsesTheRepoVariableAndTheJobsOwnHostedRunner() throws {
        let moved = try suggestion(.fallback, job: "test")
        #expect(moved.after.contains(
            "runs-on: ${{ vars.NOODLE_RUNNERS == 'off' && 'ubuntu-latest' || fromJSON('[\"self-hosted\",\"noodle\"]') }} # fast enough"))
        let ready = try suggestion(.fallback, job: "lint")
        #expect(ready.after.contains("runs-on: ${{ vars.NOODLE_RUNNERS == 'off' && 'ubuntu-latest' || fromJSON('[\"self-hosted\",\"noodle\"]') }}"))
        // The edited file reads back as a workflow, and the check no longer offers the move.
        #expect(WorkflowSuggest.suggestions(yaml: moved.after, file: "ci.yml").allSatisfy { $0.kind != .runHere && $0.kind != .fallback || $0.job != "test" })
    }

    @Test func timeoutGoesBelowRunsOnOnlyWhereMissing() throws {
        let s = try suggestion(.timeout, job: "test")
        #expect(s.after.contains("    runs-on: ubuntu-latest # fast enough\n    timeout-minutes: 30\n    steps:"))
        #expect(WorkflowSuggest.suggestions(yaml: Self.yaml, file: "ci.yml").first { $0.kind == .timeout && $0.job == "lint" } == nil)
    }

    @Test func concurrencyAndPermissionsGoAboveJobsAndItsComment() throws {
        let c = try suggestion(.concurrency)
        #expect(c.after.contains("\nconcurrency:\n  group: ${{ github.workflow }}-${{ github.event.pull_request.number || github.ref }}\n"
            + "  cancel-in-progress: ${{ github.event_name == 'pull_request' }}\n\n# Every job below\njobs:"))
        let p = try suggestion(.permissions)
        #expect(p.after.contains("\npermissions:\n  contents: read\n\n# Every job below\njobs:"))
        #expect(removed(p).isEmpty && removed(c).isEmpty)
    }

    @Test func noPermissionsSuggestionWhenAStepPushes() {
        let pushes = Self.yaml.replacingOccurrences(of: "npm test", with: "git push origin main")
        #expect(!WorkflowSuggest.suggestions(yaml: pushes, file: "ci.yml").contains { $0.kind == .permissions })
    }

    @Test func noConcurrencyWithoutPullRequests() {
        let onPush = "on: push\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - run: make\n"
        #expect(!WorkflowSuggest.suggestions(yaml: onPush, file: "a.yml").contains { $0.kind == .concurrency })
    }

    @Test func cacheGoesIntoTheExistingWithBlock() throws {
        let s = try suggestion(.cache, job: "test")
        #expect(s.after.contains("      - uses: actions/setup-node@v4\n        with:\n          cache: npm\n          node-version: 22\n"))
    }

    @Test func cacheAddsAWithBlockWhenThereIsNone() throws {
        let yaml = "on: push\njobs:\n  py:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: actions/setup-python@v5\n      - run: pip install -r req.txt\n"
        let s = try suggestion(.cache, job: "py", in: yaml)
        #expect(s.after.contains("      - uses: actions/setup-python@v5\n        with:\n          cache: pip\n      - run: pip install"))
    }

    @Test func noCacheWhenSetAlreadyOrToolUnclear() {
        let set = Self.yaml.replacingOccurrences(of: "node-version: 22", with: "node-version: 22\n          cache: npm")
        #expect(!WorkflowSuggest.suggestions(yaml: set, file: "ci.yml").contains { $0.kind == .cache })
        let unclear = Self.yaml.replacingOccurrences(of: "npm ci", with: "make").replacingOccurrences(of: "npm test", with: "make test")
        #expect(!WorkflowSuggest.suggestions(yaml: unclear, file: "ci.yml").contains { $0.kind == .cache })
    }

    @Test func diffShowsOnlyTheChangeWithContext() throws {
        let diff = try suggestion(.timeout, job: "test").diff
        #expect(diff.hasPrefix("--- a/ci.yml\n+++ b/ci.yml\n@@ -10,4 +10,5 @@\n"))
        #expect(diff.components(separatedBy: "\n").filter { $0.hasPrefix("+") && !$0.hasPrefix("+++") } == ["+    timeout-minutes: 30"])
    }

    @Test func lineDiffOfEqualTextsIsEmpty() {
        #expect(LineDiff.unified(file: "a", before: "x\ny", after: "x\ny").isEmpty)
        #expect(LineDiff.unified(file: "a", before: "x\ny", after: "x\nz") == "--- a/a\n+++ b/a\n@@ -1,2 +1,2 @@\n x\n-y\n+z")
    }
}
