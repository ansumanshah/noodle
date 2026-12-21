import Foundation
import NoodleModels
@testable import NoodleApp

/// Stands in for the engine: records every exec and answers from a script. Never starts a real container.
actor FakeChatAgentContainer: ChatAgentContainer {
    private(set) var execs: [[String]] = []
    private(set) var started: [(work: URL, internet: Bool)] = []
    private(set) var removed: [String] = []
    var answer: @Sendable ([String]) -> ContainerExecResult = { _ in ContainerExecResult(output: "ok\n", exitCode: 0) }

    func setAnswer(_ answer: @escaping @Sendable ([String]) -> ContainerExecResult) { self.answer = answer }

    func start(work: URL, internet: Bool, session: String) async throws -> String {
        started.append((work, internet))
        return "c\(started.count)"
    }

    func exec(_ id: String, argv: [String], timeout: Double) async throws -> ContainerExecResult {
        execs.append(argv)
        return answer(argv)
    }

    var removeFails = false
    func failRemoves() { removeFails = true }
    func remove(_ id: String) async throws {
        if removeFails { throw ModelToolError("busy") }
        removed.append(id)
    }
    func sweep() async {}
}

enum ChatAgentFixture {
    static func folder(_ files: [String: String] = ["a.txt": "one\n", "src/b.txt": "two\n", "gone.txt": "bye\n"]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-chat-agent-\(UUID().uuidString)", isDirectory: true)
        for (path, text) in files {
            let file = url.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        return url.resolvingSymlinksInPath()
    }

    static func request(_ name: String, _ arguments: [String: String]) -> ModelToolRequest {
        let json = String(decoding: (try? JSONSerialization.data(withJSONObject: arguments)) ?? Data(), as: UTF8.self)
        return ModelToolRequest(id: "call", name: name, arguments: json)
    }
}
