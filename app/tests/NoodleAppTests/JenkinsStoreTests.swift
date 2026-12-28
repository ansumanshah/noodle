import Foundation
import NoodleRunners
import Testing
@testable import NoodleApp

@MainActor @Suite struct JenkinsStoreTests {
    private static let build = JenkinsBuild(job: ["web"], number: 1, result: .passed, started: .now, seconds: 3)

    @Test func aJenkinsIsRememberedOnlyOnceItAnswers() async throws {
        let secrets = ToolServerSecrets.memory(), build = Self.build
        let store = JenkinsStore(secrets: secrets, outside: .init(builds: { server in
            guard server.token == "right" else { throw ServiceProblem("no", needsSignIn: true) }
            return [build]
        }, log: { _, _ in "done" }, nearby: { [] }))
        await #expect(throws: ServiceProblem.self) { try await store.connect("localhost:8080", user: "sam", token: "wrong") }
        #expect(store.server == nil && JenkinsStore(secrets: secrets).server == nil)
        try await store.connect("localhost:8080", user: "sam", token: "right")
        await store.loadLog(build)
        #expect(store.builds == [build] && store.log?.text == "done" && JenkinsStore(secrets: secrets).server == store.server)
        try store.disconnect()
        #expect(store.builds == nil && store.log == nil && JenkinsStore(secrets: secrets).server == nil)
    }

    @Test func oneFailedReadKeepsTheBuildsOnThePage() async throws {
        nonisolated(unsafe) var works = true
        let build = Self.build
        let store = JenkinsStore(secrets: .memory(), outside: .init(builds: { _ in if works { return [build] }; throw ServiceProblem("away") }, log: { _, _ in "" }, nearby: { [] }))
        try await store.connect("localhost:8080")
        works = false
        await store.refresh()
        #expect(store.builds == [build] && store.problem?.errorDescription == "away")
        works = true
        await store.refresh()
        #expect(store.problem == nil)
    }

    @Test func aSlowConnectNeverReplacesANewerOne() async throws {
        let build = Self.build, secrets = ToolServerSecrets.memory()
        let store = JenkinsStore(secrets: secrets, outside: .init(builds: { server in
            if server.url.port == 1 { try? await Task.sleep(for: .milliseconds(200)) }
            return [build]
        }, log: { _, _ in "" }, nearby: { [] }))
        let slow = Task { try await store.connect("localhost:1") }
        try await Task.sleep(for: .milliseconds(30))
        try await store.connect("localhost:2")
        await #expect(throws: CancellationError.self) { try await slow.value }
        #expect(store.server?.url.port == 2 && JenkinsStore(secrets: secrets).server?.url.port == 2)
    }

    @Test func aRefusedTokenIsNotTriedAgainAndAgain() async throws {
        nonisolated(unsafe) var asked = 0
        let store = JenkinsStore(secrets: .memory(), outside: .init(builds: { _ in asked += 1; if asked > 1 { throw ServiceProblem("no", needsSignIn: true) }; return [] }, log: { _, _ in "" }, nearby: { [] }))
        try await store.connect("localhost:8080")
        for _ in 0..<3 { await store.refresh() }
        #expect(asked == 2 && store.problem?.needsSignIn == true)
    }

    @Test func aJenkinsInNoodleIsFoundByItsImageAndPort() {
        func made(_ image: String, _ ip: String = "127.0.0.1", _ port: Int = 8080) -> JenkinsStore.Nearby? {
            .init(ContainerSummary(id: "a", names: ["/ci"], image: image, state: "running", status: "", created: 0, ports: [.init(ip: ip, privatePort: port, publicPort: 9090, type: "tcp")], labels: [:]))
        }
        #expect(made("jenkins/jenkins:lts")?.address == "http://127.0.0.1:9090")
        #expect(made("jenkins/inbound-agent") == nil && made("nginx") == nil && made("jenkins/jenkins", "192.168.1.4") == nil && made("jenkins/jenkins", "127.0.0.1", 50000) == nil)
    }
}
