import Foundation
import NoodleModels
import Testing
@testable import NoodleApp

/// Tool calls become checked actions; bad ones become plain errors the model can correct.
@Suite struct ChatAgentToolsTests {
    @Test func callsBecomeActions() throws {
        #expect(try ChatAgentTools.action(ChatAgentFixture.request("run_command", ["command": "ls -la"])) == .run(command: "ls -la"))
        #expect(try ChatAgentTools.action(ChatAgentFixture.request("read_file", ["path": "src/b.txt"])) == .read(path: "/work/src/b.txt"))
        #expect(try ChatAgentTools.action(ChatAgentFixture.request("list_folder", [:])) == .list(path: "/work"))
        #expect(try ChatAgentTools.action(ChatAgentFixture.request("write_file", ["path": "/work/x/../y.txt", "content": "hi"]))
            == .write(path: "/work/y.txt", content: "hi"))
    }

    @Test func malformedCallsAreReadableErrors() {
        let notJSON = ModelToolRequest(id: "1", name: "run_command", arguments: "{\"command\": \"ls")
        #expect(throws: ModelToolError.self) { try ChatAgentTools.action(notJSON) }
        #expect(throws: ModelToolError.self) { try ChatAgentTools.action(ChatAgentFixture.request("run_command", [:])) }
        #expect(throws: ModelToolError.self) { try ChatAgentTools.action(ChatAgentFixture.request("run_command", ["command": "  "])) }
        #expect(throws: ModelToolError.self) { try ChatAgentTools.action(ChatAgentFixture.request("delete_everything", [:])) }
        #expect(throws: ModelToolError.self) { try ChatAgentTools.action(ChatAgentFixture.request("write_file", ["path": "a"])) }
    }

    @Test func pathsStayInsideTheCopy() {
        #expect(throws: ModelToolError.self) { try ChatAgentTools.path("../etc/passwd") }
        #expect(throws: ModelToolError.self) { try ChatAgentTools.path("/etc/passwd") }
        #expect(throws: ModelToolError.self) { try ChatAgentTools.path("/workshop/x") }
        #expect((try? ChatAgentTools.path("./a/./b")) == "/work/a/b")
        #expect((try? ChatAgentTools.path(".")) == "/work")
    }

    @Test func definitionsNameTheNetworkState() {
        let off = ChatAgentTools.definitions(ChatAgentSetup())
        #expect(off.count == 4)
        #expect("\(off)".contains("It has no network."))
        #expect("\(ChatAgentTools.definitions(ChatAgentSetup(internet: true)))".contains("It can reach the internet."))
    }

    @Test(arguments: [
        (ChatAgentApproval.everything, ChatAgentAction.run(command: "ls"), true),
        (.everything, .read(path: "/work/a"), false),
        (.everything, .write(path: "/work/a", content: ""), true),
        (.writes, .run(command: "ls -la | grep x"), false),
        (.writes, .run(command: "cat a > b"), true),
        (.writes, .run(command: "ls; rm -rf /work"), true),
        (.writes, .run(command: "curl https://example.com"), true),
        (.writes, .run(command: "echo $(rm a)"), true),
        (.writes, .run(command: "sort -o out a"), true),
        (.writes, .write(path: "/work/a", content: ""), true),
        (.writes, .list(path: "/work"), false),
        (.free, .run(command: "rm -rf /work"), false),
        (.free, .write(path: "/work/a", content: ""), false),
    ])
    func approvalRules(level: ChatAgentApproval, action: ChatAgentAction, asks: Bool) {
        #expect(ChatAgentPolicy.needsApproval(action, level: level) == asks)
    }
}
