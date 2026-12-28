import Foundation
import Testing
@testable import NoodleCLI
@testable import NoodleEngine

@Suite struct ContainerEngineTests {
    private typealias Fake = FakeDockerEngine

    /// `mine` was made by an agent, `theirs` was not.
    private static func answer(_ request: Fake.Request) -> Fake.Reply {
        let name = request.path.contains("theirs") ? "theirs" : "mine"
        switch (request.method, request.path) {
        case ("GET", _) where request.path.hasPrefix("/exec/"): return .json(200, ["Running": false, "ExitCode": 7])
        case ("GET", _) where request.path.contains("/logs"): return .raw(200, Fake.frame(1, "out\n") + Fake.frame(2, "err\n"))
        case ("GET", _): return .json(200, Fake.container(name: name, labelled: name == "mine"))
        case ("POST", _) where request.path.hasSuffix("/exec"): return .json(201, ["Id": "e1"])
        case ("POST", "/exec/e1/start"):
            return .upgrade(frames: Fake.frame(1, "one") + Fake.frame(2, "two"), readsInput: true, piece: 3)
        default: return .json(204, [String: String]())
        }
    }

    @Test func execSendsInputSplitsTheStreamsAndReturnsTheExitCode() throws {
        let fake = try Fake(Self.answer)
        let input = Data(repeating: 65, count: 3_000_000)
        var seen: [UInt8: String] = [:]
        let result = try ContainerEngine(socketPath: fake.path).exec("mine", command: ["cat"], env: ["A=1"], input: .data(input)) {
            seen[$0, default: ""] += String(decoding: $1, as: UTF8.self)
        }
        #expect(result.exitCode == 7 && seen == [1: "one", 2: "two"])
        let start = try #require(fake.requests.first { $0.path == "/exec/e1/start" })
        #expect(start.stdin == input)
        let create = try #require(fake.requests.first { $0.path == "/containers/id-mine/exec" })
        let body = try #require(try JSONSerialization.jsonObject(with: create.body) as? [String: Any])
        #expect(body["AttachStdin"] as? Bool == true && body["Cmd"] as? [String] == ["cat"] && body["Privileged"] == nil)
    }

    @Test func execStopsAtTheTimeLimit() throws {
        let fake = try Fake { $0.path == "/exec/e1/start" ? .hang : Self.answer($0) }
        let result = try ContainerEngine(socketPath: fake.path).exec("mine", command: ["sleep", "9"], limit: 0.2) { _, _ in }
        #expect(result.exitCode == nil)
    }

    @Test func anAgentMayOnlyExecInAndRemoveWhatItMade() throws {
        let fake = try Fake(Self.answer)
        let agent = ContainerEngine(socketPath: fake.path, agent: true)
        #expect(throws: CLIError.self) { try agent.exec("theirs", command: ["id"]) { _, _ in } }
        #expect(throws: CLIError.self) { try agent.remove("theirs", force: true) }
        #expect(fake.requests.allSatisfy { $0.method == "GET" })
        try agent.remove("mine", force: true, volumes: true)
        #expect(fake.requests.last?.path == "/containers/id-mine?force=1&v=1")
        try ContainerEngine(socketPath: fake.path).remove("theirs", force: false)
        #expect(fake.requests.last?.path == "/containers/id-theirs?force=0&v=0")
    }

    @Test func runIsReadyOnceThePortListensBeyondLoopback() throws {
        let probes = Counter()
        let fake = try Fake { request in
            if request.path.hasSuffix("/noodle/ports") {
                let address = probes.next() < 2 ? "127.0.0.1" : "0.0.0.0"
                return .json(200, [["port": 6379, "protocol": "tcp", "address": address]])
            }
            if request.path.hasPrefix("/containers/create") { return .json(201, ["Id": "new"]) }
            if request.path == "/containers/new/json" { return .json(200, Fake.container(name: "r", labelled: true, port: 6379)) }
            return .json(request.method == "GET" ? 200 : 204, [String: String]())
        }
        var spec = RunSpec(image: "redis")
        spec.ports = [.init(host: nil, container: 6379)]
        let info = try ContainerEngine(socketPath: fake.path, agent: true).run(spec) { _ in }
        #expect(info.ports == [.init(containerPort: 6379, proto: "tcp", address: "127.0.0.1", hostPort: 50000)])
        #expect(probes.next() == 3)
    }

    @Test(arguments: ["127.0.0.1": true, "127.8.0.1": true, "0:0:0:0:0:0:0:1": true, "::1": true, "0:0:0:0:0:ffff:7f00:1": true,
                      "0.0.0.0": false, "0:0:0:0:0:0:0:0": false, "172.18.0.2": false, "fd00:0:0:0:0:0:0:1": false, "0:0:0:0:0:ffff:ac12:2": false])
    func onlyItsOwnLocalhostIsOutOfReach(_ address: String, _ isLoopback: Bool) {
        #expect(ContainerEngine.isLoopback(address) == isLoopback)
    }

    @Test func anImageCannotMarkAContainerAsTheAgents() {
        let label = ContainerEngine.agentLabel
        #expect(Engine.labels(image: [label: "1", "a": "image"], request: ["b": "2"]) == ["a": "image", "b": "2"])
        #expect(Engine.labels(image: [label: "1"], request: [label: "1", "a": "mine"]) == [label: "1", "a": "mine"])
    }

    @Test func aFailedStartRemovesTheContainerAndShowsItsLogs() throws {
        let fake = try Fake { request in
            if request.path.hasPrefix("/containers/create") { return .json(201, ["Id": "new"]) }
            if request.path == "/containers/new/json" { return .json(200, Fake.container(name: "r", labelled: true, running: false)) }
            if request.path.contains("/logs") { return .raw(200, Fake.frame(2, "bad config\n")) }
            return .json(request.method == "GET" ? 200 : 204, [String: String]())
        }
        let error = #expect(throws: CLIError.self) { try ContainerEngine(socketPath: fake.path).run(RunSpec(image: "redis")) { _ in } }
        #expect(error?.description.contains("exited with code 3") == true && error?.description.contains("bad config") == true)
        #expect(fake.requests.last.map { $0.method + $0.path } == "DELETE/containers/new?force=1&v=1")
    }

    @Test func aMissingImageIsPulledAndAPullErrorStops() throws {
        let fake = try Fake { request in
            if request.path.hasPrefix("/images/create") {
                return .raw(200, Data("{\"status\":\"Pulling\",\"id\":\"a\"}\n{\"status\":\"Pulling\",\"id\":\"a\"}\n{\"error\":\"no such tag\"}\n".utf8))
            }
            return .json(404, ["message": "No such image"])
        }
        var lines: [String] = []
        let error = #expect(throws: CLIError.self) {
            try ContainerEngine(socketPath: fake.path).ensureImage("nope:1") { lines.append($0) }
        }
        #expect(lines == ["a: Pulling"] && error?.description.contains("no such tag") == true)
    }

    @Test func aPulledImageIsThenUsed() throws {
        let fake = try Fake { request in
            if request.path.hasPrefix("/images/create") { return .raw(200, Data("{\"status\":\"Done\"}\n".utf8)) }
            if request.path.hasPrefix("/images/") { return .json(404, ["message": "No such image"]) }
            if request.path.hasPrefix("/containers/create") { return .json(201, ["Id": "new"]) }
            return .json(200, Fake.container(name: "r", labelled: false))
        }
        var spec = RunSpec(image: "redis"), lines: [String] = []
        spec.wait = 0
        #expect(try ContainerEngine(socketPath: fake.path).run(spec) { lines.append($0) }.name == "r")
        #expect(lines == ["Done"] && fake.requests.map(\.path).contains("/containers/new/start"))
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func next() -> Int { lock.withLock { defer { value += 1 }; return value } }
    }
}
