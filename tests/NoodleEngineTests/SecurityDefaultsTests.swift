import Foundation
import Testing
@testable import NoodleCLI
@testable import NoodleEngine

@Suite struct SecurityDefaultsTests {
    @Test func newKubernetesClustersStartWithSharedFoldersOff() {
        #expect(k8sSharedFoldersDefault == false)
    }

    @Test func nameRouterServesOnlyItsOwnSuffixes() {
        for ok in ["app.localhost", "api.app.localhost", "app.noodle.local"] { #expect(NameRouter.servesHost(ok), "\(ok)") }
        for bad in ["", "localhost", "evil.example.com", "app.localhost.evil.com", "127.0.0.1", "app.local", "notlocalhost"] {
            #expect(!NameRouter.servesHost(bad), "\(bad)")
        }
    }

    @Test func updateEnvironmentOverridesAreDebugOnly() {
        let value = updateEnvOverride("NOODLE_UPDATE_FEED_BASE", from: ["NOODLE_UPDATE_FEED_BASE": "http://x"])
        #if DEBUG
        #expect(value == "http://x")
        #else
        #expect(value == nil)
        #endif
    }
}
