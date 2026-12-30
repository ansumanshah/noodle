import Foundation
import Security
import Testing
@testable import NoodleApp

struct ToolServerSecretsTests {
    @Test func theKeychainLabelMatchesTheAppName() {
        let attributes = ToolServerSecrets.attributes(for: Data())
        #expect(attributes[kSecAttrLabel as String] as? String == "Noodle")
    }

    @Test func renamingAnOlderItemOnlyChangesItsLabel() throws {
        let update = try #require(ToolServerSecrets.labelUpdate(for: "Noodle tools"))
        #expect(update.count == 1)
        #expect(update[kSecAttrLabel as String] as? String == "Noodle")
        #expect(ToolServerSecrets.labelUpdate(for: "Noodle") == nil)
        #expect(ToolServerSecrets.labelUpdate(for: "Custom label") == nil)
        #expect(ToolServerSecrets.labelUpdate(for: nil) == nil)
    }

    @Test func anIsolatedBackgroundSessionCannotReadOrChangeSavedConnections() throws {
        let saved = ToolServerSecrets.memory(), id = UUID()
        try saved.save(id, ["name": "Personal"])
        let environment = ["NOODLE_NO_ACTIVATE": "1", "NOODLE_HOME": "/tmp/noodle-test"]
        let isolated = ToolServerSecrets.forSession(environment, persistent: saved)
        #expect(isolated.load(id).isEmpty)
        try isolated.save(id, ["name": "Sample"])
        #expect(isolated.load(id)["name"] == "Sample")
        #expect(ToolServerSecrets.forSession(environment, persistent: saved).load(id).isEmpty)
        try isolated.save(id, [:])
        #expect(saved.load(id)["name"] == "Personal")
    }

    @Test func normalLaunchesKeepTheirExistingConnections() throws {
        let saved = ToolServerSecrets.memory(), id = UUID()
        try saved.save(id, ["name": "Personal"])
        for environment in [[:], ["NOODLE_HOME": "/tmp/noodle-test"], ["NOODLE_NO_ACTIVATE": "1"]] {
            let session = ToolServerSecrets.forSession(environment, persistent: saved)
            #expect(session.load(id)["name"] == "Personal")
        }
    }
}
