import Foundation
import NoodleCore
import Testing

@Suite struct ArgoAppTests {
    private func apps(_ items: String) throws -> [ArgoApp] { try #require(ArgoApp.list(Data("{\"items\":[\(items)]}".utf8))) }

    @Test func anApplicationSaysWhereItComesFromAndHowItIs() throws {
        let app = try #require(try apps(#"""
            {"metadata":{"name":"web","namespace":"argocd"},"spec":{"source":{"repoURL":"https://me:secret@github.com/example/deploy.git","path":"web","targetRevision":"HEAD"},"syncPolicy":{"syncOptions":["CreateNamespace=true"]}},
             "status":{"sync":{"status":"OutOfSync","revision":"41d07ae0c1d2e3f405162738495a6b7c8d9e0f10"},"health":{"status":"Healthy"},"operationState":{"phase":"Succeeded","message":"done"}}}
            """#).first)
        #expect(app == ArgoApp(namespace: "argocd", name: "web", sync: "OutOfSync", health: "Healthy", source: "github.com/example/deploy · web", revision: "41d07ae", options: ["CreateNamespace=true"]))
    }

    @Test func aFailedOrRunningSyncAndSeveralSourcesAreUnderstood() throws {
        let made = try apps(#"""
            {"metadata":{"name":"b","namespace":"argocd"},"spec":{"sources":[{"repoURL":"https://charts.example","chart":"redis"}]},"status":{"sync":{"status":"Synced","revisions":["1.2.3"]},"health":{"status":"Degraded"},"operationState":{"phase":"Failed","message":"no such image"}}},
            {"metadata":{"name":"a","namespace":"argocd"},"spec":{},"operation":{"sync":{}},"status":{}},
            {"metadata":{}}
            """#)
        #expect(made.map(\.name) == ["a", "b"])
        #expect(made[0].isSyncing && made[0].sync == "Unknown" && made[0].health == "Unknown")
        #expect(made[1].source == "charts.example · redis" && made[1].revision == "1.2.3" && made[1].problem == "no such image" && !made[1].isSyncing)
        #expect(ArgoApp.list(Data("error".utf8)) == nil)
    }
}
