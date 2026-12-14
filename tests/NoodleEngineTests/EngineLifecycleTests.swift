import Foundation
import Testing
@testable import NoodleEngine
@testable import NoodleCore

@Suite struct EngineLifecycleTests {
    @Test func testcontainersReaperIsRecognisedByRepository() {
        for image in ["testcontainers/ryuk:0.14.0", "docker.io/testcontainers/ryuk", "localhost:5000/testcontainers/ryuk:1",
                      "testcontainers/ryuk@sha256:abc"] { #expect(Engine.isTestcontainersReaper(image), "\(image)") }
        for image in ["alpine", "testcontainers/ryuk-other:1", "evil/ryuk", "localhost:5000/alpine"] { #expect(!Engine.isTestcontainersReaper(image), "\(image)") }
    }

    @Test func dockerDefaultEndpointUsesBridge() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths)
        try await engine.start()
        _ = try await makeImage(engine)
        let json = #"{"Image":"tiny","HostConfig":{"NetworkMode":"default"},"NetworkingConfig":{"EndpointsConfig":{"default":{}}}}"#
        let request = try JSONDecoder().decode(ContainerCreateRequest.self, from: Data(json.utf8))
        let (id, _) = try await engine.createContainer(name: nil, request: request)
        #expect(try await engine.inspectContainer(id).NetworkSettings.Networks["bridge"] != nil)
        await engine.shutdown()
    }

    @Test func requestedMacIsMappedAndValidated() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths)
        try await engine.start()
        _ = try await makeImage(engine)
        let body = #"{"Image":"tiny","MacAddress":"02:42:AC:11:00:99","NetworkingConfig":{"EndpointsConfig":{"default":{}}}}"#
        let req = try JSONDecoder().decode(ContainerCreateRequest.self, from: Data(body.utf8))
        let id = try await engine.createContainer(name: nil, request: req).id
        let bridgeID = try await engine.networkID("bridge")
        let bridge = try #require(await engine.networks[bridgeID])
        let endpoint = try await engine.allocateEndpoint(containerID: id, on: bridge)
        #expect(endpoint.mac == "02:42:ac:11:00:99")
        #expect(try await engine.inspectContainer(id).NetworkSettings.MacAddress == endpoint.mac)
        let modernBody = #"{"Image":"tiny","NetworkingConfig":{"EndpointsConfig":{"default":{"MacAddress":"02:42:ac:11:00:98"}}}}"#
        let modernReq = try JSONDecoder().decode(ContainerCreateRequest.self, from: Data(modernBody.utf8))
        let modernID = try await engine.createContainer(name: nil, request: modernReq).id
        #expect(try await engine.allocateEndpoint(containerID: modernID, on: bridge).mac == "02:42:ac:11:00:98")
        #expect(throws: EngineError.self) { try Engine.requestedMAC("01:00:00:00:00:00") }
        #expect(throws: EngineError.self) { try Engine.requestedMAC("invalid") }
        await engine.shutdown()
    }

    @Test func createInspectListRenameRemove() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths, settings: VMSettings(cpus: 2, memoryMiB: 1024))
        try await engine.start()
        let img = try await makeImage(engine, cmd: ["sh"], volumes: ["/data"])

        var req = ContainerCreateRequest()
        req.config.Image = "tiny"
        req.config.Env = ["A=2", "B=3"]
        req.config.Labels = ["role": "web"]
        req.hostConfig.PortBindings = ["80/tcp": [PortBinding(HostIp: "", HostPort: "8080")]]
        let (id, _) = try await engine.createContainer(name: "web1", request: req)
        #expect(id.count == 64)

        let info = try await engine.inspectContainer("web1")
        #expect(info.Name == "/web1")
        #expect(info.Image == img.id)
        #expect(info.Path == "sh")
        #expect(info.Config.Image == "tiny")
        #expect(info.Config.Env == ["PATH=/bin", "A=2", "B=3"])      // image env merged, request wins
        #expect(info.Config.WorkingDir == "/work")
        #expect(info.Config.Hostname == String(id.prefix(12)))
        #expect(info.State.Status == "created")
        #expect(!info.State.Running)
        #expect(info.Mounts.count == 1)                              // anonymous volume from the image's VOLUME
        #expect(info.Mounts[0].Destination == "/data")
        #expect(info.Config.ExposedPorts?["80/tcp"] != nil)
        #expect(info.NetworkSettings.Networks["bridge"] != nil)

        // lookups by prefix, name and slash-name
        #expect(try await engine.inspectContainer(String(id.prefix(6))).Id == id)
        #expect(try await engine.inspectContainer("/web1").Id == id)
        await #expect(throws: EngineError.self) { try await engine.inspectContainer("nope") }

        // list + filters
        #expect(try await engine.listContainers(all: false).isEmpty)
        let all = try await engine.listContainers(all: true)
        #expect(all.count == 1)
        #expect(all[0].Names == ["/web1"]); #expect(all[0].State == "created"); #expect(all[0].Status == "Created")
        #expect(try await engine.listContainers(all: true, filters: Filters(["label": ["role=web"]])).count == 1)
        #expect(try await engine.listContainers(all: true, filters: Filters(["label": ["role=db"]])).isEmpty)
        #expect(try await engine.listContainers(all: true, filters: Filters(["name": ["web"]])).count == 1)
        #expect(try await engine.listContainers(all: true, filters: Filters(["ancestor": ["tiny"]])).count == 1)
        #expect(try await engine.listContainers(all: true, filters: Filters(["status": ["running"]])).isEmpty)

        // duplicate name
        await #expect(throws: EngineError.self) { try await engine.createContainer(name: "web1", request: req) }
        // rename
        try await engine.renameContainer("web1", to: "web2")
        #expect(try await engine.inspectContainer(id).Name == "/web2")

        // stop on a created container is "not modified", kill on it is a conflict
        await #expect(throws: EngineError.self) { try await engine.stopContainer(id) }
        await #expect(throws: EngineError.self) { try await engine.killContainer(id) }

        // wait on a stopped container returns at once
        #expect(try await engine.waitContainer(id).StatusCode == 0)

        // removing never boots the VM when nothing is running
        try await engine.removeContainer(id, removeVolumes: true)
        #expect(try await engine.listContainers(all: true).isEmpty)
        #expect(await engine.listVolumes().isEmpty)
        #expect(await engine.vmStatus().state == "stopped")
        await engine.shutdown()
    }

    @Test func entrypointRules() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths, settings: VMSettings(cpus: 2, memoryMiB: 1024))
        try await engine.start()
        _ = try await makeImage(engine, tag: "ep:1", cmd: ["--default"], entrypoint: ["/entry"])
        var r1 = ContainerCreateRequest(); r1.config.Image = "ep:1"
        let (a, _) = try await engine.createContainer(name: nil, request: r1)
        let ia = try await engine.inspectContainer(a)
        #expect(ia.Path == "/entry"); #expect(ia.Args == ["--default"])

        var r2 = r1; r2.config.Cmd = ["--custom"]                    // cmd override keeps the entrypoint
        let ib = try await engine.inspectContainer(try await engine.createContainer(name: nil, request: r2).id)
        #expect(ib.Args == ["--custom"])

        var r3 = r1; r3.config.Entrypoint = ["/other"]               // entrypoint override drops the image cmd
        let ic = try await engine.inspectContainer(try await engine.createContainer(name: nil, request: r3).id)
        #expect(ic.Path == "/other"); #expect(ic.Args.isEmpty)

        var r4 = r1; r4.config.Cmd = []   // docker-java sends "Cmd": [] for "unset": the image's entrypoint and cmd stay
        let empty = try await engine.inspectContainer(try await engine.createContainer(name: nil, request: r4).id)
        #expect(empty.Path == "/entry"); #expect(empty.Args == ["--default"])

        var r6 = r1; r6.config.Entrypoint = []                       // an empty entrypoint clears the image's, keeps its cmd
        let cleared = try await engine.inspectContainer(try await engine.createContainer(name: nil, request: r6).id)
        #expect(cleared.Path == "--default"); #expect(cleared.Args.isEmpty)

        var r5 = r1; r5.config.Entrypoint = [""]; r5.config.Cmd = ["/run"]   // [""] clears the image's entrypoint
        let ie = try await engine.inspectContainer(try await engine.createContainer(name: nil, request: r5).id)
        #expect(ie.Path == "/run")

        var missing = ContainerCreateRequest(); missing.config.Image = "ghost:1"
        await #expect(throws: EngineError.self) { try await engine.createContainer(name: nil, request: missing) }
        await engine.shutdown()
    }
}
