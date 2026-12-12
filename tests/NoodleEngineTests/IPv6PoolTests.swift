import Foundation
import Testing
@testable import NoodleEngine
@testable import NoodleCore

@Suite struct IPv6PoolTests {
    @Test func addressesParseAndPrintInShortForm() throws {
        let a = try #require(IPv6Addr("FD6E:6F6F:646C:0001:0:0:0:2"))
        #expect(a.string == "fd6e:6f6f:646c:1::2")
        #expect(IPv6Addr("172.18.0.1") == nil)
        #expect(IPv6Addr("fe80::1%en0") == nil)
        #expect(IPv6Addr(hi: 0, lo: .max).next() == IPv6Addr(hi: 1, lo: 0))
    }

    @Test func subnetsMaskContainAndOverlap() throws {
        let n = try #require(IPv6Net(cidr: "fd00:1::5/64"))
        #expect(n.cidr == "fd00:1::/64")
        #expect(n.gateway.string == "fd00:1::1")
        #expect(n.contains(try #require(IPv6Addr("fd00:1::ffff"))))
        #expect(!n.contains(try #require(IPv6Addr("fd00:2::1"))))
        #expect(n.last.string == "fd00:1::ffff:ffff:ffff:ffff")
        let inner = try #require(IPv6Net(cidr: "fd00:1::/80"))
        #expect(n.overlaps(inner) && inner.overlaps(n))
        #expect(!n.overlaps(try #require(IPv6Net(cidr: "fd00:2::/64"))))
        #expect(IPv6Net(cidr: "10.0.0.0/8") == nil)
        #expect(IPv6Net(cidr: "fd00:zz::/64") == nil)
        #expect(try #require(IPv6Net(cidr: "fd00::/36")).last.string == "fd00:0:fff:ffff:ffff:ffff:ffff:ffff")
    }

    @Test func dynamicAddressesSkipGatewayAndReservedAndReuseAfterRelease() throws {
        let net = try #require(IPv6Net(cidr: "fd00:1::/64"))
        var pool = IPAM6(net: net, gateway: nil, reserved: [try #require(IPv6Addr("fd00:1::3"))])
        #expect(try pool.allocate(for: "a").string == "fd00:1::2")
        #expect(try pool.allocate(for: "a").string == "fd00:1::2")
        #expect(try pool.allocate(for: "b").string == "fd00:1::4")
        pool.release(container: "a")
        #expect(pool.leases.count == 1)
    }

    @Test func staticAddressRules() throws {
        let net = try #require(IPv6Net(cidr: "fd00:1::/64"))
        var pool = IPAM6(net: net, gateway: nil)
        let want = try #require(IPv6Addr("fd00:1::99"))
        #expect(try pool.allocate(for: "a", preferred: want) == want)
        #expect(throws: EngineError.self) { try pool.allocate(for: "b", preferred: want) }
        #expect(throws: EngineError.self) { try pool.allocate(for: "b", preferred: net.gateway) }
        #expect(throws: EngineError.self) { try pool.allocate(for: "b", preferred: IPv6Addr("fd00:2::1")) }
    }

    @Test func aSmallRangeRunsOut() throws {
        let net = try #require(IPv6Net(cidr: "fd00:1::/64"))
        let range = try #require(IPv6Net(cidr: "fd00:1::10/127", prefixes: 1...128))
        var pool = IPAM6(net: net, gateway: nil, range: range)
        #expect(try pool.allocate(for: "a").string == "fd00:1::10")
        #expect(try pool.allocate(for: "b").string == "fd00:1::11")
        #expect(throws: EngineError.self) { try pool.allocate(for: "c") }
    }

    @Test func publishPicksTheHostFamilyThenFallsBack() {
        var dual = EndpointRecord(networkID: "n", endpointID: "e"); dual.ip = "172.19.0.2"; dual.ip6 = "fd00::2"
        var only6 = EndpointRecord(networkID: "n", endpointID: "e"); only6.ip6 = "fd00::2"
        var only4 = EndpointRecord(networkID: "n", endpointID: "e"); only4.ip = "172.19.0.2"
        #expect(Engine.publishTarget(hostIP: "0.0.0.0", dual) == "172.19.0.2")
        #expect(Engine.publishTarget(hostIP: "::", dual) == "fd00::2")
        #expect(Engine.publishTarget(hostIP: "0.0.0.0", only6) == "fd00::2")
        #expect(Engine.publishTarget(hostIP: "::1", only4) == "172.19.0.2")
    }

    @Test func oldEndpointsAndNetworksStillDecode() throws {
        let old = #"{"networkID":"n","endpointID":"e","ip":"","mac":"","aliases":[],"links":[]}"#
        let e = try JSONDecoder().decode(EndpointRecord.self, from: Data(old.utf8))
        #expect(e.ip6 == nil && e.staticIP6 == nil)
    }
}

@Suite struct PortSpecTests {
    @Test func parsesCommonForms() {
        #expect(PortSpec.parse("80")?.port == 80 && PortSpec.parse("80")?.proto == "tcp")
        #expect(PortSpec.parse("53/udp")?.proto == "udp")
        #expect(PortSpec.parse("80/")?.proto == "tcp")
    }

    @Test func hostileKeysReturnNilInsteadOfTrapping() {
        for key in ["", "/", "/tcp", "x/tcp", "//", " "] { #expect(PortSpec.parse(key) == nil) }
    }

    @Test func linkEnvSkipsHostileExposedPorts() {
        var config = ContainerConfig()
        config.ExposedPorts = ["": EmptyStruct(), "/": EmptyStruct(), "8080/tcp": EmptyStruct()]
        let target = ContainerRecord(id: "a", name: "a", created: Date(), image: "i", imageID: "x", config: config, hostConfig: HostConfig())
        let env = Engine.linkEnv([(target: target, alias: "db")], of: target)
        #expect(env.contains { $0.hasPrefix("DB_PORT=tcp://") && $0.hasSuffix(":8080") })
    }
}
