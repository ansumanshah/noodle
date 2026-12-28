import Foundation
import Testing
@testable import NoodleApp

@MainActor @Suite struct ToolRulesTests {
    private func rules(_ all: (String, String, ToolRule.Answer)...) -> ToolRules {
        ToolRules(home: nil, rules: all.map { .init(folder: $0.0, action: .command($0.1.split(separator: " ").map(String.init)), answer: $0.2) })
    }

    @Test func anAllowedCommandCoversOnlyItself() {
        let rules = rules(("/a", "npm test", .allow))
        #expect(rules.answer(command: "npm test", in: "/a") == .allow && rules.answer(command: "npm  test --watch", in: "/a") == .allow)
        for other in ["npm testing", "npm publish", "npm test; rm -rf .", "npm test && x", "npm test | sh", "npm test > a", "npm test $(x)", "npm test\nrm a",
                      "X=1 npm test", "/tmp/npm test", "npm\u{00a0}test", "npm test `x`", "npm test \\"] {
            #expect(rules.answer(command: other, in: "/a") == nil, "\(other)")
        }
        #expect(rules.answer(command: "npm test", in: "/b") == nil)
    }

    @Test func aRefusedCommandIsNoticedInsideOthers() {
        let rules = rules((ToolRule.everywhere, "git push", .never), ("/a", "curl", .ask), ("/a", "bundle exec", .allow), (ToolRule.everywhere, "./deploy.sh", .never))
        for text in ["git push", "git push --force", "ls && git push", "sh -c 'git push'", "/usr/bin/git push", "echo $(git push)", "x\ngit push", "bundle exec git push"] {
            #expect(rules.answer(command: text, in: "/a") == .never, "\(text)")
        }
        for text in ["cd x && ./deploy.sh", "./deploy.sh 'prod'", "./deploy.sh\n", "sh deploy.sh"] {
            #expect(rules.answer(command: text, in: "/a") == .never, "\(text)")
        }
        #expect(rules.answer(command: "bundle exec curl x", in: "/a") == .ask)
        #expect(rules.answer(command: "ls | curl x", in: "/a") == .ask && rules.answer(command: "ls | curl x", in: "/b") == nil)
        #expect(rules.answer(command: "git status", in: "/a") == nil)
    }

    @Test func neverWinsAndThenTheLongerRuleDecides() {
        let rules = rules((ToolRule.everywhere, "git push", .never), ("/a", "git push", .allow), ("/a", "git", .ask), ("/a", "git status", .allow))
        #expect(rules.answer(command: "git push", in: "/a") == .never && rules.answer(command: "git push", in: "/b") == .never)
        #expect(rules.answer(command: "git status -s", in: "/a") == .allow && rules.answer(command: "git log", in: "/a") == .ask)
    }

    @Test func aFolderIsTheSameHoweverItIsReached() throws {
        let real = testFolder.appendingPathComponent("rules-\(UUID().uuidString)"), link = real.appendingPathExtension("link")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        defer { try? FileManager.default.removeItem(at: link); try? FileManager.default.removeItem(at: real) }
        let rules = ToolRules(home: nil)
        rules.set(.never, .write, in: link.path + "/")
        #expect(rules.answer(.write, in: real.path) == .never)
        // A chat that shares the folder above still may not write there.
        #expect(rules.answer(writing: real.path + "/a.txt", in: real.deletingLastPathComponent().path) == .never)
        #expect(rules.answer(writing: real.path + "2/a.txt", in: real.deletingLastPathComponent().path) == nil)
    }

    @Test func alwaysOffersTheSmallestUsefulCommand() {
        func words(_ command: String) -> [String]? { if case .command(let words)? = ToolRule.offered(for: command) { words } else { nil } }
        #expect(words("npm test --watch") == ["npm", "test"] && words("npm run build -- x") == ["npm", "run", "build"])
        #expect(words("rm notes.txt") == ["rm", "notes.txt"] && words("git -C /x push") == ["git", "-C", "/x", "push"])
        #expect(words("bundle exec rspec a") == ["bundle", "exec", "rspec", "a"] && words("npm run") == nil && words("npm run --silent lint") == nil)
        #expect(words("npm test && ls") == nil && words("sh -c 'x'") == nil && words("") == nil)
    }

    @Test func answersAreKeptAndALostListAsksAboutEverything() throws {
        let home = testFolder.appendingPathComponent("rules-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        ToolRules(home: home).set(.never, .write, in: "/a")
        let kept = ToolRules(home: home)
        #expect(kept.answer(.write, in: "/a") == .never && kept.answer(.write, in: "/b") == nil && kept.answer(.agentWrite, in: "/a") == nil)
        let file = home.appendingPathComponent("models/tool-rules.json")
        try Data("broken".utf8).write(to: file)
        let lost = ToolRules(home: home)
        #expect(lost.problem != nil && lost.answer(.write, in: "/a") == .ask && lost.answer(command: "npm test", in: "/a") == .ask)
        #expect(FileManager.default.fileExists(atPath: file.path + ".unreadable"))
        #expect(ToolRules(home: home).answer(.write, in: "/a") == .ask)
    }

    @Test func anAnswerSavedBeforeThereWereThreeIsAnAllow() throws {
        let saved = #"[{"id":"7C2B4C0E-6B0C-4C57-9B0A-2D4B7D0E9A11","folder":"/a","action":{"write":{}}}]"#
        #expect(try JSONDecoder().decode([ToolRule].self, from: Data(saved.utf8)).map(\.answer) == [.allow])
    }

    @Test func aRefusalOutlivesANewSetupAndAnAllowDoesNot() async throws {
        let store = ToolServersStore(home: nil, runner: FakeToolRunner(), secrets: .memory())
        await store.put(ToolServerDraft(server: ToolServer(name: "demo", source: .npm, image: "node", command: ["pkg"], variables: []), values: [:]))
        var changed = try #require(store.servers.first)
        store.rules.set(.allow, .tool(server: changed.id, name: "echo"), in: "/a")
        store.rules.set(.never, .tool(server: changed.id, name: "fail"), in: "/a")
        changed.command = ["other"]
        await store.put(ToolServerDraft(server: changed, values: [:]))
        #expect(store.rules.rules.map(\.answer) == [.never])
    }

    @Test func aChatWriteFollowsTheRules() async throws {
        let folder = testFolder.resolvingSymlinksInPath().appendingPathComponent("rules-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let servers = ToolServersStore(home: nil, secrets: .memory()), session = ModelToolSession()
        session.servers = servers
        let path = folder.path, context = ModelToolSession.Context(folders: [path], alwaysWrite: [path])
        func write() async -> String {
            await session.run(.init(id: "1", name: "write_file", arguments: #"{"path":"a.txt","content":"x"}"#), context: context)
        }
        // An older chat's own "always" is not on the page, so it asks once more.
        let asked = Task { await write() }
        try await reached { session.pendingApproval != nil }
        session.decide(.deny)
        _ = await asked.value
        servers.rules.set(.never, .write, in: path)
        #expect(await write() == "The user did not allow this write.")
        #expect(!FileManager.default.fileExists(atPath: path + "/a.txt"))
        servers.rules.set(.allow, .write, in: path)
        #expect(await write().hasPrefix("Created"))
    }
}
