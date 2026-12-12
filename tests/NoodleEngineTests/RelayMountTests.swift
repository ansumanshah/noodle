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
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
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
