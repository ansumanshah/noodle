import Foundation
import NoodleModels

extension ChatAgentSession {
    /// Runs one tool call in the container and returns the card's summary and the text the model reads.
    /// Every failure is a plain `ModelToolError`: the card shows it, the model reads it and the loop goes on.
    func run(_ request: ModelToolRequest) async throws -> (summary: String, text: String) {
        guard phase != .starting else {
            throw ModelToolError(String(localized: "The agent container is still starting. Try again in a moment."))
        }
        guard phase == .ready, let id = containerID else {
            throw ModelToolError(String(localized: "The agent container is not running. Choose Try Again beside the Agent switch."))
        }
        steps += 1
        guard steps <= limits.steps else {
            notice = String(localized: "Stopped at \(limits.steps) steps for this message, the step limit. Send another message to go on.")
            throw ModelToolError(String(localized: "Step limit of \(limits.steps) reached. Stop calling tools and tell the user what is done and what is left."))
        }
        let action = try ChatAgentTools.action(request)
        let known = remembered(action)
        if known == .never {
            throw ModelToolError(String(localized: "Your approvals never allow \(ChatAgentTools.title(action))."))
        }
        if known == .ask || (known == nil && ChatAgentPolicy.needsApproval(action, level: level)) {
            var pending = switch action {
            case .write(let path, let content): ChatAgentPending(action: action, detail: try await writeDiff(id, path, content))
            case .run(let command): ChatAgentPending(action: action, detail: ChatAgentPolicy.visible(command),
                                                     warnings: ChatAgentPolicy.warnings(command))
            case .read, .list: ChatAgentPending(action: action, detail: ChatAgentTools.title(action))
            }
            pending.always = rules == nil ? nil : always(action)
            let answer = await ask(pending)
            guard answer != .deny else {
                throw ModelToolError(String(localized: "You did not allow \(ChatAgentTools.title(action))."))
            }
            if answer == .always, let always = pending.always, let folder { rules?.set(.allow, always, in: folder.path) }
        }
        switch action {
        case .run(let command): return try await shell(id, command)
        case .read(let path):
            let out = try await checked(id, ["head", "-c", String(ModelToolFiles.maximumFileBytes), path], path)
            return (String(localized: "Read \(path) · \(ModelTools.size(out.utf8.count))"), out)
        case .list(let path):
            let out = try await checked(id, ["ls", "-1Ap", path], path)
            let count = out.split(separator: "\n").count
            return (String(localized: "Listed \(path) · \(count) items"), out)
        case .write(let path, let content):
            try await write(id, path, content)
            return (String(localized: "Wrote \(path) · \(ModelTools.size(content.utf8.count))"), "Saved \(path).")
        }
    }

    private func remembered(_ action: ChatAgentAction) -> ToolRule.Answer? {
        guard let folder else { return nil }
        switch action {
        case .run(let command): return rules?.answer(command: command, in: folder.path)
        case .write: return rules?.answer(.agentWrite, in: folder.path)
        case .read, .list: return nil
        }
    }

    private func always(_ action: ChatAgentAction) -> ToolRule.Action? {
        switch action {
        case .run(let command): ToolRule.offered(for: command)
        case .write: .agentWrite
        case .read, .list: nil
        }
    }

    private func shell(_ id: String, _ command: String) async throws -> (summary: String, text: String) {
        let seconds = setup.commandSeconds(limits)
        let clock = ContinuousClock()
        let started = clock.now
        let result = try await container.exec(id, argv: ["timeout", "-s", "KILL", String(seconds), "sh", "-c", command],
                                              timeout: Double(seconds + 10))
        let elapsed = started.duration(to: clock.now)
        let took = elapsed.formatted(.units(allowed: [.seconds, .milliseconds], width: .narrow, maximumUnitCount: 1))
        var output = result.output
        var notes: [String] = []
        if output.utf8.count > limits.outputBytes {
            output = ModelDocumentText.truncate(output, toBytes: limits.outputBytes).text
            notes.append(String(localized: "Output cut at \(ModelTools.size(limits.outputBytes)), the output limit."))
        }
        let timedOut = result.exitCode == 137 && elapsed >= .seconds(seconds) - .milliseconds(500)
        if timedOut { notes.append(String(localized: "Stopped after \(seconds) s, the time limit for one command.")) }
        if !notes.isEmpty { notice = notes.joined(separator: " ") }
        let exit = result.exitCode.map { String(localized: "exit \($0)") } ?? String(localized: "exit unknown")
        let summary = timedOut ? String(localized: "\(command) · stopped at \(seconds) s") : "\(command) · \(exit) · \(took)"
        let text = ([exit] + notes + [output]).joined(separator: "\n")
        return (summary, text)
    }

    /// Runs a read-only helper and turns a non-zero exit into an error the model reads.
    private func checked(_ id: String, _ argv: [String], _ path: String) async throws -> String {
        let result = try await container.exec(id, argv: argv, timeout: 30)
        guard result.exitCode == 0 else {
            let message = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            throw ModelToolError(message.isEmpty ? String(localized: "Could not read \(path).") : message)
        }
        return result.output
    }

    /// Writes through the container, base64 in argv chunks (exec has no stdin here). Each chunk stays under Linux's
    /// 128 KB limit for one argument.
    private func write(_ id: String, _ path: String, _ content: String) async throws {
        let encoded = Data(content.utf8).base64EncodedString()
        let directory = (path as NSString).deletingLastPathComponent
        var chunks = stride(from: 0, to: encoded.count, by: 64_000).map {
            String(encoded.dropFirst($0).prefix(64_000))
        }
        if chunks.isEmpty { chunks = [""] }
        for (index, chunk) in chunks.enumerated() {
            let script = index == 0 ? #"mkdir -p "$3" && printf %s "$1" | base64 -d > "$2""# : #"printf %s "$1" | base64 -d >> "$2""#
            let result = try await container.exec(id, argv: ["sh", "-c", script, "sh", chunk, path, directory], timeout: 30)
            guard result.exitCode == 0 else {
                throw ModelToolError(String(localized: "Could not write \(path): \(result.output.trimmingCharacters(in: .whitespacesAndNewlines))"))
            }
        }
    }

    private func writeDiff(_ id: String, _ path: String, _ content: String) async throws -> String {
        let old = try? await container.exec(id, argv: ["cat", path], timeout: 30)
        return path + "\n" + ChatAgentPolicy.visibleLines(ModelToolFiles.diff(old: old?.exitCode == 0 ? old?.output : nil, new: content))
    }

    /// Waits for Allow or Deny. Stopping the reply denies.
    private func ask(_ pending: ChatAgentPending) async -> ModelToolApproval.Decision {
        decide(false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume(returning: .deny); return }
                decision = continuation
                self.pending = pending
            }
        } onCancel: {
            Task { @MainActor in self.decide(false) }
        }
    }
}
