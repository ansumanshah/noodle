import Foundation
import NoodleModels
import Testing
@testable import NoodleApp

/// Stands in for the engine: records every exec and answers from a script. Never starts a real container.
actor FakeChatAgentContainer: ChatAgentContainer {
    private(set) var execs: [[String]] = []
    private(set) var started: [(work: URL, setup: ChatAgentSetup)] = []
    private(set) var downloads: [ChatAgentToolchain] = []
    private(set) var removed: [String] = []
    var answer: @Sendable ([String]) -> ContainerExecResult = { _ in ContainerExecResult(output: "ok\n", exitCode: 0) }

    func setAnswer(_ answer: @escaping @Sendable ([String]) -> ContainerExecResult) { self.answer = answer }

    /// The toolchain whose download, or whose container, fails.
    var noDownload: ChatAgentToolchain?, noStart: ChatAgentToolchain?
    var noStarts = false
    func fail(download: ChatAgentToolchain? = nil, start: ChatAgentToolchain? = nil, starts: Bool = false) { (noDownload, noStart, noStarts) = (download, start, starts) }

    /// Calls wait at a held gate until it is opened, like a slow engine.
    enum Gate { case download, start, remove }
    private var held: Set<Gate> = [], waiting: [CheckedContinuation<Void, Never>] = []
    var waits: Int { waiting.count }
    func hold(_ gate: Gate) { held.insert(gate) }
    func open() { held = []; waiting.forEach { $0.resume() }; waiting = [] }
    private func pass(_ gate: Gate) async { if held.contains(gate) { await withCheckedContinuation { waiting.append($0) } } }

    func has(_ toolchain: ChatAgentToolchain) async throws -> Bool { toolchain == .basic || downloads.contains(toolchain) }

    func download(_ toolchain: ChatAgentToolchain) async throws {
        await pass(.download)
        if toolchain == noDownload { throw ModelToolError("offline") }
        downloads.append(toolchain)
    }

    func start(work: URL, setup: ChatAgentSetup, session: String) async throws -> String {
        if noStarts || setup.toolchain == noStart { throw ModelToolError("no room") }
        started.append((work, setup))
        let id = "c\(started.count)"
        await pass(.start)
        return id
    }

    func exec(_ id: String, argv: [String], timeout: Double) async throws -> ContainerExecResult {
        execs.append(argv)
        return answer(argv)
    }

    var removeFails = false
    func failRemoves() { removeFails = true }
    func remove(_ id: String) async throws {
        await pass(.remove)
        if removeFails { throw ModelToolError("busy") }
        removed.append(id)
    }
    func sweep() async {}
}

enum ChatAgentFixture {
    static func folder(_ files: [String: String] = ["a.txt": "one\n", "src/b.txt": "two\n", "gone.txt": "bye\n"]) throws -> URL {
        let url = testFolder.appendingPathComponent("noodle-chat-agent-\(UUID().uuidString)", isDirectory: true)
        for (path, text) in files {
            let file = url.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        return url.resolvingSymlinksInPath()
    }

    /// A session that is ready to work on `folder()`. Source and copies share the returned folder, so one removal cleans both.
    @MainActor static func ready(_ fake: FakeChatAgentContainer, limits: ChatAgentLimits = .init(),
                                 protected: [URL] = []) async throws -> (ChatAgentSession, URL) {
        let parent = try folder(), source = parent.appendingPathComponent("source")
        try FileManager.default.moveItem(at: try folder(), to: source)
        let session = ChatAgentSession(container: fake, limits: limits, root: parent.appendingPathComponent("root"), protected: protected)
        session.trash = trash(in: parent)
        await session.start(folder: source, conversation: UUID())
        #expect(session.phase == .ready)
        return (session, parent)
    }

    /// A copy of `source`, or of `folder()`, with its undo and its trash inside `root`.
    static func workspace(of source: URL? = nil, root: URL = scratchPath("chat-agent-ws")) throws -> (ChatAgentWorkspace, URL) {
        var workspace = try ChatAgentWorkspace.prepare(source: try source ?? folder(), root: root, session: "s", undo: undo(in: root))
        workspace.trash = trash(in: root)
        return (workspace, root)
    }

    /// Stands in for the Mac's Trash, so tests never put anything in the real one: deleted files land in `<root>/trash`.
    static func trash(in root: URL) -> @Sendable (URL) throws -> Void {
        { file in
            let trash = root.appendingPathComponent("trash", isDirectory: true)
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            // Like the real one, a second file of the same name gets another name.
            let place = trash.appendingPathComponent(file.lastPathComponent)
            let taken = FileManager.default.fileExists(atPath: place.path)
            try FileManager.default.moveItem(at: file, to: taken ? place.appendingPathExtension(UUID().uuidString) : place)
        }
    }

    static func undo(in root: URL) -> ChatAgentUndoStore { ChatAgentUndoStore(root: root.appendingPathComponent("undo", isDirectory: true)) }

    static func request(_ name: String, _ arguments: [String: String]) -> ModelToolRequest {
        let json = String(decoding: (try? JSONSerialization.data(withJSONObject: arguments)) ?? Data(), as: UTF8.self)
        return ModelToolRequest(id: "call", name: name, arguments: json)
    }
}
