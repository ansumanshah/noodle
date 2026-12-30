import Foundation
import NoodleCore
import Observation

/// One query someone writes, and what came back.
@MainActor @Observable
final class DataConsole {
    nonisolated struct Output: Equatable, Sendable { var columns: [String]; var rows: [[JSONValue]]; var seconds: Double; var isCut = false }

    nonisolated static let limit = 2_000

    var text: String {
        didSet {
            guard !text.utf8.elementsEqual(oldValue.utf8) else { return }
            generatedTitles = nil
            if output != nil { showsPreviousResult = true }
        }
    }
    let number: Int
    private(set) var output: Output?
    private(set) var isRunning = false
    var problem: String?
    var selected: Int?
    var hasCurrentResult: Bool { output != nil && !isRunning && !showsPreviousResult }
    private(set) var round = 0
    private(set) var resultTitle: String?
    private(set) var showsPreviousResult = false
    @ObservationIgnored private var job: Task<Void, Never>?

    /// Show the plan's headings for its own SQL only. Exports still use the database's exact column names.
    private var generatedTitles: [String]?
    var columnTitles: [String] {
        guard let names = output?.columns else { return [] }
        guard let generatedTitles, names.count == generatedTitles.count,
              names.indices.allSatisfy({ names[$0] == "c\($0)" }) else { return names }
        return generatedTitles
    }

    init(text: String, number: Int, output: Output? = nil, generatedTitles: [String]? = nil) {
        self.generatedTitles = generatedTitles
        (self.text, self.number, self.output) = (text, number, output)
        if output != nil { resultTitle = title(for: text) }
    }

    /// Named after what it reads, so three query tabs can be told apart.
    var title: String { title(for: text) }

    private func title(for text: String) -> String {
        if let name = text.firstMatch(of: /(?i)\bfrom\s+["`]?(\w+(?:["`]?\.["`]?\w+)*)/)?.1 {
            let qualified = name.filter { $0 != "\"" && $0 != "`" }
            return String(localized: "Query: \(String(qualified))")
        }
        return String(localized: "Query \(number)")
    }

    func run(_ read: @escaping @Sendable (String) async throws -> Output) {
        let sql = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sql.isEmpty else { return }
        job?.cancel()
        selected = nil
        (isRunning, problem, showsPreviousResult) = (true, nil, output != nil)
        job = Task { [weak self] in
            do {
                let found = try await read(sql)
                guard !Task.isCancelled, let self else { return }
                output = found
                resultTitle = title(for: sql)
                showsPreviousResult = !text.trimmingCharacters(in: .whitespacesAndNewlines).utf8.elementsEqual(sql.utf8)
                round += 1
            } catch { if !Task.isCancelled, !(error is CancellationError) { self?.problem = error.localizedDescription } }
            if !Task.isCancelled { self?.isRunning = false }
        }
    }

    func stop() { job?.cancel(); isRunning = false }

    func clearResult() {
        stop()
        selected = nil
        generatedTitles = nil
        (output, problem, resultTitle, showsPreviousResult) = (nil, nil, nil, false)
    }
}
