import Foundation
import NoodleData
import Observation

/// Questions beside the rows. Each question starts a fresh model session.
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
        var proposal: DataPlan?
        var answer: DataAnswer?
        var problem: String?
        var steps: [Step] = []
    }
    private(set) var turns: [Turn] = []
    var onDevice = false
    var text = ""
    var draft: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private(set) var isAsking = false
    @ObservationIgnored private var job: Task<Void, Never>?

    func ask(_ data: AskData) {
        guard !onDevice else { return }
        start { [weak self] turn, start in
            let outcome = try await data.ask(turn.question) { [weak self] _ in
                await self?.reading(turn.id, since: start)
            }
            switch outcome {
            case .answer(let answer): return .answer(answer)
            case .cannotAnswer(let reason): throw DataRefusal(reason)
            }
        }
    }

    func propose(_ plan: @escaping @Sendable (String) async throws -> DataPlan) {
        guard onDevice else { return }
        start { turn, _ in .proposal(try await plan(turn.question)) }
    }

    private enum Reply { case answer(DataAnswer), proposal(DataPlan), problem(String) }

    private func start(_ ask: @escaping @MainActor (Turn, ContinuousClock.Instant) async throws -> Reply) {
        let question = draft
        guard !question.isEmpty, !isAsking else { return }
        let turn = Turn(question: question, steps: [.init(phase: .planning)])
        if !turns.isEmpty { turns[turns.count - 1].proposal = nil }
        turns.append(turn)
        (text, isAsking) = ("", true)
        perform(turn, ask)
    }

    func run(_ id: UUID, in data: AskData) {
        guard onDevice, !isAsking, let turn = turns.last, turn.id == id, let plan = turn.proposal else { return }
        turns[turns.count - 1].proposal = nil
        turns[turns.count - 1].steps.append(.init(phase: .reading))
        isAsking = true
        perform(turn) { _, _ in .answer(try await data.run(plan)) }
    }

    private func perform(_ turn: Turn, _ action: @escaping @MainActor (Turn, ContinuousClock.Instant) async throws -> Reply) {
        job = Task { [weak self] in
            let start = ContinuousClock.now
            let result: Reply
            do {
                let reply = try await action(turn, start)
                try Task.checkCancellation()
                result = reply
            } catch { result = .problem(error is CancellationError ? String(localized: "Stopped.") : error.localizedDescription) }
            guard let self, let i = turns.firstIndex(where: { $0.id == turn.id }) else { return }
            let step = turns[i].steps.count - 1
            // A reviewed plan starts a new operation. Time spent reading it belongs to neither step.
            let planning = turn.proposal == nil ? turns[i].steps.first?.elapsed : nil
            turns[i].steps[step].elapsed = ContinuousClock.now - start - (planning ?? .zero)
            switch result {
            case .answer(let answer): turns[i].answer = answer
            case .proposal(let plan): turns[i].proposal = plan
            case .problem(let message): turns[i].problem = message
            }
            isAsking = false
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
