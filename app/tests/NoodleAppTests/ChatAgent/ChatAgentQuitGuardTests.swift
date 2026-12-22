import Testing
@testable import NoodleApp

@Suite struct ChatAgentQuitGuardTests {
    @Test func asksOnlyForUnappliedChangesWhenThePersonQuits() {
        #expect(ChatAgentQuitGuard.needsConfirmation(unappliedWork: true, appIsRelaunching: false, demo: false))
        #expect(!ChatAgentQuitGuard.needsConfirmation(unappliedWork: false, appIsRelaunching: false, demo: false))
        #expect(!ChatAgentQuitGuard.needsConfirmation(unappliedWork: true, appIsRelaunching: true, demo: false))
        #expect(!ChatAgentQuitGuard.needsConfirmation(unappliedWork: true, appIsRelaunching: false, demo: true))
    }
}
