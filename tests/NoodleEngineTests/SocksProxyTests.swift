import Foundation
import Darwin
import Testing
@testable import NoodleCore

@Suite struct SocksProxyTests {
    // MARK: parsing

    @Test func parsesSchemesCredentialsAndDefaults() {
        let a = SocksProxy.parse("socks5h://me:p%40ss@proxy.corp:1081")
        #expect(a == SocksProxy(host: "proxy.corp", port: 1081, user: "me", password: "p@ss", remoteDNS: true))
        #expect(SocksProxy.parse("socks5://proxy.corp")?.port == 1080)
        #expect(SocksProxy.parse("socks5://proxy.corp")?.remoteDNS == false)
        #expect(SocksProxy.parse("http://proxy.corp:3128") == nil)
        #expect(SocksProxy.parse("socks5://:1080") == nil)
        #expect(SocksProxy.parse("socks5://p:99999") == nil)
    }

    @Test func passwordNeverShowsInDescriptionButReachesCurl() throws {
        let p = try #require(SocksProxy.parse("socks5h://me:s3cret@p:1080"))
        #expect(!"\(p)".contains("s3cret"))
        #expect("\(p)" == "socks5h://me:***@p:1080")
        #expect(p.curlURL == "socks5h://me:s3cret@p:1080")
    }

    // MARK: precedence

    private let system: [String: Any] = ["SOCKSEnable": 1, "SOCKSProxy": "sys.corp", "SOCKSPort": 1090, "ExceptionsList": ["*.lan"], "ExcludeSimpleHostnames": 1]

    @Test func settingsBeatEnvironmentBeatSystem() {
        let env = ["ALL_PROXY": "socks5h://env.corp:1081"]
        let custom = ProxyResolver.Choice(mode: "custom", url: "socks5://set.corp:1082", exceptions: ["x.test"])
        #expect(ProxyResolver.resolve(custom, environment: env, system: system)?.proxy.host == "set.corp")
        #expect(ProxyResolver.resolve(custom, environment: env, system: system)?.source == .settings)
        let sys = ProxyResolver.Choice()
        #expect(ProxyResolver.resolve(sys, environment: env, system: system)?.source == .environment)
        #expect(ProxyResolver.resolve(sys, environment: [:], system: system)?.proxy == SocksProxy(host: "sys.corp", port: 1090))
        #expect(ProxyResolver.resolve(sys, environment: [:], system: [:]) == nil)
        #expect(ProxyResolver.resolve(.init(mode: "off"), environment: env, system: system) == nil)
        // A custom HTTP proxy is not a SOCKS route, whatever the environment says.
        #expect(ProxyResolver.resolve(.init(mode: "custom", url: "http://p:3128"), environment: env, system: system) == nil)
    }

    @Test func exceptionsMergeFromEveryLayer() throws {
        let route = try #require(ProxyResolver.resolve(.init(exceptions: ["own.test"]), environment: [:], system: system))
        #expect(route.bypasses("own.test") && route.bypasses("a.lan") && route.bypasses("intranet"))
        #expect(!route.bypasses("registry-1.docker.io"))
        let env = try #require(ProxyResolver.resolve(.init(), environment: ["all_proxy": "socks5://e:1", "NO_PROXY": "10.0.0.0/8,.corp"], system: [:]))
        #expect(env.bypasses("10.1.2.3") && env.bypasses("a.corp") && !env.bypasses("docker.io"))
    }

    @Test func webProxyInSystemSettingsLeavesSocksToCFNetwork() {
        var both = system; both["HTTPSEnable"] = 1
        #expect(ProxyResolver.resolve(.init(), environment: [:], system: both) == nil)
    }

    @Test func urlUserWithoutPasswordAsksTheKeychain() {
        let route = ProxyResolver.resolve(.init(mode: "custom", url: "socks5h://me@p:1080"), environment: [:], system: [:],
                                          password: { $0.user == "me" ? "from-keychain" : nil })
        #expect(route?.proxy.password == "from-keychain")
    }

    // MARK: handshake against an in-process server

    @Test func authSucceedsAndNameGoesToTheProxy() throws {
        let server = try FakeSocks5Server(login: ("me", "pw"))
        let proxy = SocksProxy(host: "127.0.0.1", port: server.port, user: "me", password: "pw", remoteDNS: true)
        close(try Socks5Client.connect(through: proxy, to: "registry.internal.example", port: 443))
        let seen = try #require(waitForSeen(server))
        #expect(seen.methods == [0, 2] && seen.user == "me" && seen.password == "pw")
        #expect(seen.addressType == 3 && seen.target == "registry.internal.example" && seen.port == 443)
    }

    @Test func wrongPasswordIsRejected() throws {
        let server = try FakeSocks5Server(login: ("me", "pw"))
        let proxy = SocksProxy(host: "127.0.0.1", port: server.port, user: "me", password: "nope")
        #expect(throws: Socks5Error.self) { try Socks5Client.connect(through: proxy, to: "x.example", port: 80) }
        #expect(waitForSeen(server)?.addressType == 0)
    }

    @Test func proxyThatNeedsALoginRefusesAnonymousClients() throws {
        let server = try FakeSocks5Server(login: ("me", "pw"))
        let proxy = SocksProxy(host: "127.0.0.1", port: server.port)
        #expect(throws: Socks5Error.self) { try Socks5Client.connect(through: proxy, to: "x.example", port: 80) }
    }

    @Test func localDNSSendsAnAddressNotAName() throws {
        let server = try FakeSocks5Server()
        let proxy = SocksProxy(host: "127.0.0.1", port: server.port, remoteDNS: false)
        close(try Socks5Client.connect(through: proxy, to: "localhost", port: 8080))
        let seen = try #require(waitForSeen(server))
        #expect(seen.methods == [0] && seen.addressType == 1 && seen.target == "127.0.0.1")
    }

    private func waitForSeen(_ server: FakeSocks5Server) -> FakeSocks5Server.Seen? {
        for _ in 0..<100 { if let s = server.seen.first { return s }; usleep(20_000) }
        return nil
    }
}
