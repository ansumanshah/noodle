import Foundation
import Testing
@testable import NoodleCore
@testable import NoodleEngine
@testable import NoodleVM

@Suite struct FinderSettingsAndListingTests {
    @Test func showInFinderIsOffUntilTurnedOnAndLeavesOtherSettingsAlone() throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        try paths.ensureDirectories()
        #expect(VMSettings.defaults().showInFinder == nil)
        try Data(#"{"cpus":3,"memory_mib":2048,"approved_directories":[],"host_loopback":false}"#.utf8).write(to: paths.settingsFile)
        try VMSettings.setShowInFinder(true, paths: paths)
        var loaded = VMSettings.load(paths: paths, environment: [:])
        #expect(loaded.showInFinder == true && loaded.cpus == 3 && !loaded.hostLoopback)
        #expect(VMSettings.defaults().keepingFileManagedValues(from: loaded).showInFinder == true)
        try VMSettings.setShowInFinder(false, paths: paths)
        loaded = VMSettings.load(paths: paths, environment: [:])
        #expect(loaded.showInFinder == nil && loaded.cpus == 3)
    }

    @Test func showInFinderRefusesInvalidSettingsFile() throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        try paths.ensureDirectories()
        try Data("{ not json".utf8).write(to: paths.settingsFile)
        #expect(throws: Error.self) { try VMSettings.setShowInFinder(false, paths: paths) }
        #expect(try String(contentsOf: paths.settingsFile, encoding: .utf8) == "{ not json")
    }

    @Test func rootAndFirstLevelListWithoutWakingVM() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths, settings: VMSettings(cpus: 2, memoryMiB: 1024))
        try await engine.start()
        _ = try await makeImage(engine)
        var req = ContainerCreateRequest()
        req.config.Image = "tiny"
        _ = try await engine.createContainer(name: "web1", request: req)
        var volReq = VolumeCreateRequest()
        volReq.Name = "vol1"
        _ = try await engine.createVolume(volReq)
        #expect(await engine.vm.state == .stopped)

        let root = try await engine.finderResource([])
        #expect(root.node.name == "Noodle")
        #expect(root.children.map(\.name) == ["containers", "volumes"])
        #expect(await engine.vm.state == .stopped)

        let containers = try await engine.finderResource(["containers"])
        #expect(containers.children.map(\.name) == ["web1"])
        #expect(await engine.vm.state == .stopped)

        let volumes = try await engine.finderResource(["volumes"])
        #expect(volumes.children.map(\.name) == ["vol1"])
        #expect(await engine.vm.state == .stopped)

        // Finder metadata probes on non-existent names must fail 404 without waking the VM.
        await #expect(throws: FinderFailure.self) { _ = try await engine.finderResource([".DS_Store"]) }
        await #expect(throws: FinderFailure.self) { _ = try await engine.finderResource(["containers", ".DS_Store"]) }
        await #expect(throws: FinderFailure.self) { _ = try await engine.finderResource(["volumes", "._vol1"]) }
        #expect(await engine.vm.state == .stopped)

        await engine.shutdown()
    }
}
