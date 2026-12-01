import SwiftUI
import Testing
import ViewInspector
@testable import NoodleApp

/// The strings a view puts on screen, read from its SwiftUI tree with ViewInspector: no window, no pixels, no text
/// recognition. Includes button titles, labels, help and accessibility text. Layout does not run, so every branch of a
/// `ViewThatFits` is read and `.task`/`onAppear` never fire: load state first, and keep width checks in the render suites.
/// `Table` cells are not readable; check their rows on the model instead.
@MainActor
struct ViewText {
    let name: String
    let strings: [String]

    init(_ view: some View, _ name: String, sourceLocation: SourceLocation = #_sourceLocation) {
        self.name = name
        let view = view.environment(\.locale, Fixture.locale).environment(\.timeZone, Fixture.timeZone)
        do {
            let texts = try view.inspect().findAll(ViewType.Text.self).compactMap { try? $0.string(locale: Fixture.locale) }
            var seen = Set<String>()
            strings = texts.filter { !$0.isEmpty && seen.insert($0).inserted }
        } catch {
            strings = []
            Issue.record("\(name): the view tree could not be read: \(error)", sourceLocation: sourceLocation)
        }
    }

    func contains(_ s: String) -> Bool { strings.contains { $0.localizedCaseInsensitiveContains(s) } }

    /// One short failure per check: the screen, what was expected, and a sample of what it shows.
    func expect(shows: [String] = [], hides: [String] = [], placeholders: Bool = false,
                sourceLocation: SourceLocation = #_sourceLocation) {
        let missing = shows.filter { !contains($0) }
        if !missing.isEmpty {
            Issue.record("\(name): missing \(Self.quoted(missing)). It shows: \(summary)", sourceLocation: sourceLocation)
        }
        let unexpected = (hides + (placeholders ? placeholderWords : [])).filter(contains)
        if !unexpected.isEmpty {
            let lines = unexpected.flatMap { word in strings.filter { $0.localizedCaseInsensitiveContains(word) }.prefix(2) }
            Issue.record("\(name): must not show \(Self.quoted(unexpected)). Found in: \(Self.quoted(lines.map(Self.cut)))",
                         sourceLocation: sourceLocation)
        }
    }

    /// The first strings, each cut short, so a failure stays a few lines.
    var summary: String {
        let shown = strings.prefix(14).map(Self.cut).joined(separator: " | ")
        return strings.count > 14 ? shown + " (+\(strings.count - 14) more)" : (shown.isEmpty ? "nothing" : shown)
    }

    private static func cut(_ s: String) -> String { s.count > 40 ? s.prefix(39) + "…" : s }
    private static func quoted(_ list: [String]) -> String { list.map { "\"\($0)\"" }.joined(separator: ", ") }
}

let placeholderWords = ["lorem", "todo", "placeholder", "fixme", "coming soon", "tbd", "xxx"]
