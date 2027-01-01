import Foundation
import Observation

@MainActor @Observable
final class ModelPromptResponse {
    enum State: Equatable {
        case idle, waiting, receiving, cancelling, completed, cancelled, failed
    }

    private(set) var text = ""
    private(set) var state: State = .idle
    private(set) var failure: String?
    /// Set when the failure was a memory refusal, so callers never match on the message text.
    private(set) var memoryRefusal = false
    private(set) var memoryRefusalReason: String?
    /// Seconds spent thinking in finished blocks, and when the open one began.
    private(set) var thoughtSeconds: Double?
    private(set) var thinkingSince: TimeInterval?
    var isThinking: Bool { thinkingSince != nil }
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var runID: UUID?
    @ObservationIgnored private var buffer = ModelStreamBuffer()
    @ObservationIgnored private var cancelFlush: ModelStreamScheduler.Cancel?
    @ObservationIgnored private let scheduler: ModelStreamScheduler

    init(scheduler: ModelStreamScheduler = .live) { self.scheduler = scheduler }

    var canCancel: Bool { state == .waiting || state == .receiving }

    func run(_ operation: @escaping @MainActor (@escaping @MainActor (String) -> Void) async throws -> Void) async {
        guard task == nil else { return }
        let id = UUID()
        runID = id
        buffer = ModelStreamBuffer()
        text = ""
        thoughtSeconds = nil
        thinkingSince = nil
        failure = nil
        memoryRefusal = false
        memoryRefusalReason = nil
        state = .waiting
        let request = Task { [self] in
            do {
                try Task.checkCancellation()
                try await operation { [weak self] delta in
                    guard !Task.isCancelled, let self, self.runID == id,
                          self.task?.isCancelled != true, self.canCancel else { return }
                    self.receive(delta, run: id)
                }
                flush(run: id)
                stopThinking()
                try Task.checkCancellation()
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw ModelPromptError(String(localized: "The model returned an empty response. Try another prompt."))
                }
                state = .completed
            } catch {
                flush(run: id)
                stopThinking()
                if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                    state = .cancelled
                } else {
                    state = .failed
                    failure = error.localizedDescription
                    memoryRefusal = error is ModelMemoryRefusal
                    memoryRefusalReason = (error as? ModelMemoryRefusal)?.reason
                }
            }
        }
        task = request
        await withTaskCancellationHandler {
            await request.value
        } onCancel: {
            request.cancel()
        }
        runID = nil
        task = nil
    }

    private func receive(_ delta: String, run id: UUID) {
        guard !delta.isEmpty else { return }
        if let publication = buffer.append(delta, now: scheduler.now()) {
            cancelFlush?()
            cancelFlush = nil
            publish(publication)
        } else if cancelFlush == nil {
            cancelFlush = scheduler.schedule(buffer.delay(now: scheduler.now())) { [weak self] in
                guard let self, self.runID == id, self.canCancel,
                      self.task?.isCancelled != true else { return }
                self.flush(run: id)
            }
        }
        state = .receiving
    }

    private func flush(run id: UUID) {
        guard runID == id else { return }
        cancelFlush?()
        cancelFlush = nil
        if let publication = buffer.drain(now: scheduler.now()) { publish(publication) }
    }

    private func publish(_ delta: String) {
        text += delta
        if ModelReasoning(text).thinking {
            if thinkingSince == nil { thinkingSince = scheduler.now() }
        } else {
            stopThinking()
        }
    }

    private func stopThinking() {
        guard let since = thinkingSince else { return }
        thoughtSeconds = thinkingSeconds(now: scheduler.now(), since: since)
        thinkingSince = nil
    }

    private func thinkingSeconds(now: TimeInterval, since: TimeInterval) -> Double {
        (thoughtSeconds ?? 0) + max(0, now - since)
    }

    /// Thinking time so far, counting the open block; nil when the reply never thought.
    var thinkingElapsed: Double? {
        thinkingSince.map { thinkingSeconds(now: scheduler.now(), since: $0) } ?? thoughtSeconds
    }

    func cancel() {
        guard canCancel, let task else { return }
        if let runID { flush(run: runID) }
        state = .cancelling
        task.cancel()
    }

    func clear() {
        guard task == nil else { return }
        text = ""
        thoughtSeconds = nil
        failure = nil
        memoryRefusal = false
        memoryRefusalReason = nil
        state = .idle
    }

    func showDemo(text: String, receiving: Bool) {
        guard task == nil else { return }
        self.text = text
        state = receiving ? .receiving : .completed
    }
}
