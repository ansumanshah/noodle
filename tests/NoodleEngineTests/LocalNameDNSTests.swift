import Testing
import Foundation
@testable import NoodleEngine

@Suite(.serialized) struct LocalNameDNSTests {
    @Test func ipv4OnlyRecordsNeverInventAnIPv6Destination() {
        #expect(LocalNameDNS.addressRecords(ipv6: false) == [.init(type: 1, bytes: [127, 0, 0, 1])])
    }

    @Test func dualListenerRecordsIncludeGenuineIPv6Loopback() {
        #expect(LocalNameDNS.addressRecords(ipv6: true) == [
            .init(type: 1, bytes: [127, 0, 0, 1]),
            .init(type: 28, bytes: Array(repeating: 0, count: 15) + [1])
        ])
    }

    @Test func listenerAcceptsBothLoopbackFamiliesAtItsSelectedPort() throws {
        let listener = try NameListener(port: 0, scope: .loopback, label: "app.noodle.tests.dual-listener") { Darwin.close($0) }
        defer { listener.stop() }
        for family in [AF_INET, AF_INET6] {
            let client = socket(family, SOCK_STREAM, 0)
            try #require(client >= 0)
            defer { Darwin.close(client) }
            let result: Int32
            if family == AF_INET {
                var address = sockaddr_in()
                address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                address.sin_family = sa_family_t(AF_INET)
                address.sin_port = UInt16(listener.port).bigEndian
                address.sin_addr.s_addr = UInt32(0x7f000001).bigEndian
                result = withUnsafePointer(to: &address) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
                }
            } else {
                var address = sockaddr_in6()
                address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
                address.sin6_family = sa_family_t(AF_INET6)
                address.sin6_port = UInt16(listener.port).bigEndian
                address.sin6_addr = in6addr_loopback
                result = withUnsafePointer(to: &address) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
                }
            }
            #expect(result == 0)
            #expect(NameListener.isLoopback(peer: client))
        }
    }

    @Test func occupiedIPv6CompanionRollsBackIPv4Binding() throws {
        // The kernel picks a free IPv6 port; on a busy Mac another process can already hold the same number on IPv4,
        // which would fail the final bind for a reason unrelated to the rollback. Retry until both are free.
        var picked: (socket: Int32, port: Int)?
        for _ in 0..<20 where picked == nil {
            guard let candidate = Self.listenIPv6OnlyLoopback() else { continue }
            let probe = Self.bindIPv4Loopback(port: candidate.port)
            if probe >= 0 { Darwin.close(probe); picked = candidate } else { Darwin.close(candidate.socket) }
        }
        let occupied = try #require(picked)
        defer { Darwin.close(occupied.socket) }
        do {
            let unexpected = try NameListener(port: occupied.port, scope: .loopback, label: "app.noodle.tests.occupied-v6") { Darwin.close($0) }
            unexpected.stop()
            Issue.record("Listener must fail when its IPv6 companion port is occupied.")
        } catch { }
        let rebound = Self.bindIPv4Loopback(port: occupied.port)
        defer { if rebound >= 0 { Darwin.close(rebound) } }
        #expect(rebound >= 0)
    }

    /// An IPv6-only listener on ::1 at a kernel-chosen port, or nil.
    private static func listenIPv6OnlyLoopback() -> (socket: Int32, port: Int)? {
        let fd = socket(AF_INET6, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var one: Int32 = 1
        var address = sockaddr_in6()
        address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        address.sin6_family = sa_family_t(AF_INET6)
        address.sin6_addr = in6addr_loopback
        var length = socklen_t(MemoryLayout<sockaddr_in6>.size)
        let ready = setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &one, socklen_t(MemoryLayout<Int32>.size)) == 0
            && withUnsafeMutablePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, length) == 0 && listen(fd, 1) == 0 && getsockname(fd, $0, &length) == 0
                }
            }
        guard ready else { Darwin.close(fd); return nil }
        return (fd, Int(UInt16(bigEndian: address.sin6_port)))
    }

    /// A socket bound to 127.0.0.1 at `port`, or -1 when the port is taken.
    private static func bindIPv4Loopback(port: Int) -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        address.sin_addr.s_addr = UInt32(0x7f000001).bigEndian
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if bound == 0 { return fd }
        Darwin.close(fd)
        return -1
    }

    @Test func onlyCanonicalBrandedRoutesEnterLocalDNS() {
        let input: Set<String> = ["web.noodle.local", "api.shop.noodle.local", "web.localhost", "localhost", "noodle.local",
                                  "evil.com", "web.noodle.local.evil.com", "bad..noodle.local", "UPPER.noodle.local",
                                  "*.noodle.local", "-bad.noodle.local", "web.noodle.local."]
        #expect(LocalNameDNS.hostsToRegister(input) == ["web.noodle.local", "api.shop.noodle.local"])
    }

    @Test func unsupportedNamesNeverOpenAConnectionAndStopIsFinal() {
        let dns = LocalNameDNS()
        dns.enableIPv6()
        dns.update(hosts: ["web.localhost", "example.com"])
        #expect(dns.status == LocalNameDNSStatus(registered: [], pending: [], errors: [:]))
        dns.stop()
        dns.stop()
        dns.update(hosts: ["web.noodle.local"])
        #expect(dns.status == LocalNameDNSStatus(registered: [], pending: [], errors: [:]))
    }

    @Test func removedRegistrationCannotBeReturnedAsReady() async {
        let dns = LocalNameDNS()
        dns.stop()
        do {
            try await dns.waitUntilRegistered("web.noodle.local")
            Issue.record("A stopped registration must fail instead of returning a usable URL.")
        } catch { }
    }
}
