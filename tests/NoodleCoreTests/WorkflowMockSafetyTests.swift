import Foundation
import Testing
@testable import NoodleRunners

/// What stops a local run before it starts, and what a stand-in keeps of the step it replaces.
@Suite struct WorkflowMockSafetyTests {
    func job(_ body: String) -> String { "on: push\njobs:\n  a:\n    runs-on: ubuntu-latest\n" + body + "    steps:\n      - run: make\n" }

    @Test func refusesContainersThatReachThisMac() {
        let volumes = job("    container:\n      image: node:22\n      volumes:\n        - /Users:/host\n")
        #expect(WorkflowMockPlan.make(yaml: volumes, mocks: .init()).problems == ["job a mounts volumes into its container, which could reach files on this Mac"])
        let privileged = job("    services:\n      db:\n        image: postgres:17\n        options: --privileged\n")
        #expect(WorkflowMockPlan.make(yaml: privileged, mocks: .init()).problems == ["job a gives service db --privileged, which could reach this Mac"])
        let mount = job("    container:\n      image: node:22\n      options: -v/Users:/host --cpus 1\n")
        #expect(WorkflowMockPlan.make(yaml: mount, mocks: .init()).problems.count == 1)
        let host = job("    container:\n      image: node:22\n      options: --network host\n")
        #expect(WorkflowMockPlan.make(yaml: host, mocks: .init()).problems.count == 1)
        let harmless = job("    services:\n      db:\n        image: postgres:17\n        options: --health-cmd pg_isready --health-interval 10s\n")
        #expect(WorkflowMockPlan.make(yaml: harmless, mocks: .init()).problems.isEmpty)
    }

    @Test func optionsOnLaterLinesAreStillChecked() {
        let multiline = job("    container:\n      image: node:22\n      options: |\n        --cpus 1\n        --privileged\n")
        #expect(WorkflowMockPlan.make(yaml: multiline, mocks: .init()).problems.count == 1)
    }

    @Test func aMockWithANewlineInItsReasonOrOutputIsRefused() {
        #expect(throws: WorkflowMocks.ParseError.self) { try WorkflowMocks.parse("steps:\n  - match: a\n    skip: true\n    why: \"x\\nbad: 1\"\n") }
        #expect(throws: WorkflowMocks.ParseError.self) { try WorkflowMocks.parse("steps:\n  - match: a\n    outputs:\n      k: \"v\\nbad: 1\"\n") }
    }

    @Test func refusesAJobWhoseStepsItCannotMap() {
        // A bare `-` puts the step's first key on the next line; the line scan cannot find that step.
        let bare = "on: push\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      -\n        run: npm publish\n      - run: make\n"
        let plan = WorkflowMockPlan.make(yaml: bare, mocks: .init())
        #expect(plan.problems == ["cannot map the steps of job a. Put each step's first key on its `-` line."])
    }

    @Test func crlfFilesAreReadAndWrittenWithTheirLineEnds() throws {
        let crlf = "on: push\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - name: Build\n        run: make\n"
            .replacingOccurrences(of: "\n", with: "\r\n")
        #expect(WorkflowSteps.steps(yaml: crlf).map(\.label) == ["Build"])
        var mocks = WorkflowMocks()
        mocks.steps = [.init(match: "Build", skip: true)]
        let plan = WorkflowMockPlan.make(yaml: crlf, mocks: mocks)
        #expect(plan.problems.isEmpty && plan.lines.map(\.mark) == [.skipped])
        #expect(plan.yaml.contains("\r\n") && !plan.yaml.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
        let timeout = try #require(WorkflowSuggest.suggestions(yaml: crlf, file: "a.yml").first { $0.kind == .timeout })
        #expect(timeout.after.contains("    runs-on: ubuntu-latest\r\n    timeout-minutes: 30\r\n"))
        #expect(timeout.diff.components(separatedBy: "\n").filter { $0.hasPrefix("+") && !$0.hasPrefix("+++") }.count == 1)
    }

    @Test func noReadOnlyPermissionsForWorkflowsThatNeedMore() {
        let needsMore = [
            "      - uses: aws-actions/configure-aws-credentials@v4\n",
            "      - uses: docker/build-push-action@v6\n",
            "      - uses: github/codeql-action/analyze@v3\n",
            "      - uses: actions/attest-build-provenance@v2\n",
            "      - run: gh api repos/x/y/dispatches\n",
            "      - run: npm publish\n",
        ]
        for step in needsMore {
            let yaml = job("") + step
            #expect(!WorkflowSuggest.suggestions(yaml: yaml, file: "a.yml").contains { $0.kind == .permissions }, "\(step)")
        }
        #expect(WorkflowSuggest.suggestions(yaml: job(""), file: "a.yml").contains { $0.kind == .permissions })
    }

    @Test func standInKeepsEnvWorkingDirectoryAndContinueOnError() {
        let yaml = """
        on: push
        jobs:
          a:
            runs-on: ubuntu-latest
            steps:
              - name: Upload
                if: always()
                working-directory: web
                continue-on-error: true
                env:
                  TOKEN: ${{ secrets.TOKEN }}
                run: ./upload.sh
        """
        var mocks = WorkflowMocks()
        mocks.secrets = ["TOKEN": "fake"]
        mocks.steps = [.init(match: "Upload", run: "echo uploaded")]
        let plan = WorkflowMockPlan.make(yaml: yaml, mocks: mocks)
        #expect(plan.problems.isEmpty)
        #expect(plan.yaml.hasSuffix("""
              - name: "[mocked] Upload"
                if: always()
                env:
                  TOKEN: ${{ secrets.TOKEN }}
                working-directory: web
                continue-on-error: true
                shell: bash
                run: |
                  echo uploaded
        """))
        #expect(WorkflowSteps.steps(yaml: plan.yaml).first?.name == "[mocked] Upload")
    }

    @Test func refusesEditsThatDropJobsOrUsedAnchors() {
        let before = "on: push\njobs:\n  a:\n    runs-on: ubuntu-latest\n"
        #expect(WorkflowSuggest.refusal(before: before, after: before + "    timeout-minutes: 30\n") == nil)
        #expect(WorkflowSuggest.refusal(before: before, after: "on: push\njobs:\n  b:\n    runs-on: x\n") != nil)
        #expect(WorkflowSuggest.refusal(before: before, after: "jobs: [") != nil)
        #expect(WorkflowSuggest.names(in: "env: &shared\n  A: 1\nother: *shared\nx: a&b", marker: "&") == ["shared"])
    }
}
