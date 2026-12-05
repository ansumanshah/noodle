import Foundation
import Testing
import NoodleCore
@testable import NoodleApp

@Suite @MainActor struct SetupLazyToolsTests {
    @Test func firstRunDownloadsOnlyDocker() async {
        let backend = ScriptedSetupBackend()
        let flow = SetupFlow(backend: backend)
        await flow.detectAll()
        #expect(flow.downloadsNow)
        #expect(!flow.terminalCommand.contains("--tools"))
        await flow.download()
        #expect(backend.allInstallArgs.first == ["tools", "install", "--no-link", "docker"])
        #expect(flow.stage == .done)
    }

    @Test func missingPluginsDoNotDownloadDuringSetup() async {
        let backend = ScriptedSetupBackend()
        backend.detection.tools = [SetupTool(name: "docker", path: "/fixture/docker"),
                                   SetupTool(name: "docker-compose", path: nil), SetupTool(name: "docker-buildx", path: nil)]
        let flow = SetupFlow(backend: backend)
        await flow.detectAll()
        #expect(!flow.downloadsNow)
        #expect(!backend.calls.contains("sizes"))
        #expect(flow.stage == .engine)
        #expect(!backend.calls.contains("install"))
    }

    @Test func versionProbeDoesNotInvokeAStubFoundOutsideTheCurrentConfig() throws {
        let root = try scratchDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = root.appendingPathComponent("noodle")
        try "#!/bin/sh\necho 'Docker Compose version v5.7.1'\n"
            .write(to: cli, atomically: true, encoding: .utf8)
        let stub = root.appendingPathComponent("docker-compose")
        try LazyToolPlugin.script("docker-compose", cli: cli, paths: NoodlePaths(root: root))
            .write(to: stub, atomically: true, encoding: .utf8)
        for file in [cli, stub] { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path) }
        #expect(SetupProbe.version(stub.path, ["version"]) == nil)
    }
}

@Suite @MainActor struct SetupStepOrderTests {
    private func flow(missing: Bool, engines: [SetupEngine] = []) async -> (SetupFlow, ScriptedSetupBackend) {
        let backend = ScriptedSetupBackend()
        backend.detection.tools = SetupPreview.tools(missing: missing ? ["docker"] : [])
        backend.detection.engines = engines
        let flow = SetupFlow(backend: backend)
        await flow.detectAll()
        return (flow, backend)
    }

    @Test func keepMyDefaultIsPreselectedEvenWithNoOtherEngine() async {
        #expect(SetupFlow(backend: ScriptedSetupBackend()).useDefault == false)
        let (flow, _) = await flow(missing: true)
        #expect(!flow.useDefault && !flow.lanOn)
    }

    @Test func engineThenToolsThenImportThenFirstContainer() async throws {
        let (flow, backend) = await flow(missing: true, engines: [SetupPreview.other])
        #expect(flow.steps.map(\.title) == ["Default Engine", "Docker Tools", "Import", "First Container"])
        #expect(flow.stage == .engine && flow.current == .engine)
        flow.continueFromEngine()
        #expect(flow.stage == .plan && flow.current == .tools)
        #expect(!backend.calls.contains("install"))
        flow.goBack()
        #expect(flow.stage == .engine)
        flow.continueFromEngine(); flow.continueFromTools()
        try await SetupChecks.until("import page") { flow.stage == .importChoice }
        #expect(backend.allInstallArgs == [["tools", "install", "--no-link", "docker"]])
        flow.goBack()
        #expect(flow.stage == .engine)
        flow.continueFromEngine()
        #expect(flow.stage == .importChoice)
        flow.continueFromImport()
        try await SetupChecks.until("done") { flow.stage == .done }
        #expect(backend.installArgs == ["setup", "--path", "--no-use"])
    }

    @Test func toolsPageIsSkippedWhenNothingIsMissing() async {
        let (flow, _) = await flow(missing: false)
        #expect(flow.stage == .engine && flow.toolsSkipped)
        #expect(flow.mark(.tools) == .done)
        flow.continueFromEngine()
        #expect(flow.stage == .install)
    }

    @Test func networkChoiceReachesTheSetupFlags() async {
        let (flow, backend) = await flow(missing: false)
        flow.lanOn = true
        #expect(flow.terminalCommand.hasSuffix("setup --path --no-use --lan"))
        await flow.install()
        #expect(backend.installArgs == ["setup", "--path", "--no-use", "--lan"])
    }
}
