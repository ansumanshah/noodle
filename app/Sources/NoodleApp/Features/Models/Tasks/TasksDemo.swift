import Foundation
import NoodleAgent
import NoodleModels

/// The demo page: one task to review, one refused a site, one applied. Nothing runs.
@MainActor enum TasksDemo {
    static let patch = """
    diff --git a/src/checkout.js b/src/checkout.js
    --- a/src/checkout.js
    +++ b/src/checkout.js
    @@ -12,3 +12,3 @@
     export function total(cart) {
    -  return cart.items.reduce((sum, item) => sum + item.price)
    +  return cart.items.reduce((sum, item) => sum + item.price, 0)
     }

    """

    static func task(_ id: String, _ text: String, _ status: AgentRunStatus, spent: Double, files: [String] = [], blocked: [String] = [], summary: String? = nil, local: String? = nil) -> AgentRunMeta {
        var made = AgentRunMeta(id: id, folder: "/Users/me/shop", task: text, model: local ?? AgentSandbox.defaultModel, budgetUSD: 1, timeoutSeconds: 1200, cpus: 2,
                                memoryMiB: 2048, allowHosts: [], image: AgentSandbox.defaultImage, status: status, startedAt: Date(timeIntervalSince1970: 1_798_000_000))
        (made.gatewaySpentUSD, made.filesChanged, made.blockedEgress, made.summary) = (spent, files, blocked, summary)
        made.local = local == nil ? nil : true
        return made
    }

    static let store: TasksStore = {
        let store = TasksStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("noodle-tasks-demo"), secrets: .memory(), demo: true)
        store.sandboxes = [.claude]
        store.localModels = [LocalModel(id: "qwen3.5-4b", name: "Qwen 3.5 4B", bytes: 3_060_000_000, installed: true, downloadable: true, backend: .mlx)]
        store.tasks = [
            task("20261225-101500-a1b2", "Fix the failing checkout test", .succeeded, spent: 0.41, files: ["src/checkout.js"], blocked: ["fonts.example.com:443"],
                 summary: "An empty cart made the total fail. It now starts from zero, and the test passes."),
            task("20261225-093000-c3d4", "Update the README for the new flags", .applied, spent: 0, files: ["README.md"], local: "qwen3.5-4b"),
            task("20261224-170000-e5f6", "Move the API to the new router", .budgetExceeded, spent: 1.02, files: ["src/api.js", "src/router.js"]),
        ]
        return store
    }()
}
