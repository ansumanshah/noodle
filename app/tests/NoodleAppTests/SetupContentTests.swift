import Foundation
import SwiftUI
import Testing
@testable import NoodleApp

/// Setup, recovery and uninstall screens, read from the view tree.
@MainActor @Suite struct SetupContentTests {
    @Test func uninstallConfirmation() {
        let env = Fixture.env()
        let flow = UninstallFlow { _ in .init(code: 0, output: "Fixture only") }
        ViewText(UninstallNoodleSheet(env: env, flow: flow), "setup-uninstall").expect(
            shows: ["Uninstall Noodle?", "LaunchAgents", "Docker context", "CLI", "PATH block",
                    "Also delete containers, images and volumes", "Keeps the Noodle data folder", "Cancel",
                    env.paths.root.lastPathComponent])
        #expect(!flow.deleteData)
    }

    @Test func incompleteInstalledAssistantKeepsDaemonRecoveryActions() {
        let env = AppEnvironment(service: DemoDocker(mode: .down), demo: true)
        env.connection.phase = .down("Fixture stopped")
        env.connection.setupDone = true
        env.connection.setupCompleted = false
        ViewText(DaemonDownView(env: env, message: "Fixture stopped").environment(\.productTone, WorkspaceStyle.containers),
                 "setup-incomplete-daemon-recovery").expect(shows: ["Start Noodle Containers", "Start", "Set Up Noodle"])
    }

    @Test func selectedDataDeletionNamesFolderAndWarnsAboutEveryFile() {
        let env = Fixture.env()
        let flow = UninstallFlow { _ in .init(code: 0, output: "Fixture only") }
        flow.deleteData = true
        ViewText(UninstallNoodleSheet(env: env, flow: flow), "setup-uninstall-delete-data").expect(
            shows: [env.paths.root.lastPathComponent, "Permanently deletes everything in this folder", "including any files you placed there"])
    }

    @Test func uninstallResultIsVisibleBeforeQuitting() async {
        let flow = UninstallFlow { _ in .init(code: 0, output: "Kept data in fixture-home") }
        await flow.uninstall()
        ViewText(UninstallNoodleSheet(env: Fixture.env(), flow: flow), "setup-uninstall-result")
            .expect(shows: ["Noodle is uninstalled", "Kept data", "Quit Noodle"])
    }

    @Test func finaleShowsComposeProblemWithoutBlockingDone() throws {
        _ = Fixture.home
        let flow = try #require(SetupPreview.flow(named: "done"))
        flow.composeCheck = .failed("compose unavailable")
        ViewText(SetupSheetContent(flow: flow, close: { _ in }), "setup-compose-failed")
            .expect(shows: ["Hello from Noodle", "compose up", "Compose needs attention", "Done"])
    }

    @Test func emptyContainersAndFooterOfferSetupUntilDone() {
        let env = Fixture.env(.empty)
        env.connection.phase = .up
        env.connection.setupCompleted = false
        env.nav.route = .containers
        env.containers.apply([])
        ViewText(ContainersPage(env: env), "setup-reentry-containers").expect(shows: ["Set Up Noodle"])
        ViewText(StatusFooter(env: env), "setup-reentry-footer").expect(shows: ["Set Up Noodle"])
        env.connection.setupCompleted = true
        ViewText(ContainersPage(env: env), "setup-completed-containers").expect(hides: ["Set Up Noodle"])
        ViewText(StatusFooter(env: env), "setup-completed-footer").expect(hides: ["Set Up Noodle"])
    }
}
