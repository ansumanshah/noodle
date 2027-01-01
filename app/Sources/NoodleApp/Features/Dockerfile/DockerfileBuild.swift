import Foundation
import Observation
import NoodleCore

/// `docker build` of a Dockerfile's folder against Noodle, the same path `docker --context noodle build` takes,
/// so the engine records it in Builds like any other build.
@MainActor @Observable
final class DockerfileBuild {
    enum Phase: Equatable { case idle, running, succeeded, failed(Int32) }
    private(set) var phase: Phase = .idle
    private(set) var log: [String] = []
    private(set) var tag = ""
    private var task: Task<Void, Never>?
    /// Enough to follow progress; the full log stays in Builds.
    static let keptLines = 400

    func start(file: URL, folder: URL, paths: NoodlePaths) {
        guard phase != .running else { return }
        phase = .running
        log = []
        tag = Self.tag(for: folder)
        let arguments = ["build", "-f", file.path, "-t", tag, folder.path]
        task = Task { [weak self] in
            guard let docker = await blocking({ SetupProbe.discovery(paths).docker() }) else {
                self?.finish(code: 127, message: String(localized: "Docker CLI unavailable."))
                return
            }
            let (lines, sink) = AsyncStream.makeStream(of: String.self, bufferingPolicy: .bufferingNewest(Self.keptLines))
            let run = Task.detached {
                let result = await CLI.stream(executable: docker, arguments, environment: SetupProbe.dockerEnvironment(socket: paths.socket.path),
                                              timeout: 3600) { sink.yield($0) }
                sink.finish()
                return result
            }
            await withTaskCancellationHandler {
                for await line in lines { self?.append(line) }
            } onCancel: { run.cancel() }
            let result = await run.value
            self?.finish(code: result.code, message: nil)
        }
    }

    func stop() { task?.cancel() }

    private func append(_ line: String) {
        log.append(line)
        if log.count > Self.keptLines { log.removeFirst(log.count - Self.keptLines) }
    }

    private func finish(code: Int32, message: String?) {
        if let message { append(message) }
        phase = code == 0 ? .succeeded : .failed(code)
    }

    /// `<folder>:dockerfile`: the folder name in lower case with single separators. The tag keeps a folder named
    /// nginx from replacing the official `nginx:latest` on this Mac.
    nonisolated static func tag(for folder: URL) -> String {
        let name = folder.lastPathComponent.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }
        let words = String(name).split(separator: "-", omittingEmptySubsequences: true)
        return (words.isEmpty ? "dockerfile-build" : words.joined(separator: "-")) + ":dockerfile"
    }
}
