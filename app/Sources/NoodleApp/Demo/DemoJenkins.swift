import Foundation
import NoodleRunners

enum DemoJenkins {
    @MainActor static func store() -> JenkinsStore {
        let secrets = ToolServerSecrets.memory(), now = Date.now
        let made: [JenkinsBuild] = [
            .init(job: ["shop", "main"], number: 214, result: .running, started: now - 95, seconds: 95),
            .init(job: ["shop", "feature%2Fcheckout"], number: 8, result: .failed, started: now - 1500, seconds: 312),
            .init(job: ["nightly backup"], number: 91, result: .passed, started: now - 27_000, seconds: 744),
            .init(job: ["shop", "main"], number: 213, result: .passed, started: now - 31_000, seconds: 401),
            .init(job: ["load test"], number: 12, result: .unstable, started: now - 90_000, seconds: 1870),
        ]
        let store = JenkinsStore(secrets: secrets, outside: .init(builds: { _ in made }, log: { _, _ in log }, nearby: { [] }), demo: true)
        if !DemoFlags.empty { store.showDemo(made) }
        return store
    }
    static let log = """
        [Pipeline] sh
        + bun run test
        cart.test.ts: 41 pass
        checkout.test.ts: 17 pass
        [Pipeline] End of Pipeline
        """
}
