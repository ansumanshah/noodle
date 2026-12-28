import Testing
@testable import NoodleCLI

/// Where the `noodle` command looks for the engine.
@Suite struct EnginePlacesTests {
    @Test func aCopyOfTheCommandStillFindsTheInstalledApp() {
        #expect(noodledPlaces(beside: "/Users/me/.local/bin", home: "/Users/me") == [
            "/Users/me/.local/bin/noodled", "/Users/me/.local/MacOS/noodled", "/Applications/Noodle.app/Contents/MacOS/noodled", "/Users/me/Applications/Noodle.app/Contents/MacOS/noodled",
        ])
    }

    @Test func theAppsOwnEngineComesBeforeAnother() {
        #expect(noodledPlaces(beside: "/Volumes/Test/Noodle.app/Contents/Helpers", home: "/Users/me")[1] == "/Volumes/Test/Noodle.app/Contents/MacOS/noodled")
    }
}
