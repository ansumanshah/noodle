import Foundation
import Testing
@testable import NoodleEngine

/// Containers that reach Docker through the socket inside the VM (CI jobs) touch the Mac only through approved folders.
@Suite struct RelayMountTests {
    private func resolve(_ engine: Engine, _ binds: [String], relayed: Bool) async throws -> [GuestMount] {
        var host = HostConfig(); host.Binds = binds
        return try await engine.resolveMounts(hc: host, cfg: ContainerConfig(), imageVolumes: [], relayed: relayed).guest
    }

    @Test func relayedBindsNeedAnApprovedFolder() async throws {
        let base = testFolder.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let approved = base.appendingPathComponent("approved"), other = base.appendingPathComponent("other")
        for d in [approved, other] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        let paths = NoodlePaths(root: base.appendingPathComponent("noodle"))
        var settings = VMSettings.defaults()
        settings.approvedDirectories = [try VMSettings.canonicalDirectory(approved.path)]
        try settings.save(paths: paths)
        let engine = Engine(paths: paths)
        let home = FileManager.default.homeDirectoryForCurrentUser.path

        for src in [home, other.path, "/run/host-services/ssh-auth.sock"] {
            do {
                _ = try await resolve(engine, ["\(src):/h"], relayed: true)
                Issue.record("bound \(src)")
            } catch {
                #expect("\(error)".contains("socket inside the VM"), "\(error)")
            }
        }
        // Refused before anything is created on the Mac.
        let missing = other.appendingPathComponent("LaunchAgents")
        await #expect(throws: EngineError.self) { _ = try await resolve(engine, ["\(missing.path):/h"], relayed: true) }
        #expect(!FileManager.default.fileExists(atPath: missing.path))

        let ok = try await resolve(engine, ["\(approved.path):/a", "\(approved.path)/sub:/b"], relayed: true)
        #expect(ok.map(\.kind) == ["bind", "bind"])
        // The user's own socket is unchanged: any folder binds without approval.
        #expect(try await resolve(engine, ["\(other.path):/h"], relayed: false).map(\.kind) == ["bind"])
    }

    @Test func relayedRequestsCannotMountRunnerCaches() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths)
        do {
            _ = try await resolve(engine, ["noodle-runner-cache-other_repo:/c"], relayed: true)
            Issue.record("mounted")
        } catch {
            #expect("\(error)".contains("runner cache"))
        }
        #expect(await engine.volumes["noodle-runner-cache-other_repo"] == nil)
        // The runner launcher mounts a job's own cache over the user's socket.
        #expect(try await resolve(engine, ["noodle-runner-cache-o_r:/c"], relayed: false).map(\.kind) == ["volume"])
        // Other named volumes are unaffected.
        #expect(try await resolve(engine, ["plain:/v"], relayed: true).map(\.kind) == ["volume"])
    }

    /// A volume that is a Mac folder follows the same rule as a bind, also when another container uses it later.
    @Test func relayedVolumesOfMacFoldersNeedAnApprovedFolder() async throws {
        let base = testFolder.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let approved = base.appendingPathComponent("approved"), other = base.appendingPathComponent("other")
        for d in [approved, other] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        let paths = NoodlePaths(root: base.appendingPathComponent("noodle"))
        var settings = VMSettings.defaults()
        settings.approvedDirectories = [try VMSettings.canonicalDirectory(approved.path)]
        try settings.save(paths: paths)
        let engine = Engine(paths: paths)
        func volume(_ name: String, _ device: String) -> VolumeCreateRequest {
            var r = VolumeCreateRequest(); r.Name = name; r.DriverOpts = ["type": "none", "o": "bind", "device": device]
            return r
        }
        await #expect(throws: EngineError.self) { try await engine.createVolume(volume("planted", other.path), relayed: true) }
        await #expect(throws: EngineError.self) { try await engine.createVolume(volume("noodle-runner-cache-a_b", approved.path), relayed: true) }
        var host = HostConfig(); var mount = MountConfig(); mount.`Type` = "volume"; mount.Source = "inline"; mount.Target = "/m"
        mount.VolumeOptions = try JSONDecoder().decode(MountConfig.VolumeOpts.self, from: Data(
            #"{"DriverConfig":{"Name":"local","Options":{"type":"none","o":"bind","device":"\#(other.path)"}}}"#.utf8))
        host.Mounts = [mount]
        await #expect(throws: EngineError.self) { try await engine.resolveMounts(hc: host, cfg: ContainerConfig(), imageVolumes: [], relayed: true) }
        #expect(await engine.volumes.isEmpty)

        // The job swaps its approved folder for a link: the user's own container must not follow it.
        let sub = approved.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        _ = try await engine.createVolume(volume("ok", sub.path), relayed: true)
        #expect(try await resolve(engine, ["ok:/m"], relayed: false).map(\.kind) == ["bind"])
        try FileManager.default.removeItem(at: sub)
        try FileManager.default.createSymbolicLink(at: sub, withDestinationURL: other)
        await #expect(throws: EngineError.self) { try await resolve(engine, ["ok:/m"], relayed: false) }
        // A volume the user made keeps working with any folder.
        _ = try await engine.createVolume(volume("mine", other.path))
        #expect(try await resolve(engine, ["mine:/m"], relayed: false).map(\.kind) == ["bind"])
        await #expect(throws: EngineError.self) { try await resolve(engine, ["mine:/m"], relayed: true) }
    }

    @Test func relayedCreateRefusesTheHomeFolder() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths)
        try await engine.start()
        _ = try await makeImage(engine)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let body = #"{"Image":"tiny","HostConfig":{"Binds":[""# + home + #":/h"]}}"#
        let request = try JSONDecoder().decode(ContainerCreateRequest.self, from: Data(body.utf8))
        do {
            _ = try await engine.createContainer(name: nil, request: request, relayed: true)
            Issue.record("created")
        } catch {
            #expect("\(error)".contains("not a shared folder"))
        }
        _ = try await engine.createContainer(name: nil, request: request)
        await engine.shutdown()
    }
}
