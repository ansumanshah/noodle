import Foundation
import Testing
@testable import NoodleEngine

@Suite struct NamesIndexTests {
    private func record(_ id: String, project: String? = nil, running: Bool = true, ports: [String: [PortBinding]] = [:]) -> ContainerRecord {
        var config = ContainerConfig()
        if let project { config.Labels = ["com.docker.compose.project": project] }
        var c = ContainerRecord(id: id, name: id, created: Date(), image: "i", imageID: "x", config: config, hostConfig: HostConfig())
        c.status = running ? .running : .exited
        c.ports = ports
        return c
    }

    @Test func onlyThePlainLoopbackRequestForTheRouterNameGetsTheListing() {
        func allows(_ host: String, method: String = "GET", path: String = "/", tls: Bool = false, loopback: Bool = true, on: Bool = true) -> Bool {
            NamesIndex.allows(host: host, method: method, path: path, viaTLS: tls, peerIsLoopback: loopback, enabled: on)
        }
        #expect(allows("localhost") && allows("noodle.local") && allows("localhost", method: "HEAD") && allows("localhost", path: "/?x=1"))
        // Containers and other machines arrive from a non-loopback peer, whatever Host they send.
        #expect(!allows("localhost", loopback: false) && !allows("noodle.local", loopback: false))
        // A foreign Host (DNS rebinding, an IP, a container name) never gets it, even from loopback.
        for host in ["evil.example", "127.0.0.1", "web.localhost", "localhost.evil.example", "", "x.noodle.local"] { #expect(!allows(host)) }
        // After TLS the router cannot see the visitor, so never over HTTPS. Turned off means off.
        #expect(!allows("localhost", tls: true) && !allows("localhost", on: false))
        #expect(!allows("localhost", method: "POST") && !allows("localhost", path: "/other"))
    }

    @Test func entriesGroupByProjectWithNamesAndPublishedPorts() {
        let names = [LocalNames.Target(host: "web.shop.localhost", containerID: "web", ip: "10.0.0.2", port: 80),
                     LocalNames.Target(host: "shop.localhost", containerID: "web", ip: "10.0.0.2", port: 80)]
        let containers = [record("web", project: "shop", ports: ["80/tcp": [PortBinding(HostIp: "127.0.0.1", HostPort: "8080")]]),
                          record("db", project: "shop"), record("solo"), record("gone", running: false)]
        let entries = NamesIndex.entries(containers, names: names)
        #expect(entries.map(\.name) == ["db", "web", "solo"])
        #expect(entries[1].hosts == ["shop.localhost", "web.shop.localhost"])
        #expect(entries[1].ports == ["127.0.0.1:8080->80/tcp"] && entries[1].hostPorts == [8080])
    }

    @Test func aBindingWithoutAMacPortDoesNotShiftTheLinks() {
        let c = record("web", ports: ["80/tcp": [PortBinding(HostIp: "", HostPort: "")],
                                      "90/tcp": [PortBinding(HostIp: "127.0.0.1", HostPort: "9090")]])
        let entry = NamesIndex.entries([c], names: [])[0]
        #expect(entry.ports == ["127.0.0.1:9090->90/tcp"] && entry.hostPorts == [9090])
    }

    @Test func pageEscapesNamesLinksPortsAndCarriesNoScripts() {
        let page = NamesIndex.render([
            .init(name: "<img src=x>", project: "shop", hosts: ["web.shop.localhost"], ports: ["0.0.0.0:8080->80/tcp"], hostPorts: [8080]),
            .init(name: "solo", project: nil, hosts: [], ports: [], hostPorts: []),
        ], routerPort: 10080)
        #expect(page.contains("Compose project shop") && page.contains("&lt;img src=x&gt;") && !page.contains("<img"))
        #expect(page.contains("href=\"http://web.shop.localhost:10080/\"") && page.contains("href=\"http://localhost:8080/\""))
        #expect(page.contains("no web port") && page.contains("color-scheme:light dark"))
        #expect(!page.lowercased().contains("<script") && !page.contains("https://"))
        #expect(page.utf8.count < 4096)
        #expect(NamesIndex.render([], routerPort: 80).contains("No running containers."))
        let response = String(decoding: NamesIndex.response(page, head: false), as: UTF8.self)
        #expect(response.contains("Content-Security-Policy: default-src 'none'") && response.contains("Cache-Control: no-store"))
        #expect(!String(decoding: NamesIndex.response(page, head: true), as: UTF8.self).contains("<html"))
    }
}
