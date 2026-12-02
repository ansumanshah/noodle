import SwiftUI
import Testing
@testable import NoodleApp

/// Every page with nothing in it, in the full window. Runs only when the process starts with `NOODLE_DEMO=empty`,
/// because the machines and Kubernetes demos read that flag process-wide:
///
///     NOODLE_DEMO=empty swift test --package-path app --filter EmptyPagesContentTests
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["NOODLE_DEMO"] == "empty"))
struct EmptyPagesContentTests {
    private func shot(_ route: Route, platform: MachinePlatform = .linux, shows: [String],
                      sourceLocation: SourceLocation = #_sourceLocation) async {
        let env = Fixture.env(.empty)
        env.nav.route = route
        env.nav.machinePlatform = platform
        await env.sync.refreshNow()
        let name = "empty-\(route.rawValue)" + (platform == .macOS ? "-macos" : "")
        ViewText(RootView(env: env), name, sourceLocation: sourceLocation).expect(shows: shows, sourceLocation: sourceLocation)
    }

    @Test func overview() async { await shot(.overview, shows: ["Overview"]) }
    @Test func containers() async { await shot(.containers, shows: ["No containers"]) }
    @Test func images() async { await shot(.images, shows: ["No images"]) }
    @Test func volumes() async { await shot(.volumes, shows: ["No volumes"]) }
    @Test func networks() async { await shot(.networks, shows: ["Networks"]) }
    @Test func linuxMachines() async { await shot(.machines, shows: ["New Machine"]) }
    @Test func macMachines() async { await shot(.machines, platform: .macOS, shows: ["macOS"]) }
    @Test func kubernetes() async { await shot(.kubernetes, shows: ["Kubernetes"]) }
    @Test func builds() async { await shot(.builds, shows: ["No builds yet"]) }
    @Test func chat() async { await shot(.chat, shows: ["Models", "Chat"]) }
    @Test func library() async { await shot(.library, shows: ["Library", "Download"]) }
    @Test func connections() async { await shot(.connections, shows: ["Connections"]) }
}
