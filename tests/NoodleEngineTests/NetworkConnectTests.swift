import Foundation
import Testing
@testable import NoodleCore
@testable import NoodleEngine

/// Joining and leaving networks by Docker's rules, without a VM. In real containers: tests/e2e/networking.sh.
@Suite struct NetworkConnectTests {
    private func withEngine(_ body: (Engine) async throws -> Void) async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths, settings: VMSettings(cpus: 2, memoryMiB: 1024))
        try await engine.start()
        _ = try await makeImage(engine)
        for name in ["n", "back", "zed"] {
            var network = NetworkCreateRequest(); network.Name = name; network.Internal = name == "back"
            _ = try await engine.createNetwork(network)
        }
        try await body(engine)
        await engine.shutdown()
    }

    private func container(_ engine: Engine, _ name: String, on network: String) async throws -> String {
        var request = ContainerCreateRequest(); request.config.Image = "tiny"; request.hostConfig.NetworkMode = network
        return try await engine.createContainer(name: name, request: request).id
    }

    private func refusal(_ engine: Engine, _ network: String, _ id: String) async -> String {
        let error = await #expect(throws: EngineError.self) { try await engine.connectNetwork(network, container: id) }
        return error?.description ?? ""
    }

    @Test func aContainerThatLeftNoneStartsWithTheNetworkItJoined() async throws {
        try await withEngine { engine in
            let id = try await container(engine, "alone", on: "none")
            #expect(try await engine.specAtStart(id).networkMode == "none")
            #expect(await refusal(engine, "n", id).contains("private (none) mode"))
            try await engine.disconnectNetwork("none", container: id)
            #expect(try await engine.specAtStart(id).networkMode == "none")
            try await engine.connectNetwork("n", container: id)
            let joined = try await engine.specAtStart(id)
            #expect(joined.networkMode == "bridge")
            #expect(joined.hosts.contains("host-gateway host.docker.internal"))
            try await engine.disconnectNetwork("n", container: id)
            #expect(try await engine.specAtStart(id).networkMode == "none")
            try await engine.connectNetwork("none", container: id)
            #expect(try await engine.inspectContainer(id).NetworkSettings.Networks.keys.sorted() == ["none"])
            #expect(await refusal(engine, "n", id).contains("private (none) mode"))
        }
    }

    @Test func aContainerWithNetworkingTurnedOffNeverGetsANetwork() async throws {
        try await withEngine { engine in
            var request = ContainerCreateRequest(); request.config.Image = "tiny"; request.config.NetworkDisabled = true
            request.networking.EndpointsConfig = ["n": EndpointSettings()]
            let id = try await engine.createContainer(name: "off", request: request).id
            #expect(await engine.containers[id]?.endpoints.isEmpty == true)
            // One saved by an earlier version still names the network.
            await engine.addEndpoint(id, "n")
            #expect(try await engine.specAtStart(id).networkMode == "none")
        }
    }

    @Test func aSharedNamespaceJoinsNoOtherNetwork() async throws {
        try await withEngine { engine in
            let owner = try await container(engine, "owner", on: "bridge")
            for (name, mode) in [("host-mode", "host"), ("joined", "container:owner")] {
                let id = try await container(engine, name, on: mode)
                #expect(await refusal(engine, "n", id).contains("sharing network namespace"))
                #expect(await engine.containers[id]?.endpoints.isEmpty == true)
            }
            #expect(await refusal(engine, "host", owner).contains("must be created in host network mode"))
            #expect(await refusal(engine, "none", owner).contains("private (none) mode"))
        }
    }

    @Test func betweenTwoRestartsANetworkIsOnlyNoted() async throws {
        try await withEngine { engine in
            let id = try await container(engine, "again", on: "back")
            try await engine.connectNetwork("n", container: id)
            await engine.setStatus(id, .restarting)
            // The next start joins in order, so the higher priority gets the default route: nothing to refuse.
            var endpoint = EndpointSettings(); endpoint.GwPriority = 5
            try await engine.connectNetwork("zed", container: id, endpoint: endpoint)
            let endpoints = try #require(await engine.containers[id]?.endpoints)
            #expect(NetworkOptions.order(endpoints, primary: "back") == ["back", "zed", "n"])
            #expect(endpoints["zed"]?.ip == "", "no address before the container starts")
            #expect(await engine.main.vm.isRunning == false)
            await engine.setStatus(id, .exited)
        }
    }
}

private extension Engine {
    func specAtStart(_ id: String) throws -> ContainerSpec { try buildSpec(try record(id), primary: nil, net: nil) }
    func addEndpoint(_ id: String, _ name: String) { containers[id]?.endpoints[name] = EndpointRecord(networkID: "x", endpointID: "x") }
    func setStatus(_ id: String, _ status: ContainerStatus) { containers[id]?.status = status }
}
