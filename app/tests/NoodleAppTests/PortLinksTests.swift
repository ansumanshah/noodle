import Foundation
import Testing
@testable import NoodleApp

@Suite struct PortLinksTests {
    static func container(_ ports: [PortMapping], state: String = "running") -> ContainerSummary {
        ContainerSummary(id: "abc123", names: ["/web"], image: "nginx", state: state, status: "Up", created: 0, ports: ports)
    }
    static func port(_ host: Int?, _ inside: Int, _ type: String = "tcp", ip: String? = "0.0.0.0") -> PortMapping {
        PortMapping(ip: ip, privatePort: inside, publicPort: host, type: type)
    }
    static let ports = [port(8443, 443), port(8080, 80), port(8080, 80, ip: "::"), port(5353, 53, "udp"), port(nil, 9000, ip: nil)]
    static let name = (host: "web.localhost", url: URL(string: "http://web.localhost")!)

    @Test func everyPublishedPortInOrderWithoutDuplicates() {
        let links = PortLinks.links(Self.container(Self.ports), name: nil)
        #expect(links.map(\.title) == ["localhost:5353/udp", "localhost:8080", "localhost:8443"])
        #expect(links.map(\.url?.absoluteString) == [nil, "http://localhost:8080", "https://localhost:8443"])
        #expect(links.map(\.opens) == [false, true, true])
        #expect(PortLinks.extraCount(links) == 2)
    }

    @Test func localNameIsItsOwnEntryAndKeepsEveryPort() {
        let links = PortLinks.links(Self.container(Array(Self.ports.prefix(2))), name: Self.name)
        #expect(links.map(\.title) == ["web.localhost", "localhost:8080", "localhost:8443"])
        #expect(links.first?.url == Self.name.url)
    }

    @Test func udpFirstPortDoesNotHideTheName() {
        let links = PortLinks.links(Self.container([Self.port(53, 53, "udp"), Self.port(8080, 80)]), name: Self.name)
        #expect(links.map(\.title) == ["web.localhost", "localhost:53/udp", "localhost:8080"])
        #expect(PortLinks.extraCount(links) == 2)
    }

    @Test func httpsForTLSPortsAndTheBoundAddress() {
        #expect(PortLinks.link(Self.port(9443, 8443))?.url?.absoluteString == "https://localhost:9443")
        #expect(PortLinks.link(Self.port(8080, 80, ip: "192.168.1.5"))?.url?.absoluteString == "http://192.168.1.5:8080")
        #expect(PortLinks.link(Self.port(8080, 80, ip: "fd00::5"))?.title == "[fd00::5]:8080")
        #expect(PortLinks.link(Self.port(8080, 80, ip: "fd00::5"))?.url?.absoluteString == "http://[fd00::5]:8080")
        for ip in ["127.0.0.1", "::1", "::", "0.0.0.0", ""] { #expect(PortLinks.host(ip) == "localhost") }
        #expect(PortLinks.label(URL(string: "http://web.localhost:8088")!) == "web.localhost:8088")
    }

    @Test func sameHostPortOverTCPAndUDPIsTwoEntries() {
        let c = Self.container([Self.port(53, 53, "udp"), Self.port(53, 53), Self.port(53, 53, ip: "::")])
        #expect(c.publishedPorts.map(\.type) == ["tcp", "udp"])
    }

    @Test func noChipForOnePortOrAStoppedContainer() {
        #expect(PortLinks.extraCount(PortLinks.links(Self.container([Self.port(8080, 80)]), name: nil)) == 0)
        #expect(PortLinks.links(Self.container(Self.ports, state: "exited"), name: nil).isEmpty)
    }
}
