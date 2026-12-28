import Foundation
import Testing
@testable import NoodleCore
@testable import NoodleEngine

/// Network options are followed or refused by name (ADR 0044). The same through Docker's own command: tests/e2e/network-compatibility.sh.
@Suite struct NetworkOptionsTests {
    private func request(_ json: String) throws -> NetworkCreateRequest { try JSONDecoder().decode(NetworkCreateRequest.self, from: Data(json.utf8)) }

    @Test(arguments: [
        #"{"Name":"n","Scope":"","ConfigOnly":false,"ConfigFrom":{"Network":""},"IPAM":{"Driver":"default"}}"#,
        // The options of Docker's own default bridge, which people copy.
        #"{"Name":"n","Options":{"com.docker.network.bridge.default_bridge":"true","com.docker.network.bridge.enable_icc":"true","com.docker.network.bridge.enable_ip_masquerade":"true","com.docker.network.bridge.host_binding_ipv4":"0.0.0.0","com.docker.network.bridge.name":"docker0","com.docker.network.driver.mtu":"1500"}}"#,
        #"{"Name":"n","EnableIPv6":true,"Options":{"com.docker.network.enable_ipv6":"true","com.docker.network.container_iface_prefix":"eth","com.docker.network.bridge.gateway_mode_ipv4":"nat"}}"#,
        #"{"Name":"n","Options":{"my.own.note":"x","com.docker.network.driver.mtu":"9000"}}"#,
    ]) func ordinaryNetworksPass(_ json: String) throws { try NetworkOptions.validate(try request(json)) }

    @Test(arguments: [
        ("com.docker.network.bridge.enable_icc", "false"), ("com.docker.network.bridge.enable_icc", "maybe"),
        ("com.docker.network.bridge.enable_ip_masquerade", "0"), ("com.docker.network.bridge.inhibit_ipv4", "true"),
        ("com.docker.network.bridge.gateway_mode_ipv4", "isolated"), ("com.docker.network.container_iface_prefix", "lan"),
        ("com.docker.network.bridge.trusted_host_interfaces", "eth1"), ("com.docker.network.bridge.host_binding_ipv4", "::1"),
        ("com.docker.network.driver.mtu", "67"), ("com.docker.network.driver.mtu", "big"), ("com.docker.network.enable_ipv6", "true"),
    ]) func theRestIsRefusedByName(_ key: String, _ value: String) throws {
        var request = NetworkCreateRequest(); request.Name = "n"; request.Options = [key: value]
        let error = #expect(throws: EngineError.self) { try NetworkOptions.validate(request) }
        #expect(error?.description.contains(key) == true)
        // Somebody's Compose file worked until today: the sentence says what to do next.
        #expect(["emove", "must be", "use true or false", "use --ipv6"].contains { error?.description.contains($0) == true })
    }

    @Test(arguments: [#"{"IPAM":{"Driver":"dhcp"}}"#, #"{"Scope":"swarm"}"#, #"{"Ingress":true}"#, #"{"ConfigOnly":true}"#, #"{"ConfigFrom":{"Network":"base"}}"#])
    func pluginsAndSwarmAreRefused(_ json: String) throws {
        let request = try request(json)
        #expect(throws: EngineError.self) { try NetworkOptions.validate(request) }
    }

    @Test func smallestPacketSizeDependsOnIPv6() throws {
        let options = ["com.docker.network.driver.mtu": "1000"]
        #expect(try NetworkOptions.mtu(options, ipv6: false) == 1000)
        #expect(throws: EngineError.self) { try NetworkOptions.mtu(options, ipv6: true) }
        #expect(try NetworkOptions.mtu([:], ipv6: true) == nil)
    }

    @Test func containerOptionsOnANetwork() throws {
        func check(_ json: String, interface: String? = nil) throws {
            try NetworkOptions.validate(try JSONDecoder().decode(EndpointSettings.self, from: Data(json.utf8)), network: "n", interface: interface)
        }
        try check(#"{"Aliases":["a"],"GwPriority":0,"DriverOpts":{"mine":"x"},"IPAMConfig":{"IPv4Address":"10.0.0.2"}}"#)
        try check(#"{"DriverOpts":{"com.docker.network.endpoint.ifname":"eth0"}}"#, interface: "eth0")
        for refused in [#"{"IPAMConfig":{"LinkLocalIPs":["169.254.8.8"]}}"#, #"{"DriverOpts":{"com.docker.network.endpoint.ifname":"lan0"}}"#,
                        #"{"DriverOpts":{"com.docker.network.endpoint.sysctls":"net.ipv4.conf.IFNAME.forwarding=1"}}"#] {
            #expect(throws: EngineError.self) { try check(refused, interface: "eth0") }
        }
    }

    @Test func gatewayPriorityFollowsTheOrderNetworksAreJoinedIn() throws {
        func check(_ priorities: [String: Int], own: String, isInternal: Set<String> = []) throws {
            let endpoints = priorities.mapValues { EndpointRecord(networkID: "", endpointID: "", gwPriority: $0) }
            let order = NetworkOptions.order(endpoints, primary: own)
            #expect(order.first == own)
            try NetworkOptions.validateGateway(order.map { ($0, priorities[$0] ?? 0, isInternal.contains($0)) })
        }
        try check(["a": 0, "b": 0], own: "a")
        try check(["a": 5, "b": 1], own: "a")
        // The guest passes over an internal network, and the rest are joined by priority.
        try check(["back": 0, "public": 1], own: "back", isInternal: ["back"])
        try check(["back": 0, "m": 0, "z": 9], own: "back", isInternal: ["back"])
        for moved in [["a": 0, "b": 1], ["a": -1, "b": 0]] {
            let error = #expect(throws: EngineError.self) { try check(moved, own: "a") }
            #expect(error?.description.contains("to b is") == true)
        }
    }

    @Test func aConnectIsJudgedByThePriorityGivenAtCreate() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths, settings: VMSettings(cpus: 2, memoryMiB: 1024))
        try await engine.start()
        _ = try await makeImage(engine)
        for name in ["first", "second", "third"] { var n = NetworkCreateRequest(); n.Name = name; _ = try await engine.createNetwork(n) }
        func endpoint(_ json: String) throws -> EndpointSettings { try JSONDecoder().decode(EndpointSettings.self, from: Data(json.utf8)) }
        var request = ContainerCreateRequest(); request.config.Image = "tiny"; request.hostConfig.NetworkMode = "first"
        request.networking.EndpointsConfig = ["first": try endpoint(#"{"GwPriority":10,"DriverOpts":{"mine":"x"}}"#)]
        let id = try await engine.createContainer(name: "routed", request: request).id
        try await engine.connectNetwork("second", container: id, endpoint: try endpoint(#"{"GwPriority":5}"#))
        await #expect(throws: EngineError.self) { try await engine.connectNetwork("third", container: id, endpoint: try endpoint(#"{"GwPriority":11}"#)) }
        let networks = try await engine.inspectContainer(id).NetworkSettings.Networks
        #expect(networks.keys.sorted() == ["first", "second"])
        #expect(networks["first"]?.GwPriority == 10 && networks["first"]?.DriverOpts == ["mine": "x"])
        await engine.shutdown()
    }

    @Test func aRefusedRequestLeavesNothingAndPortsFollowTheNetwork() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        var settings = VMSettings(cpus: 2, memoryMiB: 1024); settings.publishAddress = "127.0.0.2"
        let engine = Engine(paths: paths, settings: settings)
        try await engine.start()
        _ = try await makeImage(engine)

        var bad = NetworkCreateRequest(); bad.Name = "bad"; bad.Options = ["com.docker.network.bridge.enable_icc": "false"]
        await #expect(throws: EngineError.self) { try await engine.createNetwork(bad) }
        #expect(await engine.listNetworks().count == 3)

        var local = NetworkCreateRequest(); local.Name = "local"; local.Options = ["com.docker.network.bridge.host_binding_ipv4": "127.0.0.1"]
        _ = try await engine.createNetwork(local)
        var open = NetworkCreateRequest(); open.Name = "open"; open.Options = ["com.docker.network.bridge.host_binding_ipv4": "0.0.0.0"]
        _ = try await engine.createNetwork(open)
        for (network, address) in [("local", "127.0.0.1"), ("open", "127.0.0.2"), ("bridge", "127.0.0.2")] {
            var request = ContainerCreateRequest(); request.config.Image = "tiny"; request.hostConfig.NetworkMode = network
            let id = try await engine.createContainer(name: "on-\(network)", request: request).id
            let record = try #require(await engine.containers[id])
            #expect(await engine.publishIP("", for: record) == address)
            #expect(await engine.publishIP("0.0.0.0", for: record) == "0.0.0.0")
            // A company that keeps ports on this Mac outranks the command, the network and the settings.
            await CompanySettings.$testing.withValue(CompanySettings { $0 == .localPorts ? true : nil }) {
                #expect(await engine.publishIP("0.0.0.0", for: record) == "127.0.0.1")
                #expect(["127.0.0.1", "127.0.0.2"].contains(await engine.publishIP("", for: record)))
            }
            await CompanySettings.$testing.withValue(CompanySettings { $0 == .publicLinks ? true : nil }) {
                let error = await #expect(throws: EngineError.self) { try await engine.startPublicLink(id, port: 80, confirmed: true, allowPrivileged: false) }
                #expect(error?.description == CompanyRefusal.publicLinks.description)
            }
        }

        var request = ContainerCreateRequest(); request.config.Image = "tiny"
        request.networking.EndpointsConfig = try JSONDecoder().decode([String: EndpointSettings].self, from: Data(#"{"bridge":{},"local":{"GwPriority":1}}"#.utf8))
        await #expect(throws: EngineError.self) { try await engine.createContainer(name: "moved", request: request) }
        request = ContainerCreateRequest(); request.config.Image = "tiny"; request.hostConfig.Binds = ["before:/first", "typo:/data:r0"]
        await #expect(throws: EngineError.self) { try await engine.createContainer(name: "typo", request: request) }
        #expect(await engine.containers.count == 3)
        #expect(await engine.listVolumes().isEmpty)
        await engine.shutdown()
    }

    @Test func aPortNeverOpensOnTheNetworkWhenTheCompanyKeepsPortsLocal() throws {
        let endpoint = EndpointRecord(networkID: "n", endpointID: "e", ip: "10.0.0.2")
        func publish(_ ip: String) throws -> [String] {
            var made: [PortListener] = []
            defer { for listener in made { listener.stop() } }
            return try PortListener.publish(.init(proto: "tcp", hostIP: ip, hostPort: 0, containerPort: 80), endpoint: endpoint,
                                            opener: { _, _, _ in throw EngineError.invalid("unused") }) { made.append($0) }.map(\.hostIP)
        }
        try CompanySettings.$testing.withValue(CompanySettings { $0 == .localPorts ? true : nil }) {
            for ip in ["", "0.0.0.0"] {
                let opened = try publish(ip)
                #expect(opened == ["127.0.0.1"])
            }
            #expect(throws: EngineError.self) { try publish("192.168.1.4") }
        }
    }

    @Test func memoryReservationIsUpdatedAndRealtimeLimitsAreRefused() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths, settings: VMSettings(cpus: 2, memoryMiB: 1024))
        try await engine.start()
        _ = try await makeImage(engine)
        var request = ContainerCreateRequest(); request.config.Image = "tiny"
        let id = try await engine.createContainer(name: "reserved", request: request).id
        func update(_ json: String) async throws -> [String] {
            try await engine.updateContainer("reserved", JSONDecoder().decode(ContainerUpdateRequest.self, from: Data(json.utf8)))
        }
        #expect(try await update(#"{"MemoryReservation":33554432,"BlkioWeight":0,"CpuRealtimePeriod":0}"#).isEmpty)
        #expect(try await update(#"{"BlkioWeight":300}"#) == [Engine.weightDiscarded])
        await #expect(throws: EngineError.self) { _ = try await update(#"{"MemoryReservation":1,"CpuRealtimeRuntime":1000}"#) }
        #expect(await engine.containers[id]?.hostConfig.MemoryReservation == 33_554_432)
        await engine.shutdown()
    }
}
