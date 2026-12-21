import Foundation
import Testing
@testable import NoodleRunners

@Suite struct WorkflowMockTests {
    static let yaml = """
    on:
      push:
      workflow_dispatch:
        inputs:
          environment:
            type: string
    jobs:
      build:
        runs-on: ubuntu-latest
        services:
          db:
            image: postgres:17 # the real one
        steps:
          - uses: actions/checkout@v5
          - id: version
            run: echo "tag=$(git describe)" >> "$GITHUB_OUTPUT"
          - name: Test
            run: make test
            env:
              API_KEY: ${{ secrets.API_KEY }}
              REGION: ${{ vars.REGION }}
          - uses: actions/upload-artifact@v4
            with:
              name: dist
          - name: Deploy
            if: github.ref == 'refs/heads/main'
            run: npm publish --tag ${{ inputs.environment }}
            env:
              NPM_TOKEN: ${{ secrets.NPM_TOKEN }}
      ios:
        runs-on: macos-latest
        steps:
          - run: xcodebuild test
    """

    @Test func findsEveryNameTheWorkflowReads() {
        let names = WorkflowNames.find(yaml: Self.yaml)
        #expect(names == WorkflowNames(secrets: ["API_KEY", "NPM_TOKEN"], vars: ["REGION"], inputs: ["environment"]))
        #expect(WorkflowNames.scan("x: ${{ github.event.inputs.tag }} my_secrets.no", after: "inputs.") == ["tag"])
        #expect(WorkflowNames.scan("my_secrets.no", after: "secrets.").isEmpty)
    }

    @Test func stepsCarryTheirLinesAndMatchByIdNameOrAction() throws {
        let steps = WorkflowSteps.steps(yaml: Self.yaml)
        #expect(steps.map(\.label) == ["actions/checkout@v5", "echo \"tag=$(git describe)\" >> \"$GITHUB_OUTPUT\"", "Test",
                                       "actions/upload-artifact@v4", "Deploy", "xcodebuild test"])
        let upload = try #require(steps.first { $0.uses?.hasPrefix("actions/upload") == true })
        #expect(upload.matches("actions/upload-artifact") && upload.matches("ACTIONS/UPLOAD-ARTIFACT@v4"))
        #expect(steps[1].matches("version") && steps[2].matches("test") && !steps[2].matches("tes"))
        #expect(upload.lines.count == 3)
        #expect(steps[4].condition == "github.ref == 'refs/heads/main'")
    }

    @Test func parsesAMockFile() throws {
        let mocks = try WorkflowMocks.parse("""
        event: ".noodle/events/push.json"
        secrets:
          API_KEY: "fake-api-key"
        vars: {}
        steps:
          - match: version
            outputs:
              tag: v0.0.0-local
          - match: Deploy
            skip: true
            why: publishes
          - match: Test
            run: echo ok
            exit: 3
        services:
          db: postgres:17-alpine
        """)
        #expect(mocks.event == ".noodle/events/push.json" && mocks.secrets == ["API_KEY": "fake-api-key"] && mocks.vars.isEmpty)
        #expect(mocks.steps == [.init(match: "version", outputs: ["tag": "v0.0.0-local"]), .init(match: "Deploy", skip: true, why: "publishes"),
                                .init(match: "Test", run: "echo ok", exit: 3)])
        #expect(mocks.services == ["db": "postgres:17-alpine"])
    }

    @Test func rejectsMockFilesThatSayTwoThings() {
        #expect(throws: WorkflowMocks.ParseError.self) { try WorkflowMocks.parse("steps:\n  - match: a\n    skip: true\n    run: x\n") }
        #expect(throws: WorkflowMocks.ParseError.self) { try WorkflowMocks.parse("steps:\n  - skip: true\n") }
        #expect(throws: WorkflowMocks.ParseError.self) { try WorkflowMocks.parse("steps:\n  - match: a\n    exit: 300\n") }
        #expect(throws: WorkflowMocks.ParseError.self) { try WorkflowMocks.parse("secrets: [a]\n") }
    }

    @Test func planReportsMissingNamesAndUnmatchedMocksBeforeRunning() {
        var mocks = WorkflowMocks()
        mocks.secrets = ["API_KEY": "fake"]
        mocks.steps = [.init(match: "nope", skip: true)]
        let plan = WorkflowMockPlan.make(yaml: Self.yaml, mocks: mocks)
        #expect(plan.problems == ["secrets.NPM_TOKEN has no fake value in the mock file", "vars.REGION has no fake value in the mock file",
                                  "inputs.environment has no fake value in the mock file", "the mock for nope matches no step"])
    }

    @Test func planMarksEachStepAndWritesStandIns() throws {
        var mocks = WorkflowMocks()
        mocks.secrets = ["API_KEY": "fake", "NPM_TOKEN": "fake"]; mocks.vars = ["REGION": "fake"]; mocks.inputs = ["environment": "fake"]
        mocks.steps = [.init(match: "version", outputs: ["tag": "v0"]), .init(match: "Deploy", skip: true, why: "publishes")]
        mocks.services = ["db": "postgres:17-alpine"]
        let plan = WorkflowMockPlan.make(yaml: Self.yaml, mocks: mocks, job: "build")
        #expect(plan.problems.isEmpty)
        #expect(plan.lines.map(\.mark) == [.real, .mocked, .real, .real, .skipped])
        #expect(plan.lines.last?.text == "skipped build / Deploy (publishes)")
        #expect(plan.yaml.contains("""
              - name: "[mocked] echo \\"tag=$(git describe)\\" >> \\"$GITHUB_OUTPUT\\""
                id: "version"
                shell: bash
                run: |
                  echo 'tag=v0' >> "$GITHUB_OUTPUT"
        """))
        #expect(plan.yaml.contains("""
              - name: "[skipped] Deploy"
                if: github.ref == 'refs/heads/main'
                env:
                  NPM_TOKEN: ${{ secrets.NPM_TOKEN }}
                shell: bash
                run: |
                  echo 'Skipped on this Mac: publishes'
          ios:
        """))
        #expect(plan.yaml.contains("        image: \"postgres:17-alpine\" # the real one"))
        #expect(!plan.yaml.contains("npm publish"))
        // The rewritten workflow still reads as one, with the same steps in the same places.
        #expect(WorkflowSteps.steps(yaml: plan.yaml).count == WorkflowSteps.steps(yaml: Self.yaml).count)
    }

    @Test func starterFileCoversEveryNameAndSkipsOutsideSteps() throws {
        let text = WorkflowMockStarter.file(yaml: Self.yaml, workflow: ".github/workflows/ci.yml")
        let mocks = try WorkflowMocks.parse(text)
        #expect(mocks.event == ".noodle/events/push.json")
        #expect(mocks.secrets == ["API_KEY": "fake-api-key", "NPM_TOKEN": "fake-npm-token"] && mocks.vars == ["REGION": "fake-region"])
        #expect(mocks.steps.map(\.match) == ["actions/upload-artifact@v4", "Deploy"] && mocks.steps.allSatisfy(\.skip))
        #expect(text.contains("# db: \"image:tag\""))
        // The starter alone is enough for the first run.
        #expect(WorkflowMockPlan.make(yaml: Self.yaml, mocks: mocks).problems.isEmpty)
    }

    @Test func samplePayloadsAndEvents() throws {
        #expect(WorkflowMockStarter.events(yaml: Self.yaml) == ["push", "workflow_dispatch"])
        let text = WorkflowMockStarter.payload(event: "workflow_dispatch", inputs: ["environment"])
        let payload = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        #expect((payload["inputs"] as? [String: String]) == ["environment": "fake-environment"])
    }

    @Test func localRunKeepsValuesOutOfArgumentsAndSkipsMacJobs() {
        let files = WorkflowLocalRun.Files(folder: "/private/run")
        let args = WorkflowLocalRun.arguments(files: files, repo: "/repo", event: "push", payload: "/repo/.noodle/events/push.json", job: "build")
        #expect(args.prefix(5) == ["push", "--directory", "/repo", "--workflows", "/private/run/workflow.yml"])
        // The checkout is copied, never mounted, and workflow-set host access is refused.
        #expect(!args.contains("--bind") && !args.contains("-b"))
        #expect(args.contains("restrict") && args.contains("--use-gitignore"))
        #expect(args.contains("--container-daemon-socket") && args.contains("/private/run/secrets") && args.contains("/private/run/env"))
        #expect(args.suffix(4) == ["--eventpath", "/repo/.noodle/events/push.json", "--job", "build"])
        #expect(!args.contains { $0.contains("fake") })
        #expect(WorkflowLocalRun.dotenv(["B": "two\nlines", "A": "say \"hi\""]) == "A=\"say \\\"hi\\\"\"\nB=\"two\\nlines\"\n")
        #expect(WorkflowLocalRun.unsupportedJobs(yaml: Self.yaml) == ["ios"])
    }

    @Test func mockFileLivesBesideTheRepo() {
        #expect(WorkflowMocks.path(forWorkflow: ".github/workflows/ci.yml") == ".noodle/mocks/ci.yml")
        #expect(WorkflowMocks.path(forWorkflow: ".github/workflows/ci.yaml") == ".noodle/mocks/ci.yaml")
    }
}
