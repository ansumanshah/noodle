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
            #expect(Self.holdsIPv4(port: listener.port))
        }
    }

    @Test func occupiedIPv6CompanionRollsBackIPv4Binding() throws {
        // Below 49152, where the kernel takes the ports it picks for other tests and programs.
        var picked: (socket: Int32, port: Int)?
        for port in (20000..<30000).shuffled().prefix(50) where picked == nil && !NameListener.loopbackAnswers(port: port) {
            picked = Self.listenIPv6OnlyLoopback(port: port).map { ($0, port) }
        }
        let occupied = try #require(picked)
        defer { Darwin.close(occupied.socket) }
        do {
            let unexpected = try NameListener(port: occupied.port, scope: .loopback, label: "app.noodle.tests.occupied-v6") { Darwin.close($0) }
            unexpected.stop()
            Issue.record("Listener must fail when its IPv6 companion port is occupied.")
        } catch { #expect("\(error)".hasPrefix("IPv6 port")) }
        // Asked of this process, not by binding the port again: while macOS starts a program, the new process holds a copy
        // of every open socket for a few milliseconds, so a port closed here can still be taken.
        #expect(!Self.holdsIPv4(port: occupied.port))
    }

    /// Whether this process has an IPv4 TCP socket bound to `port`.
    private static func holdsIPv4(port: Int) -> Bool {
        var list = [proc_fdinfo](repeating: proc_fdinfo(), count: 4096)
        let bytes = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, &list, Int32(list.count * MemoryLayout<proc_fdinfo>.stride))
        return list.prefix(Int(bytes) / MemoryLayout<proc_fdinfo>.stride).contains { entry in
            guard entry.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) else { return false }
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(getpid(), entry.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                  info.psi.soi_family == AF_INET, info.psi.soi_kind == Int32(SOCKINFO_TCP) else { return false }
            return Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: info.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport))) == port
        }
    }

    /// An IPv6-only listener on ::1 at `port`, or nil when it is taken.
    private static func listenIPv6OnlyLoopback(port: Int) -> Int32? {
        let fd = socket(AF_INET6, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var one: Int32 = 1
        var address = sockaddr_in6()
        address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        address.sin6_family = sa_family_t(AF_INET6)
        address.sin6_port = UInt16(port).bigEndian
        address.sin6_addr = in6addr_loopback
        let length = socklen_t(MemoryLayout<sockaddr_in6>.size)
        let ready = setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &one, socklen_t(MemoryLayout<Int32>.size)) == 0
            && withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, length) == 0 && listen(fd, 1) == 0
                }
            }
        guard ready else { Darwin.close(fd); return nil }
        return fd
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
