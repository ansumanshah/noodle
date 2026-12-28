import Foundation
import NoodleData
import Observation

/// Questions beside the rows. Each one stands alone: Claude is told about the tables, not about earlier answers.
@MainActor @Observable
final class DataChat {
    struct Step: Equatable {
        enum Phase { case planning, reading }
        let phase: Phase
        var elapsed: Duration?
    }

    struct Turn: Identifiable {
        let id = UUID()
        var question: String
        var answer: DataAnswer?
        var problem: String?
        var steps: [Step] = []
    }
    private(set) var turns: [Turn] = []
    var text = ""
    var draft: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private(set) var isAsking = false
    @ObservationIgnored private var job: Task<Void, Never>?

    func ask(_ data: AskData) {
        let question = draft
        guard !question.isEmpty, !isAsking else { return }
        let turn = Turn(question: question, steps: [.init(phase: .planning)])
        turns.append(turn)
        (text, isAsking) = ("", true)
        job = Task { [weak self] in
            let start = ContinuousClock.now
            var (answer, problem): (DataAnswer?, String?) = (nil, nil)
            do {
                let outcome = try await data.ask(question) { [weak self] _ in
                    await self?.reading(turn.id, since: start)
                }
                try Task.checkCancellation()
                switch outcome {
                case .answer(let found): answer = found
                case .cannotAnswer(let why): problem = why
                }
            } catch { problem = error is CancellationError ? String(localized: "Stopped.") : error.localizedDescription }
            guard let self, let i = turns.firstIndex(where: { $0.id == turn.id }) else { return }
            let step = turns[i].steps.count - 1
            turns[i].steps[step].elapsed = ContinuousClock.now - start - (turns[i].steps.first?.elapsed ?? .zero)
            (turns[i].answer, turns[i].problem, isAsking) = (answer, problem, false)
        }
    }

    private func reading(_ id: UUID, since start: ContinuousClock.Instant) {
        guard let i = turns.firstIndex(where: { $0.id == id }) else { return }
        turns[i].steps[0].elapsed = ContinuousClock.now - start
        turns[i].steps.append(.init(phase: .reading))
    }

    func stop() { job?.cancel() }
    func clear() { stop(); (turns, text, isAsking) = ([], "", false) }
    func settle() async { await job?.value }
    func fill(_ turns: [Turn]) { self.turns = turns }
}
