import Foundation
import Testing
@testable import NoodleApp

@Suite struct FirstUserPolishTests {
    @Test func jobCountAgrees() {
        #expect(Fmt.count(1, "job") == "1 job")
        #expect(Fmt.count(2, "job") == "2 jobs")
    }

    @MainActor @Test func appsShowTheirCatalogNameNotTheProject() throws {
        let app = try #require(AICatalog.shared.apps.first)
        #expect(AIAppsStore.title(forProject: app.project) == app.name)
        #expect(AIAppsStore.title(forProject: "my-stack") == "my-stack")
    }

    @MainActor @Test func kubernetesPortsCollapse() {
        #expect(KubernetesPorts.summary([80, 443]) == "80, 443")
        #expect(KubernetesPorts.summary(Array(1...21)) == "1, 2, 3, 4 and 17 more")
    }

    @Test func messageActionsByRole() {
        #expect(ModelMessageAction.available(role: .user, isLast: true) == [.copy, .edit, .delete])
        #expect(ModelMessageAction.available(role: .user, isLast: false) == [.copy, .edit, .delete])
        #expect(ModelMessageAction.available(role: .assistant, isLast: false) == [.copy, .delete])
        #expect(ModelMessageAction.available(role: .assistant, isLast: true) == [.copy, .regenerate, .delete])
    }
}
