import Foundation
import NoodleCore
import Testing
@testable import NoodleCLI

@Suite struct KubernetesArgoTests {
    @Test func anApplicationIsFoundByNameAndTwoOfTheSameNameAreToldApart() throws {
        let apps = [ArgoApp(namespace: "argocd", name: "web", sync: "Synced", health: "Healthy"), ArgoApp(namespace: "team", name: "web", sync: "Synced", health: "Healthy"),
                    ArgoApp(namespace: "argocd", name: "api", sync: "Synced", health: "Healthy")]
        #expect(try KubernetesArgo.find("api", in: apps).name == "api")
        #expect(try KubernetesArgo.find("team/web", in: apps).namespace == "team")
        #expect(throws: CLIError.self) { try KubernetesArgo.find("web", in: apps) }
        #expect(throws: CLIError.self) { try KubernetesArgo.find("nope", in: apps) }
    }

    @Test func aClusterWithoutArgoIsNotAnErrorAndSyncKeepsWhatGitDropped() throws {
        #expect(KubernetesArgo.isMissing("error: the server doesn't have a resource type \"applications\"") && !KubernetesArgo.isMissing("Unable to connect to the server"))
        let app = ArgoApp(namespace: "argocd", name: "web", sync: "OutOfSync", health: "Healthy", options: ["CreateNamespace=true"])
        let patch = try #require(try JSONSerialization.jsonObject(with: Data(KubernetesArgo.patch(app).utf8)) as? [String: [String: Any]])
        #expect((patch["operation"]?["sync"] as? [String: Any])?["prune"] as? Bool == false)
        #expect((patch["operation"]?["sync"] as? [String: Any])?["syncOptions"] as? [String] == ["CreateNamespace=true"])
    }
}
