import Foundation
import NIOCore
import NIOEmbedded
import NIOHTTP1
import Testing
@testable import NoodleCore
@testable import NoodleAPI
@testable import NoodleEngine

/// Which containers may use the models without a key (ADR 0043).
@Suite("ModelAccess") struct ModelAccessTests {
    private static let key = String(repeating: "a", count: 64)
    private static let keyed = "LLM_URL=http://host.docker.internal:52434/model-runner/\(key)/v1/"
    private let engine = Engine(paths: NoodlePaths(root: testFolder.appendingPathComponent("noodle-access-" + UUID().uuidString)))
    private let shop = ModelProject(name: "shop", folder: "/work/shop")

    private func reason(_ address: String?, key: Bool = false) async -> String? {
        do { try await engine.checkModelAccess(.init(address: address, hasKey: key)); return nil } catch { return "\(error)" }
    }

    @Test func aProjectGetsInByAskingOrByThePerson() async throws {
        await engine.setModelRunnerKey(Self.key)
        await engine.add("web", ip: "172.18.0.2", project: shop)
        #expect(try #require(await reason("172.18.0.2")).contains("The project shop may not use the models on this Mac yet"))
        #expect(try await engine.modelProjects() == [.init(name: "shop", folder: "/work/shop", state: .waiting)])

        // Another container of the project has the address `models:` gives out.
        await engine.add("llm", ip: "172.18.0.3", project: shop, env: [Self.keyed])
        #expect(await reason("172.18.0.2") == nil)
        #expect(try await engine.modelProjects().map(\.state) == [.asked])

        // The same name in another folder is another project.
        let other = ModelProject(name: "shop", folder: "/work/other")
        await engine.add("stranger", ip: "172.19.0.2", project: other)
        #expect(await reason("172.19.0.2") != nil)
        try await engine.setModelAccess(other, allowed: true)
        #expect(await reason("172.19.0.2") == nil)
    }

    @Test func takingItBackCountsAtOnceAndForTheKeyToo() async throws {
        await engine.setModelRunnerKey(Self.key)
        await engine.add("llm", ip: "172.18.0.3", project: shop, env: [Self.keyed])
        #expect(await reason("172.18.0.3", key: true) == nil)
        #expect(await reason(nil, key: true) == nil)
        try await engine.setModelAccess(shop, allowed: false)
        for (address, key) in [("172.18.0.3", false), ("172.18.0.3", true), (nil, true)] as [(String?, Bool)] {
            #expect(try #require(await reason(address, key: key)).contains("Models > Connections"))
        }
        #expect(try await engine.modelProjects().map(\.state) == [.refused])
        // Another engine on the same folder still knows.
        let restarted = Engine(paths: engine.paths)
        await restarted.add("llm", ip: "172.18.0.3", project: shop, env: [Self.keyed])
        await #expect(throws: DockerModelRunnerError.self) { try await restarted.checkModelAccess(.init(address: "172.18.0.3", hasKey: true)) }
        try await engine.setModelAccess(shop, allowed: true)
        #expect(await reason("172.18.0.3") == nil)
    }

    @Test func everyoneBehindAnAddressMustBeAllowed() async throws {
        try await engine.setModelAccess(shop, allowed: true)
        await engine.add("web", ip: "172.18.0.2", project: shop)
        await engine.add("middle", ip: "", project: shop, mode: "container:web")
        #expect(await reason("172.18.0.2") == nil)
        await engine.add("guest", ip: "", project: nil, mode: "container:middle")
        #expect(try #require(await reason("172.18.0.2")).contains("The container guest is not part of a Compose project"))
    }

    @Test func aRenameDoesNotHideWhoShares() async throws {
        try await engine.setModelAccess(shop, allowed: true)
        await engine.add("web", ip: "172.18.0.2", project: shop)
        await engine.add("guest", ip: "", project: nil, mode: "container:web", joined: "web")
        await engine.rename("web", to: "x")
        #expect(try #require(await reason("172.18.0.2")).contains("The container guest"))
    }

    /// The host network and the network of a container that is gone have no address to name anybody by.
    @Test func takingItBackReachesContainersWithoutAnAddress() async throws {
        try await engine.setModelAccess(shop, allowed: false)
        #expect(await reason("192.168.64.5", key: true) == nil)
        await engine.add("host", ip: "", project: shop, mode: "host")
        #expect(try #require(await reason("192.168.64.5", key: true)).contains("cannot tell who is asking"))
        await engine.drop("host")
        await engine.add("orphan", ip: "", project: shop, mode: "container:web", joined: "web")
        #expect(await reason("172.18.0.9", key: true) != nil)
    }

    @Test func nobodyKnownIsRefused() async throws {
        await engine.add("plain", ip: "172.17.0.2", project: nil)
        #expect(try #require(await reason("172.17.0.2")).contains("needs the address with a key"))
        #expect(try #require(await reason("192.168.64.5")).contains("cannot tell who is asking"))
        // Only the image names the project.
        try await engine.setModelAccess(shop, allowed: true)
        await engine.add("liar", ip: "172.17.0.3", project: nil, labels: shop)
        #expect(try #require(await reason("172.17.0.3")).contains("--force-recreate"))
        // A container that ended no longer answers for its address.
        await engine.add("gone", ip: "172.17.0.4", project: shop, status: .exited)
        #expect(await reason("172.17.0.4") != nil)
    }

    @Test func aBrokenRulesFileLetsNobodyIn() async throws {
        let file = engine.paths.root.appendingPathComponent("models/docker-projects.json")
        try PrivateFile.write(Data("{".utf8), to: file)
        await engine.setModelRunnerKey(Self.key)
        await engine.add("llm", ip: "172.18.0.3", project: shop, env: [Self.keyed])
        #expect(try #require(await reason("172.18.0.3")).contains("could not read"))
        #expect(await reason("172.18.0.3", key: true) != nil)
    }

    @Test func theCallerLineIsReadHoweverItArrives() throws {
        for split in [0, 3, 14] {
            let channel = EmbeddedChannel()
            let seen = EventCatcher()
            try channel.pipeline.syncOperations.addHandlers([ModelCallerReader(), seen])
            let bytes = Array(ModelCaller(address: "172.18.0.2", hasKey: false).line) + Array("GET".utf8)
            if split > 0 { try channel.writeInbound(ByteBuffer(bytes: bytes[..<split])) }
            try channel.writeInbound(ByteBuffer(bytes: bytes[split...]))
            #expect(seen.caller == ModelCaller(address: "172.18.0.2", hasKey: false))
            #expect(try channel.readInbound(as: ByteBuffer.self).map { String(buffer: $0) } == "GET")
            try channel.writeInbound(ByteBuffer(string: " /"))
            #expect(try channel.readInbound(as: ByteBuffer.self).map { String(buffer: $0) } == " /")
        }
        let channel = EmbeddedChannel()
        try channel.pipeline.syncOperations.addHandler(ModelCallerReader())
        try? channel.writeInbound(ByteBuffer(string: "GET / HTTP/1.1\r\n"))
        #expect(try channel.readInbound(as: ByteBuffer.self) == nil)
    }

    /// A container cannot name another one: the guard replaces what the request says about the caller.
    @Test func aRequestCannotSayWhoItIs() throws {
        let channel = EmbeddedChannel()
        try channel.pipeline.syncOperations.addHandler(ModelRunnerGuard(access: .init(key: Self.key, port: 52434)))
        channel.pipeline.fireUserInboundEventTriggered(ModelCaller(address: "172.17.0.2", hasKey: false))
        try channel.writeInbound(HTTPServerRequestPart.head(.init(version: .http1_1, method: .POST, uri: "/engines/llama.cpp/v1/chat/completions",
                                                                  headers: ["X-Noodle-Caller": "172.18.0.3 key", "x-noodle-container": "0"])))
        guard case .head(let head)? = try channel.readInbound(as: HTTPServerRequestPart.self) else { Issue.record("no request"); return }
        #expect(head.uri == "/engines/llama.cpp/v1/chat/completions")
        #expect(head.headers["x-noodle-caller"] == ["172.17.0.2 name"] && head.headers["x-noodle-container"] == ["1"])
        #expect(throws: DockerModelRunnerError.self) {
            try ModelRunnerAccess(key: Self.key, port: 52434).target("/models/create", method: .POST, loopback: false, named: true)
        }
    }

    @Test func theNameGoesOnlyWhereItAnswers() async throws {
        var record = Engine.testRecord("web", ip: "172.18.0.2", project: shop)
        #expect(await engine.hosts(record).contains("192.0.2.80 model-runner.docker.internal"))
        // Docker's own advice for Linux means this Mac too; any other address is the person's choice.
        record.hostConfig.ExtraHosts = ["model-runner.docker.internal:host-gateway"]
        #expect(await engine.hosts(record).filter { $0.contains("model-runner") } == ["192.0.2.80 model-runner.docker.internal"])
        record.hostConfig.ExtraHosts = ["model-runner.docker.internal:10.0.0.5"]
        #expect(await engine.hosts(record).filter { $0.contains("model-runner") } == ["10.0.0.5 model-runner.docker.internal"])
        record.hostConfig = HostConfig()
        record.hostConfig.Privileged = true
        #expect(await !engine.hosts(record).contains { $0.contains("model-runner") })
    }
}

private final class EventCatcher: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    var caller: ModelCaller?
    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) { caller = event as? ModelCaller }
}

private extension Engine {
    static func testRecord(_ name: String, ip: String, project: ModelProject?) -> ContainerRecord {
        var record = ContainerRecord(id: name + String(repeating: "0", count: 20), name: name, created: Date(), image: "i", imageID: "x",
                                     config: ContainerConfig(), hostConfig: HostConfig())
        record.requestedProject = project
        record.primaryNetwork = "bridge"
        if !ip.isEmpty { record.endpoints["bridge"] = EndpointRecord(networkID: "n", endpointID: "e", ip: ip) }
        return record
    }

    func add(_ name: String, ip: String, project: ModelProject?, env: [String] = [], mode: String = "bridge", labels: ModelProject? = nil, joined: String? = nil,
             status: ContainerStatus = .running) {
        var record = Self.testRecord(name, ip: ip, project: project)
        record.config.Env = env
        record.hostConfig.NetworkMode = mode
        record.primaryNetwork = mode
        record.joinedNetwork = joined.map { $0 + String(repeating: "0", count: 20) }
        if let labels { record.config.Labels = ["com.docker.compose.project": labels.name, "com.docker.compose.project.working_dir": labels.folder] }
        record.status = status
        containers[record.id] = record
    }

    private func find(_ name: String) -> String { name + String(repeating: "0", count: 20) }
    func rename(_ name: String, to new: String) { containers[find(name)]?.name = new }
    func drop(_ name: String) { containers[find(name)] = nil }

    func hosts(_ record: ContainerRecord) -> [String] { hostsFile(ContainerSpec(), record, primary: record.endpoints["bridge"], links: []) }
}
