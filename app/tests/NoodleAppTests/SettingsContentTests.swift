import NoodleCore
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
             shows: ["Local names", "Public links", "No public links", "Finder view", "Show Noodle in Finder", "Status", "Proxy", "Mode",
                     "Pass proxy to new containers", "Preview only"])
    }

    @Test func privacy() {
        page(PrivacySettings(env: Fixture.env()), "settings-privacy", shows: ["Databases opened", "No database was opened yet."])
        page(Self.managed(Fixture.env()), "settings-privacy-managed",
             shows: ["Set by your company", "Cloud AI", "db.example.com", "This Mac only", "By your company", "plume · db.example.com", "PostgreSQL, in the app", "Not allowed by your company"])
    }

    static func managed(_ env: AppEnvironment) -> PrivacySettings {
        let time = Date(timeIntervalSince1970: 1_798_360_000)
        let values: [CompanySettings.Key: Any] = [.cloudAI: true, .databaseCommands: true, .allowedDatabases: ["db.example.com", "*.staging.example.com"], .publicLinks: true, .localPorts: true, .updates: true]
        return PrivacySettings(env: env, company: CompanySettings { values[$0] }, openings: [
            .init(time: time, by: .app, kind: "PostgreSQL", host: "db.example.com", database: "plume", allowed: true),
            .init(time: time - 900, by: .agent, kind: "Redis", host: "cache.example.com", database: "0", allowed: false),
            .init(time: time - 86_400, by: .command, kind: "SQLite", host: "", database: "/Users/me/shop.db", allowed: true),
        ])
    }

    @Test func updates() {
        page(UpdatesSettings(env: Fixture.env()), "settings-updates", shows: ["Version", "Status"])
    }
}
