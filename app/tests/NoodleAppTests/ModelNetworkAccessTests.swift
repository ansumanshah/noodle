import Foundation
import NoodleModels
import Testing
@testable import NoodleApp

/// The Other devices switch: off by default, changes only through the command, and never claims a state it did not reach.
@MainActor @Suite struct ModelNetworkAccessTests {
    private final class Commands { var ran: [[String]] = [] }

    /// Stands in for `noodle model`: `network on|off` writes the real setting file, unless `fails`.
    private func access(_ root: URL, _ commands: Commands, fails: Bool = false) -> ModelNetworkAccess {
        ModelNetworkAccess(demo: false, root: root) { arguments, _ in
            commands.ran.append(arguments)
            switch arguments {
            case ["model", "network", "--json"]:
                return .init(code: 0, output: #"{"enabled":true,"url":"http://mac.local:11345/v1","ipURL":"http://10.0.0.2:11345/v1"}"#)
            case ["model", "key"]: return .init(code: 0, output: "secret\n")
            default:
                if fails { return .init(code: 1, output: "noodle: the server did not restart\n") }
                try? ModelNetworkSetting.set(arguments.last == "on", root: root)
                return .init(code: 0, output: "")
            }
        }
    }

    private func home() throws -> URL {
        let root = testFolder.appendingPathComponent("noodle-network-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("models"), withIntermediateDirectories: true)
        return root
    }

    @Test func offByDefaultAndShowsNothingUntilTurnedOn() async throws {
        let root = try home(), commands = Commands()
        defer { try? FileManager.default.removeItem(at: root) }
        let access = access(root, commands)
        await access.load()
        #expect(!access.on && access.url == nil && access.key.isEmpty && commands.ran.isEmpty)
        await access.set(true)
        #expect(access.on && access.url?.host == "mac.local" && access.ipURL?.host == "10.0.0.2" && access.key == "secret")
        await access.set(false)
        #expect(!access.on && access.url == nil && access.key.isEmpty)
        #expect(commands.ran.filter { $0.last == "on" || $0.last == "off" } == [["model", "network", "on"], ["model", "network", "off"]])
    }

    @Test func aFailedChangeGoesBackAndSaysWhy() async throws {
        let root = try home()
        defer { try? FileManager.default.removeItem(at: root) }
        let access = access(root, Commands(), fails: true)
        await access.set(true)
        #expect(!access.on && !access.busy && access.problem?.contains("did not restart") == true)
    }
}
