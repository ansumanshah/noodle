import Foundation
import Testing
@testable import NoodleCore
@testable import NoodleEngine

/// Nobody joins a container that has an egress policy, without a VM. In real containers: tests/e2e/exec.sh.
@Suite struct EgressPolicyJoinTests {
    @Test func aContainerWithAnEgressPolicyLetsNoneJoin() async throws {
        let paths = tempPaths(); defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths, settings: VMSettings(cpus: 2, memoryMiB: 1024))
        try await engine.start()
        _ = try await makeImage(engine)
        func create(_ name: String, _ change: (inout ContainerCreateRequest) -> Void) async throws -> String {
            var request = ContainerCreateRequest(); request.config.Image = "tiny"
            change(&request)
            return try await engine.createContainer(name: name, request: request).id
        }
        _ = try await create("sandbox") { $0.config.Labels = [GuestEgressRule.label: "10.0.0.2:443"] }
        _ = try await create("plain") { _ in }
        for owner in ["network", "pid"] {
            let error = await #expect(throws: EngineError.self) {
                _ = try await create("joins-\(owner)") {
                    if owner == "pid" { $0.hostConfig.PidMode = "container:sandbox" } else { $0.hostConfig.NetworkMode = "container:sandbox" }
                }
            }
            #expect(error?.description.contains("sandbox has an egress policy") == true)
        }
        let joining = await #expect(throws: EngineError.self) {
            _ = try await create("sandbox-in-plain") {
                $0.config.Labels = [GuestEgressRule.label: ""]; $0.hostConfig.PidMode = "container:plain"
            }
        }
        #expect(joining?.description.contains("cannot be combined with --pid") == true)
        // The name can go to a sandbox after the container that joins it was made. Its files stay readable; it does not start.
        let id = try await create("early") { $0.hostConfig.PidMode = "container:plain" }
        try await engine.checkStart(id)
        try await engine.addLabel("plain", GuestEgressRule.label)
        await #expect(throws: EngineError.self) { try await engine.checkStart(id) }
        #expect(try await engine.specForReading(id).pidMode.hasPrefix("container:"))
        await engine.shutdown()
    }
}

private extension Engine {
    func checkStart(_ id: String) throws { try refuseJoiningPolicy(try record(id)) }
    func specForReading(_ id: String) throws -> ContainerSpec { try buildSpec(try record(id), primary: nil, net: nil) }
    func addLabel(_ name: String, _ label: String) throws { containers[try resolveContainerID(name)]?.config.Labels = [label: ""] }
}
