import Foundation
import Testing
@testable import NoodleEngine
@testable import NoodleCore

/// Mounts, networks, volumes, restart and image operations for `EngineLifecycleTests`.
extension EngineLifecycleTests {
    @Test func mountsAndBinds() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths, settings: VMSettings(cpus: 2, memoryMiB: 1024))
        try await engine.start()
        _ = try await makeImage(engine)
        let home = NSHomeDirectory()
        let dir = home + "/.noodle-test-\(UUID().uuidString.prefix(8))"
        defer { try? FileManager.default.removeItem(atPath: dir) }

        var req = ContainerCreateRequest(); req.config.Image = "tiny"
        req.hostConfig.Binds = ["\(dir):/host:ro", "named:/vol", "/anon"]
        req.hostConfig.Tmpfs = ["/scratch": "size=64m"]
        let (id, _) = try await engine.createContainer(name: nil, request: req)
        let m = try await engine.inspectContainer(id).Mounts
        #expect(m.count == 4)
        let bind = try #require(m.first { $0.Type == "bind" })
        let leaf = try #require(dir.split(separator: "/").last)
        #expect(bind.Destination == "/host")
        #expect(!bind.RW)
        #expect(bind.Source.hasSuffix(leaf.description))
        #expect(FileManager.default.fileExists(atPath: dir))         // docker creates missing -v sources
        #expect(m.contains { $0.Type == "volume" && $0.Name == "named" && $0.Destination == "/vol" })
        #expect(m.contains { $0.Type == "tmpfs" && $0.Destination == "/scratch" })
        #expect(await engine.listVolumes().map(\.Name).contains("named"))

        // Created containers retain their mounted volumes even on forced removal.
        await #expect(throws: EngineError.self) { try await engine.removeVolume("named") }
        await #expect(throws: EngineError.self) { try await engine.removeVolume("named", force: true) }
        #expect(try await engine.inspectVolume("named").Name == "named")

        // Exact file shares are rejected rather than exposing their sibling files.
        let file = URL(fileURLWithPath: dir).appendingPathComponent("file")
        try Data().write(to: file)
        var bad = req; bad.hostConfig.Binds = ["\(file.path):/x"]
        await #expect(throws: EngineError.self) { try await engine.createContainer(name: nil, request: bad) }
        await engine.shutdown()
    }

    @Test func networksAndVolumes() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths, settings: VMSettings(cpus: 2, memoryMiB: 1024))
        try await engine.start()

        let builtin = await engine.listNetworks()
        #expect(Set(builtin.map(\.Name)) == ["bridge", "host", "none"])
        let bridge = try #require(builtin.first { $0.Name == "bridge" })
        #expect(bridge.IPAM.Config?.first?.Subnet == "172.18.0.0/16")
        #expect(bridge.IPAM.Config?.first?.Gateway == "172.18.0.1")
        await #expect(throws: EngineError.self) { try await engine.removeNetwork("bridge") }

        var n = NetworkCreateRequest(); n.Name = "backend"; n.Labels = ["env": "dev"]
        let (nid, _) = try await engine.createNetwork(n)
        let r = try await engine.inspectNetwork("backend")
        #expect(r.Id == nid)
        #expect(r.IPAM.Config?.first?.Subnet == "172.19.0.0/16")     // next free pool after the default bridge
        #expect(r.Labels["env"] == "dev")
        await #expect(throws: EngineError.self) { try await engine.createNetwork(n) }   // duplicate name
        var n2 = NetworkCreateRequest(); n2.Name = "second"; n2.IPAM.Config = [IPAMPool(Subnet: "10.9.0.0/24", Gateway: "10.9.0.1")]
        _ = try await engine.createNetwork(n2)
        #expect(try await engine.inspectNetwork("second").IPAM.Config?.first?.Subnet == "10.9.0.0/24")
        var overlap = NetworkCreateRequest(); overlap.Name = "x"; overlap.IPAM.Config = [IPAMPool(Subnet: "10.9.0.0/25")]
        await #expect(throws: EngineError.self) { try await engine.createNetwork(overlap) }
        #expect(await engine.listNetworks(filters: Filters(["name": ["back"]])).count == 1)

        // containers can be created on a user network without a VM; the endpoint is recorded, no IP until start
        _ = try await makeImage(engine)
        var req = ContainerCreateRequest(); req.config.Image = "tiny"; req.hostConfig.NetworkMode = "backend"
        let (cid, _) = try await engine.createContainer(name: "svc", request: req)
        let info = try await engine.inspectContainer(cid)
        #expect(info.NetworkSettings.Networks["backend"]?.NetworkID == nid)
        #expect(info.NetworkSettings.Networks["backend"]?.IPAddress == "")
        try await engine.removeContainer(cid)
        let pruned = await engine.pruneNetworks()
        #expect(Set(pruned.NetworksDeleted) == ["backend", "second"])

        // volumes
        var v = VolumeCreateRequest(); v.Name = "data"; v.Labels = ["k": "v"]
        let vol = try await engine.createVolume(v)
        #expect(vol.Name == "data"); #expect(vol.Mountpoint == "/var/lib/docker/volumes/data/_data")
        #expect(try await engine.createVolume(v).Name == "data")      // idempotent
        #expect(await engine.listVolumes(filters: Filters(["label": ["k=v"]])).count == 1)
        #expect(await engine.listVolumes(filters: Filters(["dangling": ["true"]])).count == 1)
        var bad = VolumeCreateRequest(); bad.Name = "bad name!"
        await #expect(throws: EngineError.self) { try await engine.createVolume(bad) }
        try await engine.removeVolume("data")
        await #expect(throws: EngineError.self) { try await engine.inspectVolume("data") }
        await engine.shutdown()
    }

    @Test func deferredVolumeRemovalSurvivesRecreationAndGuestFailure() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        var request = VolumeCreateRequest(); request.Name = "reused"
        let first = Engine(paths: paths)
        try await first.start()
        _ = try await first.createVolume(request)
        try await first.removeVolume("reused")
        _ = try await first.createVolume(request)
        await first.shutdown()

        let second = Engine(paths: paths)
        try await second.start()
        #expect(try await second.inspectVolume("reused").Name == "reused")
        await #expect(throws: (any Error).self) { try await second.removePendingGuestVolume("reused", second.main) }
        #expect(await second.pendingRemovals.volumes == ["reused"])
        await second.shutdown()
        let saved = try JSONDecoder.engine.decode(EngineState.self, from: Data(contentsOf: paths.stateFile))
        #expect(saved.volumes.map(\.name) == ["reused"])
        #expect(saved.pending?.volumes == ["reused"])
    }

    @Test func stateSurvivesRestart() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let first = Engine(paths: paths, settings: VMSettings(cpus: 2, memoryMiB: 1024))
        try await first.start()
        _ = try await makeImage(first)
        var req = ContainerCreateRequest(); req.config.Image = "tiny"; req.hostConfig.RestartPolicy = RestartPolicy(Name: "no")
        let (id, _) = try await first.createContainer(name: "keeper", request: req)
        var n = NetworkCreateRequest(); n.Name = "persisted"
        _ = try await first.createNetwork(n)
        _ = try await first.createVolume({ var v = VolumeCreateRequest(); v.Name = "pv"; return v }())
        await first.shutdown()

        let second = Engine(paths: paths, settings: VMSettings(cpus: 2, memoryMiB: 1024))
        try await second.start()
        #expect(try await second.inspectContainer("keeper").Id == id)
        #expect(try await second.inspectNetwork("persisted").Name == "persisted")
        #expect(try await second.inspectVolume("pv").Name == "pv")
        #expect(await second.listImages().count == 1)
        #expect(await second.listNetworks().count == 4)
        await second.shutdown()
    }

    @Test func imageOperations() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths, settings: VMSettings(cpus: 2, memoryMiB: 1024))
        try await engine.start()
        let img = try await makeImage(engine, tag: "app:1")
        try await engine.tagImage("app:1", repo: "registry.example.com/team/app", tag: "stable")
        let list = await engine.listImages()
        #expect(list.count == 1)
        #expect(Set(list[0].RepoTags) == ["app:1", "registry.example.com/team/app:stable"])
        let insp = try await engine.inspectImage("app:1")
        #expect(insp.Id == img.id)
        #expect(insp.Config.Cmd == ["sh"])
        #expect(insp.RootFS.Layers.count == 1)
        #expect(try await engine.inspectImage(String(img.id.dropFirst(7).prefix(12))).Id == img.id)
        await #expect(throws: EngineError.self) { try await engine.inspectImage("missing") }
        #expect(await engine.listImages(filters: Filters(["reference": ["registry.example.com/*"]])).count == 1)
        #expect(await engine.listImages(filters: Filters(["reference": ["other*"]])).isEmpty)

        // save + remove + load round trip
        let tar = paths.tmpDir.appendingPathComponent("save.tar")
        try await engine.saveImages(["app:1"], to: tar)
        let del = try await engine.removeImage("app:1")
        #expect(del.contains { $0.Untagged == "app:1" })
        #expect(await engine.listImages().count == 1)                // still tagged under the registry name
        let del2 = try await engine.removeImage("registry.example.com/team/app:stable")
        #expect(del2.contains { $0.Deleted == img.id })
        #expect(await engine.listImages().isEmpty)
        let loaded = try await engine.loadImages(from: tar)
        #expect(loaded.count == 1); #expect(loaded[0].id == img.id); #expect(Set(loaded[0].repoTags) == ["app:1", "registry.example.com/team/app:stable"])
        #expect(try await engine.inspectImage("app:1").Id == img.id)
        // history shows the single layer
        #expect(try await engine.imageHistory("app:1").count >= 1)

        // images used by containers cannot be removed without force (once only one tag is left)
        _ = try await engine.removeImage("registry.example.com/team/app:stable")
        var req = ContainerCreateRequest(); req.config.Image = "app:1"
        let (cid, _) = try await engine.createContainer(name: nil, request: req)
        await #expect(throws: EngineError.self) { try await engine.removeImage("app:1") }
        try await engine.removeContainer(cid)
        _ = try await engine.removeImage("app:1")
        await engine.shutdown()
    }

    @Test func eventsAreDelivered() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths, settings: VMSettings(cpus: 2, memoryMiB: 1024))
        try await engine.start()
        _ = try await makeImage(engine)
        let stream = await engine.events(since: nil, filters: Filters(["type": ["container"]]))
        var req = ContainerCreateRequest(); req.config.Image = "tiny"
        let (id, _) = try await engine.createContainer(name: "ev", request: req)
        var got: [String] = []
        let reader = Task { () -> [String] in
            var out: [String] = []
            for await e in stream { out.append(e.Action); if e.Action == "destroy" { break } }
            return out
        }
        try await engine.removeContainer(id)
        got = await reader.value
        #expect(got.contains("destroy"))
        let past = await engine.events(since: 0)
        var count = 0
        for await _ in past { count += 1; if count >= 2 { break } }
        #expect(count >= 2)
        await engine.shutdown()
    }
}
