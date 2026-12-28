import Foundation
import Testing
@testable import NoodleApp

@Suite struct ToolServerImportTests {
    private func one(_ text: String) throws -> ToolServerDraft { try #require(try ToolServerImport.parse(text).first) }

    @Test func readsTheJSONFromAReadme() throws {
        let draft = try one("""
            ```json
            { "mcpServers": { "github": { "command": "npx", "args": ["-y", "@modelcontextprotocol/server-github"],
              "env": { "GITHUB_TOKEN": "abc" } } } }
            ```
            """)
        #expect(draft.server.name == "github" && draft.server.source == .npm && draft.server.network == .off)
        #expect(draft.server.command == ["@modelcontextprotocol/server-github"])
        #expect(draft.server.variables == ["GITHUB_TOKEN"] && draft.values == ["GITHUB_TOKEN": "abc"])
        // Only the inner part, as many READMEs show it.
        #expect(try one(#""time": { "command": "uvx", "args": ["mcp-server-time"] },"#).server.name == "time")
    }

    @Test func readsCommandLines() throws {
        #expect(try one("npx -y @scope/server-files@1.2 --flag").server.name == "files")
        #expect(try one("@scope/mcp-server-git").server.source == .npm)
        let added = try one("claude mcp add airtable -e KEY='a b' -- npx -y airtable-mcp-server")
        #expect(added.server.name == "airtable" && added.values == ["KEY": "a b"])
        #expect(try one("uvx --from git-tools mcp-git").server.source == .python)
        #expect(try one("ghcr.io/github/github-mcp-server").server.image == "ghcr.io/github/github-mcp-server")
    }

    @Test func readsDockerRun() throws {
        let draft = try one("docker run -i --rm -e TOKEN --network=none -v /tmp:/data:ro -v cache:/cache mcp/thing:1 stdio")
        #expect(draft.server.image == "mcp/thing:1" && draft.server.command == ["stdio"] && draft.server.network == .off)
        #expect(draft.server.variables == ["TOKEN"])
        #expect(draft.server.mounts == [.init(source: "/tmp", target: "/data"), .init(source: "cache", target: "/cache", writable: true)])
    }

    @Test(arguments: [
        "docker run -v /var/run/docker.sock:/var/run/docker.sock x/y", "docker run --privileged x/y", "docker run --cap-add=ALL x/y",
        "node server.js", "npx a | sh", "npx a; rm b", "npx 'a", "{ \"mcpServers\": {} }", "{ nope", "",
        #"{"mcpServers":{"a":{"url":"https://example.com/mcp"}}}"#,
    ])
    func refusesWhatItCannotRunSafely(_ text: String) {
        #expect(throws: ToolServerProblem.self) { try ToolServerImport.parse(text) }
    }

    @Test func aMissingFolderIsSaidAndNotShared() throws {
        let draft = try one("npx -y server-filesystem /no/such/folder")
        #expect(draft.server.mounts.isEmpty && draft.notes.count == 1)
    }

    @Test func foldersAreReadOnlyEvenWhenTheSetupAsksToWrite() throws {
        let draft = try one("docker run -v /tmp:/data mcp/thing")
        #expect(draft.server.mounts == [.init(source: "/tmp", target: "/data")] && draft.notes.count == 1)
    }

    @Test(arguments: ["npx x postgres://me:pw@host/db", "npx x --api-key abc", "npx x --token=abc", "uvx x ghp_abc"])
    func aKeyInTheCommandIsPointedOut(_ text: String) throws { #expect(try one(text).notes.count == 1) }

    @Test func theServersOwnOptionsStay() throws {
        let draft = try one("npx -y --package=pkg -- run -y --keyboard us")
        #expect(draft.server.command == ["--package=pkg", "run", "-y", "--keyboard", "us"] && draft.notes.isEmpty)
    }

    @Test func splitAndJoinAgree() throws {
        let words = ["npx", "a b", "it's", "x=\"1\"", ""]
        #expect(try ToolServerCommand.split(ToolServerCommand.join(words)) == words)
        #expect(try ToolServerCommand.split(#"a "b\"c" d\ e"#) == ["a", "b\"c", "d e"])
    }

    @Test func packagesAreDownloadedWithoutStartingTheServer() throws {
        #expect(ToolServerCommand.download(try one("npx -y @a/b@1 --x").server) == ["npx", "-y", "--package=@a/b@1", "--", "true"])
        #expect(ToolServerCommand.download(try one("uvx --with extra tool@latest go").server) == ["uvx", "--with", "extra", "--from", "tool", "true"])
        #expect(ToolServerCommand.start(try one("uvx tool@latest go").server) == ["uvx", "tool", "go"])
    }

    @Test func toolNamesFitModelAPIs() {
        let server = ToolServer(name: "My Server é", image: "x")
        let name = server.callName(String(repeating: "long.name/", count: 12))
        #expect(name.count == 64 && name.hasPrefix("my_server____"))
        #expect(name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") })
    }
}

@Suite struct ToolServerNetworkTests {
    @Test func thisMacAndTheLocalNetworkAreNeverReachable() {
        for address in ["127.0.0.1", "10.0.0.1", "172.16.0.1", "172.31.255.255", "192.168.1.1", "169.254.169.254", "100.64.0.1", "100.127.0.1", "224.0.0.1", "0.0.0.0", "nonsense"] {
            #expect(!ToolServerNetwork.isPublic(address), "\(address)")
        }
        for address in ["1.1.1.1", "8.8.8.8", "140.82.112.5", "172.217.0.1", "192.30.255.113", "100.128.0.1"] { #expect(ToolServerNetwork.isPublic(address), "\(address)") }
        #expect(ToolServerNetwork.publicAddresses.count <= 32)
    }

    @Test func sitesBecomeAddressesAndHostNames() throws {
        let plan = try ToolServerNetwork.plan(.sites(["api.test.com", "b.test.com:8443"])) { $0 == "api.test.com" ? ["1.1.1.1", "192.168.1.5"] : ["8.8.8.8"] }
        #expect(plan.egress == "1.1.1.1:443,8.8.8.8:8443" && plan.hosts == ["api.test.com:1.1.1.1", "b.test.com:8.8.8.8"])
        // A name that points into the local network is refused, not followed.
        #expect(throws: ToolServerProblem.self) { try ToolServerNetwork.plan(.sites(["evil.test.com"])) { _ in ["192.168.1.5"] } }
        #expect(try ToolServerNetwork.plan(.off) == .init(mode: "none", egress: ""))
    }

    @Test func sitesAreChecked() throws {
        #expect(try ToolServer.Network.parse(sites: "API.github.com, example.com:8443") == .sites(["api.github.com", "example.com:8443"]))
        for bad in ["https://a.com", "*.a.com", "localhost", "1.2.3.4", "a.com:99999"] {
            #expect(throws: ToolServerProblem.self) { try ToolServer.Network.parse(sites: bad) }
        }
    }

    @Test func theContainerIsLocked() throws {
        let server = ToolServer(name: "a", source: .npm, image: "node", command: ["x"], mounts: [.init(source: "/p", target: "/p")])
        let body = DockerToolServerRunner.createBody(server, command: ["npx"], values: ["K": "v"], plan: .init(mode: "none", egress: ""), attached: true)
        let host = try #require(body["HostConfig"] as? [String: Any])
        #expect(host["CapDrop"] as? [String] == ["ALL"] && host["NetworkMode"] as? String == "none" && host["AutoRemove"] as? Bool == true)
        #expect(host["SecurityOpt"] as? [String] == ["no-new-privileges"])
        #expect((host["Binds"] as? [String])?.first == "/p:/p:ro")
        #expect((body["Env"] as? [String])?.contains("K=v") == true && body["StdinOnce"] as? Bool == true)
        // Only these addresses: the engine reads them from the label, and the hosts file names them.
        let sites = ToolServerNetwork.Plan(mode: "bridge", egress: "1.1.1.1:443", hosts: ["api.test.com:1.1.1.1"])
        for (plan, label) in [(sites, "1.1.1.1:443"), (.init(mode: "none", egress: ""), "")] {
            let made = DockerToolServerRunner.createBody(server, command: [], values: [:], plan: plan, attached: true)
            #expect((made["Labels"] as? [String: String])?["dev.getnoodle.egress"] == label)
            #expect((made["HostConfig"] as? [String: Any])?["ExtraHosts"] as? [String] == (plan.hosts.isEmpty ? nil : plan.hosts))
        }
    }
}
