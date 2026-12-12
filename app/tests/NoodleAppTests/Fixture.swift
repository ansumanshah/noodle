import Foundation
import Testing
@testable import NoodleApp

/// Fixed demo setup for view tests, the same on every run and in any order:
/// one throwaway NOODLE_HOME per test process (removed at exit), UTC, and a fresh demo `AppEnvironment` per test.
@MainActor
enum Fixture {
    /// Process-wide settings that app code reads through `AppEnvironment.shared` and `DemoFlags`. Touch it before
    /// anything reads them; `env()` does.
    nonisolated static let home: URL = {
        setenv("NOODLE_DEMO", "1", 0)   // keep NOODLE_DEMO=empty for the empty-state suite
        setenv("NOODLE_NO_ACTIVATE", "1", 1)
        setenv("TZ", "UTC", 1)
        tzset()
        NSTimeZone.default = TimeZone(identifier: "UTC") ?? .gmt
        let home = homePath()
        try? FileManager.default.removeItem(at: home)
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let sampleLog = "2026-11-10T08:00:00Z noodled started\n2026-11-10T08:00:01Z ready for requests\n"
        try? sampleLog.write(to: home.appendingPathComponent("noodled.log"), atomically: true, encoding: .utf8)
        setenv("NOODLE_HOME", home.path, 1)
        atexit { try? FileManager.default.removeItem(at: Fixture.homePath()) }
        return home
    }()

    nonisolated private static func homePath() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("noodle-tests-\(getpid())", isDirectory: true)
    }

    static let locale = Locale(identifier: "en_US")
    static let timeZone = TimeZone(identifier: "UTC") ?? .gmt

    /// The demo mode this process runs: `NOODLE_DEMO=empty` gives every page nothing to show.
    static var demoMode: DemoDocker.Mode { ProcessInfo.processInfo.environment["NOODLE_DEMO"] == "empty" ? .empty : .normal }

    /// A new demo environment, not yet loaded: nothing it holds is shared with another test.
    static func env(_ mode: DemoDocker.Mode? = nil) -> AppEnvironment {
        _ = home
        _ = AppEnvironment.shared   // app code that reads the shared environment sees the same demo flags
        let env = AppEnvironment(service: DemoDocker(mode: mode ?? demoMode), demo: true)
        env.connection.setupDone = true
        env.connection.setupCompleted = true
        return env
    }

    /// A new demo environment with the demo daemon's containers, images, volumes, networks and runners loaded.
    static func loaded(_ mode: DemoDocker.Mode? = nil) async -> AppEnvironment {
        let env = env(mode)
        await env.sync.refreshNow()
        env.runnerRepos.reload(env: env)
        return env
    }
}
