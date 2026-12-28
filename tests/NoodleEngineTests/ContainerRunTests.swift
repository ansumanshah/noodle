import Foundation
import Testing
@testable import NoodleCLI

@Suite struct ContainerRunTests {
    @Test func portsAreAPortOrAHostAndContainerPort() throws {
        #expect(try RunSpec.Port.parse("6379") == .init(host: nil, container: 6379))
        #expect(try RunSpec.Port.parse("15432:5432") == .init(host: 15432, container: 5432))
        for bad in ["", "0", "65536", ":80", "80:", "1:2:3", "0.0.0.0:80:80", "80/udp", "+80", "a"] {
            #expect(throws: CLIError.self, "\(bad)") { try RunSpec.Port.parse(bad) }
        }
    }

    @Test func runArgumentsBecomeASpec() throws {
        let spec = try runSpec(["--name", "pg", "--port", "5432", "postgres:17", "--env", "A=b=c", "--env", "E=", "--memory", "512",
                                "--wait", "5", "--json", "--", "postgres", "--port", "1"])
        #expect(spec.image == "postgres:17" && spec.name == "pg" && spec.ports == [.init(host: nil, container: 5432)])
        #expect(spec.env == ["A=b=c", "E="] && spec.memoryMB == 512 && spec.wait == 5)
        #expect(spec.command == ["postgres", "--port", "1"])
        #expect(try runSpec(["redis"]).wait == 60)
        // As with docker, the command may follow the image, and its own flags are its own.
        let plain = try runSpec(["alpine", "--env", "A=b", "sh", "-c", "echo -- $A"])
        #expect(plain.image == "alpine" && plain.env == ["A=b"] && plain.command == ["sh", "-c", "echo -- $A"])
        for bad in [[], ["a", "--privileged"], ["a", "-v", "/:/x"], ["a", "--env", "HOME"], ["a", "--env", "=x"],
                    ["a", "--memory", "0"], ["a", "--wait", "-1"], ["a", "--name"]] {
            #expect(throws: CLIError.self, "\(bad)") { try runSpec(bad) }
        }
    }

    @Test func createBodyPublishesOnLoopbackAndCarriesNothingElse() throws {
        var spec = RunSpec(image: "redis")
        spec.ports = [.init(host: nil, container: 6379), .init(host: 8080, container: 80)]
        spec.memoryMB = 64
        let body = spec.createBody(agent: true)
        #expect(Set(body.keys) == ["Image", "Env", "HostConfig", "ExposedPorts", "Labels"])
        #expect((body["Labels"] as? [String: String]) == ["dev.getnoodle.mcp": "1"])
        let host = try #require(body["HostConfig"] as? [String: Any])
        #expect(Set(host.keys) == ["PortBindings", "Memory"] && host["Memory"] as? Int == 67_108_864)
        let bindings = try #require(host["PortBindings"] as? [String: [[String: String]]])
        #expect(bindings["6379/tcp"] == [["HostIp": "127.0.0.1", "HostPort": ""]])
        #expect(bindings["80/tcp"] == [["HostIp": "127.0.0.1", "HostPort": "8080"]])
        spec.command = ["sleep", "1"]
        let own = spec.createBody(agent: false)
        #expect(own["Cmd"] as? [String] == ["sleep", "1"] && own["Labels"] == nil)
    }
}
