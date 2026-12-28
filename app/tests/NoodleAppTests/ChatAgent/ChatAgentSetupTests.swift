import Foundation
import NoodleModels
import Testing
@testable import NoodleApp

/// The language tools and the memory of Agent's container.
@MainActor @Suite struct ChatAgentSetupTests {
    @Test(arguments: ChatAgentToolchain.allCases) func everyToolchainIsAsLockedDown(_ toolchain: ChatAgentToolchain) throws {
        let body = DockerChatAgentContainer.createBody(work: URL(fileURLWithPath: "/copy/work"), setup: .init(toolchain: toolchain, memoryGiB: 2), session: "s")
        let host = try #require(body["HostConfig"] as? [String: Any])
        #expect(body["Image"] as? String == toolchain.image && toolchain.image.contains("@sha256:"))
        #expect(host["Memory"] as? UInt64 == 2 << 30)
        #expect(host["Binds"] as? [String] == ["/copy/work:/work"])
        #expect(host["NetworkMode"] as? String == "none" && host["ReadonlyRootfs"] as? Bool == true)
        #expect(host["CapDrop"] as? [String] == ["ALL"] && host["CapAdd"] as? [String] == ["CHOWN", "DAC_OVERRIDE", "FOWNER"])
        #expect(host["SecurityOpt"] as? [String] == ["no-new-privileges"])
        #expect((body["Labels"] as? [String: String])?["dev.getnoodle.egress"] == "")
        #expect("\(ChatAgentTools.definitions(.init(toolchain: toolchain)))".contains(toolchain.described))
    }

    @Test func pickingALanguageSwapsTheContainerAndKeepsTheCopy() async throws {
        let fake = FakeChatAgentContainer()
        let (session, parent) = try await ChatAgentFixture.ready(fake)
        defer { try? FileManager.default.removeItem(at: parent) }
        let work = try #require(session.workspace?.work)
        try "kept".write(to: work.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        await session.change { $0.toolchain = .node; $0.memoryGiB = 2 }
        #expect(session.phase == .ready && session.setup == .init(toolchain: .node, memoryGiB: 2))
        #expect(await fake.removed == ["c1"])
        #expect(await fake.started.last?.setup.toolchain == .node)
        #expect(FileManager.default.fileExists(atPath: work.appendingPathComponent("new.txt").path))
        // Only the internet goes back off with the session.
        await session.change { $0.internet = true }
        await session.end()
        #expect(session.setup == .init(toolchain: .node, memoryGiB: 2))
    }

    @Test func aFailedDownloadKeepsTheRunningContainer() async throws {
        let fake = FakeChatAgentContainer()
        let (session, parent) = try await ChatAgentFixture.ready(fake)
        defer { try? FileManager.default.removeItem(at: parent) }
        await fake.fail(download: .go)
        await session.change { $0.toolchain = .go }
        #expect(session.phase == .ready && session.setup.toolchain == .basic && session.containerID == "c1")
        #expect(session.notice?.contains("offline") == true)
        #expect(await fake.removed.isEmpty)
    }

    @Test func aContainerThatDoesNotStartBringsTheOldSetupBack() async throws {
        let fake = FakeChatAgentContainer()
        let (session, parent) = try await ChatAgentFixture.ready(fake)
        defer { try? FileManager.default.removeItem(at: parent) }
        await fake.fail(start: .python)
        await session.change { $0.toolchain = .python }
        #expect(session.phase == .ready && session.setup.toolchain == .basic && session.containerID == "c2")
        #expect(session.notice?.contains("no room") == true)
    }

    @Test func cancellingADownloadKeepsTheContainerAndTheChanges() async throws {
        let fake = FakeChatAgentContainer()
        let (session, parent) = try await ChatAgentFixture.ready(fake)
        defer { try? FileManager.default.removeItem(at: parent) }
        let work = try #require(session.workspace?.work)
        try "kept".write(to: work.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        await fake.hold(.download)
        let change = Task { await session.change { $0.toolchain = .go } }
        try await reached { await fake.waits != 0 }
        #expect(session.downloading == .go && session.phase == .starting)
        await session.cancelDownload()
        #expect(session.phase == .ready && session.setup.toolchain == .basic && session.containerID == "c1" && session.downloading == nil)
        // The download that ends later changes nothing.
        await fake.open()
        await change.value
        #expect(session.setup.toolchain == .basic && session.phase == .ready)
        #expect(await fake.removed.isEmpty)
        #expect(FileManager.default.fileExists(atPath: work.appendingPathComponent("new.txt").path))
    }

    @Test(arguments: [FakeChatAgentContainer.Gate.download, .start]) func turningOffDuringASwapLeavesNoContainer(_ gate: FakeChatAgentContainer.Gate) async throws {
        let fake = FakeChatAgentContainer()
        let (session, parent) = try await ChatAgentFixture.ready(fake)
        defer { try? FileManager.default.removeItem(at: parent) }
        await fake.hold(gate)
        let change = Task { await session.change { $0.toolchain = .node } }
        try await reached { await fake.waits != 0 }
        await session.end()
        await fake.open()
        await change.value
        #expect(session.phase == .off && session.containerID == nil && session.workspace == nil)
        let started = await fake.started.count
        #expect(await Set(fake.removed) == Set((1...started).map { "c\($0)" }))
    }

    @Test func aNewSessionIsNotTouchedByTheOldOneStillEnding() async throws {
        let fake = FakeChatAgentContainer()
        let (session, parent) = try await ChatAgentFixture.ready(fake)
        defer { try? FileManager.default.removeItem(at: parent) }
        await fake.hold(.remove)
        let end = Task { await session.end() }
        try await reached { await fake.waits != 0 }
        #expect(session.phase == .off)
        await session.start(folder: parent.appendingPathComponent("source"), conversation: UUID())
        await fake.open()
        await end.value
        let work = try #require(session.workspace?.work)
        #expect(session.phase == .ready && session.containerID == "c2" && FileManager.default.fileExists(atPath: work.path))
    }

    @Test func tryAgainKeepsTheCopy() async throws {
        let fake = FakeChatAgentContainer()
        let (session, parent) = try await ChatAgentFixture.ready(fake)
        defer { try? FileManager.default.removeItem(at: parent) }
        let work = try #require(session.workspace?.work)
        try "kept".write(to: work.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        await fake.fail(starts: true)
        await session.change { $0.memoryGiB = 2 }
        guard case .failed = session.phase else { Issue.record("not failed: \(session.phase)"); return }
        await fake.fail()
        await session.retry()
        #expect(session.phase == .ready && FileManager.default.fileExists(atPath: work.appendingPathComponent("new.txt").path))
    }

    @Test func deletingTheChatEndsItsAgent() async throws {
        let fake = FakeChatAgentContainer()
        let (session, parent) = try await ChatAgentFixture.ready(fake)
        defer { try? FileManager.default.removeItem(at: parent) }
        let store = ModelsPageStore(demo: false, chatHistory: ModelChatHistory(), agent: session)
        store.newChat()
        let id = store.chat.appendUser("Tidy", modelID: "local", attachments: [], documents: [])
        await session.start(folder: parent.appendingPathComponent("source"), conversation: id)
        store.deleteConversation(id)
        try await reached { await fake.removed.contains("c2") }
        #expect(session.phase == .off)
    }

    @Test func memoryThatDoesNotFitIsRefusedWithTheReason() {
        func refusal(_ gib: Int, model: UInt64 = 0, vm: Int = 8192) -> String? {
            ChatAgentSetup.refusal(memoryGiB: gib, modelBytes: model, vmMiB: vm, totalMemory: 16 << 30)
        }
        #expect(refusal(4) == nil && refusal(2, model: 3_000_000_000) == nil)
        #expect(refusal(4, model: 8_000_000_000)?.contains("running model") == true)
        // The usual size of the Linux VM on a 16 GB Mac.
        #expect(refusal(4, vm: 4096)?.contains("Settings > Resources") == true && refusal(3, vm: 4096) == nil)
        #expect(refusal(1, model: 11_000_000_000, vm: 1024) == nil)
    }

    @Test func aFailedDownloadGivesTheEnginesReason() {
        let lines = #"{"status":"Pulling"}"# + "\r\n" + #"{"errorDetail":{"message":"no space left"},"error":"no space left"}"# + "\r\n"
        #expect(DockerChatAgentContainer.pullError(Data(lines.utf8)) == "no space left")
        #expect(DockerChatAgentContainer.pullError(Data(#"{"status":"an \"error\" in a name"}"#.utf8)) == nil)
    }

    @Test func buildsGetMoreTimeThanPlainCommands() {
        #expect(ChatAgentSetup().commandSeconds(.init()) == 60)
        #expect(ChatAgentSetup(toolchain: .go).commandSeconds(.init()) == 300)
    }
}
