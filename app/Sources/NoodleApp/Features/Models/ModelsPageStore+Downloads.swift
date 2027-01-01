import Foundation
import NoodleCore
import NoodleModels

extension ModelsPageStore {
    func perform(_ command: Command) async {
        guard !demo, !busy else { return }
        if case .download(let id) = command {
            if let short = noRoomProblem(for: id) { problem = short; return }
            await runDownload(id, operation: { [self] onProgress in
                try await download(command, onProgress: onProgress)
            }, reload: { [self] in try await load() })
            return
        }
        followSelection(command)
        activity = .command(command)
        problem = nil
        response.clear()
        generationMetrics = nil
        defer {
            downloadProgress = nil
            activity = nil
        }
        let watch = loadWatch(command)
        defer { watch?.cancel(); polledLoad = nil }
        do {
            var arguments = ["model"] + command.arguments
            if case .start(let id) = command { arguments += chosenContextArguments(for: id) }
            let result = await runCommand(arguments, command.timeout)
            watch?.cancel()
            polledLoad = nil
            try Task.checkCancellation()
            _ = try checked(result)
        } catch is CancellationError {
            return
        } catch {
            problem = Problem(title: command.failureTitle, detail: error.localizedDescription, retry: command.retry)
        }
        do {
            try await load()
        } catch is CancellationError {
        } catch {
            if problem == nil {
                problem = Problem(title: String(localized: "Couldn’t refresh Models"), detail: error.localizedDescription)
            }
        }
    }

    /// Reads the load stage while Start runs; the status poll of the page waits for the command to end.
    private func loadWatch(_ command: Command) -> Task<Void, Never>? {
        guard case .start = command else { return nil }
        return Task {
            while !Task.isCancelled {
                guard (try? await Task.sleep(for: .milliseconds(700))) != nil else { return }
                let result = await runCommand(["model", "status", "--json"], 10)
                guard !Task.isCancelled, result.code == 0,
                      let next = try? JSONDecoder().decode(LocalModelStatus.self, from: Data(result.output.utf8)) else { continue }
                polledLoad = next.load
            }
        }
    }

    /// Reserves the activity before spawning, and keeps ownership until cancellation and refresh finish.
    func runDownload(_ id: String,
                     operation: @escaping @MainActor (@escaping @MainActor (LocalModelPullProgress) -> Void) async throws -> CLI.Result,
                     reload: @escaping @MainActor () async throws -> Void) async {
        guard !busy else { return }
        let command = Command.download(id)
        activity = .command(command)
        problem = nil
        response.clear()
        generationMetrics = nil
        cancellingDownload = false
        let task = Task {
            try Task.checkCancellation()
            return try await operation { [self] progress in
                if !cancellingDownload, downloadProgress != progress { downloadProgress = progress }
            }
        }
        downloadTask = task
        defer {
            downloadTask = nil
            downloadProgress = nil
            cancellingDownload = false
            activity = nil
        }
        do {
            let result = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
            guard !task.isCancelled else { throw CancellationError() }
            _ = try checked(result)
        } catch {
            if Task.isCancelled { return }
            if !task.isCancelled {
                problem = Problem(title: command.failureTitle, detail: Self.plain(error), retry: command.retry)
            }
        }
        downloadTask = nil
        downloadProgress = nil
        do {
            try await reload()
        } catch is CancellationError {
        } catch {
            if problem == nil { problem = Problem(title: String(localized: "Couldn’t refresh Models"), detail: error.localizedDescription) }
        }
    }

    func cancelDownload() {
        guard case .command(.download) = activity, let downloadTask, !cancellingDownload else { return }
        cancellingDownload = true
        downloadTask.cancel()
    }

    func download(_ command: Command,
                  onProgress: @MainActor (LocalModelPullProgress) -> Void) async throws -> CLI.Result {
        try await Self.streamDownload(["model"] + command.arguments, timeout: command.timeout, onProgress: onProgress)
    }

    /// Runs a `--progress-json` download and passes on its progress. Cancelling the task stops it.
    static func streamDownload(_ arguments: [String], timeout: TimeInterval,
                               onProgress: @MainActor (LocalModelPullProgress) -> Void) async throws -> CLI.Result {
        guard let executable = CLI.locate() else {
            throw ModelPageError(message: String(localized: "The noodle command line tool was not found."))
        }
        let (events, continuation) = AsyncStream<LocalModelPullProgress>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let environment = ProcessInfo.processInfo.environment
        async let result: CLI.Result = {
            defer { continuation.finish() }
            return await CLI.stream(executable: executable.path, arguments, environment: environment, timeout: timeout) { line in
                if let progress = try? JSONDecoder().decode(LocalModelPullProgress.self, from: Data(line.utf8)) {
                    continuation.yield(progress)
                }
            }
        }()
        for await progress in events { onProgress(progress) }
        return await result
    }
}
