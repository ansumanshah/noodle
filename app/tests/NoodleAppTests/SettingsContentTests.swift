import SwiftUI
import Testing
@testable import NoodleApp

/// Every Settings page shows its sections, read from the view tree.
@MainActor @Suite struct SettingsContentTests {
    private func page(_ view: some View, _ name: String, shows: [String], sourceLocation: SourceLocation = #_sourceLocation) {
        PageContentTests.page(view, name, shows: shows, sourceLocation: sourceLocation)
    }

    @Test func docker() async {
        let env = await Fixture.loaded()
        page(DockerSettings(env: env), "settings-docker", shows: ["Docker CLI", "Context", "Build cache", "Signed-in registries"])
        #expect(env.connection.dockerTarget == "Noodle", "settings-docker: docker target is \(env.connection.dockerTarget ?? "nil")")
    }

    @Test func importFromAnotherEngine() {
        page(ImportSettings(env: Fixture.env()), "settings-import", shows: ["Import from another engine", "Images", "Volumes", "Containers"])
    }

    @Test func diagnostics() {
        page(DiagnosticsSettings(env: Fixture.env()), "settings-diagnostics", shows: ["Engine", "recent lines", "Save Report"])
    }

    @Test func resources() {
        page(ResourcesSettings(env: Fixture.env()), "settings-resources", shows: ["Containers can use", "Processors", "Memory", "Save"])
    }

    @Test func fileSharing() {
        page(SharingSettings(env: Fixture.env()), "settings-sharing", shows: ["Approved folders", "No approved folders", "Add Folder"])
    }

    @Test func appearance() {
        page(AppearanceSettings(), "settings-appearance", shows: ["Font size", "Show timestamps"])
    }

    @Test func networkPublicLinksFinderProxy() {
        page(SettingsNetworkSections(env: Fixture.env()), "settings-network",
             shows: ["Local names", "Public links", "No public links", "Finder view", "Enable Finder view", "Status", "Proxy", "Mode",
                     "Pass proxy to new containers", "Preview only"])
    }

    @Test func updates() {
        page(UpdatesSettings(env: Fixture.env()), "settings-updates", shows: ["Version", "Status"])
    }
}
