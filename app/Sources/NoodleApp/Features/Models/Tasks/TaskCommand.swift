import Foundation
import NoodleAgent
import NoodleCore
import NoodleModels

/// Runs `noodle agent …` for the Tasks page. The rules (copy, sandbox, spending cap) stay in the command.
struct TaskCommand: Sendable {
    /// Arguments, extra environment, and each output line. Returns the exit code and the last lines.
    var run: @Sendable ([String], [String: String], @escaping @Sendable (String) -> Void) async -> CLI.Result
    /// The agents that are set up, or nil when the engine cannot be asked.
    var sandboxes: @Sendable () async -> Set<AgentProgram>?
    /// Every model Noodle knows, or nil when the command cannot say.
    var models: @Sendable () async -> [LocalModel]? = { [] }

    static let live = TaskCommand(run: { arguments, extra, line in
        guard let executable = CLI.locate() else {
            return .init(code: 127, output: String(localized: "The noodle command line tool was not found. Choose Set Up Noodle… to install it."))
        }
        return await TaskProcess().run(executable, arguments, extra: extra, onLine: line)
    }, sandboxes: {
        guard let images = try? await DockerAPI(path: NoodlePaths.resolve().socket.path).images() else { return nil }
        let tags = Set(images.flatMap(\.repoTags))
        return Set(AgentProgram.allCases.filter { tags.contains($0.image) })
    }, models: {
        let result = await CLI.run(["model", "catalog", "--json"], timeout: 10)
        return result.code == 0 ? try? JSONDecoder().decode([LocalModel].self, from: Data(result.output.utf8)) : nil
    })
}

/// One command that is asked to stop, never killed: it has containers and a copy to remove first. A task
/// also goes on when the app quits, and its result is on the page the next time.
private final class TaskProcess: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var stopped = false
    private var lines = LineBuffer(limit: 1 << 20)
    private var last: [String] = []

    func run(_ executable: URL, _ arguments: [String], extra: [String: String], onLine: @escaping @Sendable (String) -> Void) async -> CLI.Result {
        await withTaskCancellationHandler {
            await blocking { [self] in
                let process = Process(), pipe = Pipe()
                process.executableURL = executable
                process.arguments = arguments
                // The key goes only to Anthropic, whatever this app was started with.
                process.environment = ProcessInfo.processInfo.environment.filter { $0.key != "NOODLE_AGENT_UPSTREAM" }.merging(extra) { $1 }
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = pipe
                process.standardError = pipe
                do {
                    try lock.withLock {
                        if stopped { throw CancellationError() }
                        try process.run()
                        self.process = process
                    }
                } catch { return .init(code: 126, output: error.localizedDescription) }
                while case let data = pipe.fileHandleForReading.availableData, !data.isEmpty {
                    for line in lines.add(data).map({ String(decoding: $0, as: UTF8.self) }) where !line.isEmpty {
                        last = (last + [line]).suffix(20)
                        onLine(line)
                    }
                }
                process.waitUntilExit()
                return .init(code: process.terminationStatus, output: last.joined(separator: "\n"))
            }
        } onCancel: {
            lock.withLock { stopped = true; process?.interrupt() }
        }
    }
}
