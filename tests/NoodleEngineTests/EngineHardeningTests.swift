import Foundation
import Testing
@testable import NoodleEngine
@testable import NoodleCore

@Suite struct EngineHardeningTests {
    @Test func emptyIPRangeIsRejectedAndAllocateDoesNotTrap() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths)
        try await engine.start()
        for range in ["10.9.0.255/32", "10.9.0.0/32"] {
            var n = NetworkCreateRequest(); n.Name = "r"; n.IPAM.Config = [IPAMPool(Subnet: "10.9.0.0/24", IPRange: range)]
            await #expect(throws: EngineError.self) { _ = try await engine.createNetwork(n) }
        }
        let net = try #require(IPv4Net(cidr: "10.9.0.0/24"))
        var ipam = IPAM(net: net, gateway: nil, range: IPv4Net(cidr: "10.9.0.255/32", prefixes: 1...32), label: "x")
        #expect(throws: EngineError.self) { try ipam.allocate(for: "a") }
        await engine.shutdown()
    }

    @Test func hostileExposedPortsDoNotTrapInspectOrPorts() async throws {
        var config = ContainerConfig()
        config.ExposedPorts = ["": EmptyStruct(), "/": EmptyStruct(), "8080/tcp": EmptyStruct()]
        var record = ContainerRecord(id: "a", name: "a", created: Date(), image: "i", imageID: "x", config: config, hostConfig: HostConfig())
        record.ports = ["/": [], "": []]
        let ports = await Engine(paths: tempPaths()).ports(record)
        #expect(ports.map(\.PrivatePort) == [8080])
    }

    @Test func subMillisecondHealthDurationsAreRejected() throws {
        var h = HealthConfig()
        try Engine.validateHealthcheck(h)
        h.Interval = 5_000_000; h.Timeout = 0
        try Engine.validateHealthcheck(h)
        h.StartPeriod = 999_999
        #expect(throws: EngineError.self) { try Engine.validateHealthcheck(h) }
        h.StartPeriod = nil; h.Interval = 1
        #expect(throws: EngineError.self) { try Engine.validateHealthcheck(h) }
    }
}

@Suite struct EngineRaceTests {
    private func createTiny(_ engine: Engine) async throws -> String {
        let req = try JSONDecoder().decode(ContainerCreateRequest.self, from: Data(#"{"Image":"tiny"}"#.utf8))
        return try await engine.createContainer(name: nil, request: req).id
    }

    @Test func createWaitsForAnImageRemovalInFlight() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths)
        try await engine.start()
        _ = try await makeImage(engine)
        await engine.setImageRemovals(1)
        let finished = LockedFlag()
        let create = Task { let id = try await createTiny(engine); finished.set(); return id }
        try await Task.sleep(for: .milliseconds(200))
        #expect(!finished.value)
        await engine.endImageRemoval()
        _ = try await create.value
        await engine.shutdown()
    }

    @Test func createGivesUpWith409WhenARemovalStalls() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths)
        try await engine.start()
        _ = try await makeImage(engine)
        await engine.setImageRemovals(1)
        await engine.setRemovalWaitLimit(.milliseconds(100))
        await #expect(throws: EngineError.self) { _ = try await createTiny(engine) }
        await engine.shutdown()
    }

    @Test func createFailsWith404WhenTheInFlightRemovalTookItsImage() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths)
        try await engine.start()
        _ = try await makeImage(engine)
        await engine.setImageRemovals(1)
        let create = Task { try await createTiny(engine) }
        try await Task.sleep(for: .milliseconds(100))
        _ = try await engine.removeImage("tiny", force: true)
        await engine.endImageRemoval()
        await #expect(throws: EngineError.self) { _ = try await create.value }
        await engine.shutdown()
    }

    @Test func waitRemovedReturnsOnlyAfterRemoval() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths)
        try await engine.start()
        _ = try await makeImage(engine)
        let id = try await createTiny(engine)
        let finished = LockedFlag()
        let waiter = Task { _ = try await engine.waitContainer(id, condition: "removed"); finished.set() }
        try await Task.sleep(for: .milliseconds(200))
        #expect(!finished.value)
        try await engine.removeContainer(id)
        _ = try await waiter.value
        #expect(finished.value)
        #expect(await engine.containers[id] == nil)
        await engine.shutdown()
    }

    @Test func removedWaitReturnsTheRemovalResultNotAnEarlierExit() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths)
        try await engine.start()
        _ = try await makeImage(engine)
        let id = try await createTiny(engine)
        let waiter = Task { try await engine.waitContainer(id, condition: "removed") }
        try await Task.sleep(for: .milliseconds(200))
        await engine.resumeWaiters(id, WaitResult(StatusCode: 7, Error: nil))   // an earlier run exits with 7
        try await Task.sleep(for: .milliseconds(200))
        try await engine.removeContainer(id)
        #expect(try await waiter.value.StatusCode == 0)
        await engine.shutdown()
    }

    @Test func imageHealthcheckIntervalIsValidatedAtCreate() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths)
        try await engine.start()
        var cfg = try await makeImage(engine).config
        var h = ImageConfig.Health(); h.test = ["CMD", "true"]; h.interval = 1
        cfg.config?.healthcheck = h
        _ = try await engine.imageStore.register(config: cfg, layers: try await engine.imageStore.resolve("tiny").layers, tags: ["tiny:latest"])
        await #expect(throws: EngineError.self) { _ = try await createTiny(engine) }
        await engine.shutdown()
    }

    @Test func finishedExecsSurviveCountEvictionDuringGraceAndFinishIsIdempotent() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths)
        try await engine.start()
        _ = try await makeImage(engine)
        let id = try await createTiny(engine)
        for i in 0..<60 { await engine.registerExec("e\(i)", in: id); await engine.execFinished("e\(i)", code: i) }
        #expect(try await engine.inspectExec("e0").ExitCode == 0)
        await engine.execFinished("e1", code: 99)   // second finish is ignored
        #expect(try await engine.inspectExec("e1").ExitCode == 1)
        await engine.expireExecGrace("e0")
        await engine.registerExec("e61", in: id); await engine.execFinished("e61", code: 0)
        await #expect(throws: EngineError.self) { _ = try await engine.inspectExec("e0") }
        await engine.shutdown()
    }

    @Test func finishedExecLeavesExecIDs() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths)
        try await engine.start()
        _ = try await makeImage(engine)
        let id = try await createTiny(engine)
        await engine.registerExec("e1", in: id)
        #expect(try await engine.inspectContainer(id).ExecIDs == ["e1"])
        await engine.execFinished("e1", code: 0)
        #expect(try await engine.inspectContainer(id).ExecIDs == nil)
        await engine.shutdown()
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock(); private var flag = false
    var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    func set() { lock.lock(); flag = true; lock.unlock() }
}

private extension Engine {
    func setImageRemovals(_ n: Int) { imageRemovals = n }
    func setRemovalWaitLimit(_ d: Duration) { imageRemovalWaitLimit = d }
    func expireExecGrace(_ id: String) { execs[id]?.finished = Date(timeIntervalSinceNow: -3600) }
    func registerExec(_ id: String, in container: String) {
        containers[container]?.execIDs.append(id)
        execs[id] = ExecRecord(id: id, containerID: container, config: ExecConfig())
    }
}
