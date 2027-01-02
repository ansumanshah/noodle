import SwiftUI
import NoodleCore

/// The suggestions beside the file. Selecting one shows its line; a fix opens for review before anything is written.
struct DockerfileSuggestions: View {
    @Bindable var store: DockerfileStore

    var body: some View {
        if store.loaded != nil, store.findings.isEmpty {
            EmptyState(symbol: "checkmark.seal", title: String(localized: "No suggestions"),
                       message: String(localized: "Nothing here makes the image bigger or the build slower than it needs to be."),
                       compact: true)
        } else {
            ScrollView {
                LazyVStack(spacing: Space.xxs) {
                    ForEach(store.findings) { finding in
                        row(finding).selectableRow(selected: store.selectedLine != nil && store.selectedLine == finding.line) {
                            store.selectedLine = finding.line
                        }
                    }
                }
                .padding(Space.s)
            }
        }
    }

    private func row(_ finding: DockerfileFinding) -> some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            HStack(alignment: .firstTextBaseline) {
                Text(finding.rule.localizedTitle).font(.headline)
                Spacer(minLength: Space.s)
                if let line = finding.line {
                    Text("Line \(line)").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                } else {
                    Text(".dockerignore").font(.callout.monospaced()).unhyphenated().foregroundStyle(.secondary)
                }
            }
            Text(finding.localizedReason).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if finding.fix != nil {
                Button("Review Fix…") { store.reviewing = finding }.padding(.top, Space.xxs)
            }
        }
        .padding(.vertical, Space.xs)
    }
}

/// The change a fix makes, as removed and added lines, written only on Apply Change.
struct DockerfileFixReview: View {
    /// Wide enough for a typical RUN line without scrolling.
    static let size = CGSize(width: 480, height: 260)
    let store: DockerfileStore
    let finding: DockerfileFinding
    @Environment(\.dismiss) private var dismiss
    @State private var applying = false

    var body: some View {
        let diff = finding.fix.map { store.diff($0) } ?? (removed: [], added: [])
        VStack(alignment: .leading, spacing: Space.m) {
            Text(finding.rule.localizedTitle).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text(target).font(.callout).foregroundStyle(.secondary)
            ScrollView([.vertical, .horizontal]) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(diff.removed.enumerated()), id: \.offset) { Text("- " + $0.element).foregroundStyle(Status.errorInk) }
                    ForEach(Array(diff.added.enumerated()), id: \.offset) { Text("+ " + $0.element).foregroundStyle(Status.runningInk) }
                }
                .font(.callout.monospaced()).unhyphenated().textSelection(.enabled).fixedSize()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .box(padding: Space.m)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.buttonStyle(.neutralAction).keyboardShortcut(.cancelAction)
                Button("Apply Change") {
                    applying = true
                    Task { await store.apply(finding); dismiss() }
                }
                .buttonStyle(.primaryAction).keyboardShortcut(.defaultAction).disabled(applying)
            }
        }
        .padding(Space.xl)
        .frame(minWidth: Self.size.width, idealWidth: Self.size.width + Space.xl * 3, minHeight: Self.size.height)
    }

    private var target: String {
        guard let fix = finding.fix, let loaded = store.loaded else { return "" }
        let name = loaded.url(for: fix.file).lastPathComponent
        guard let lines = fix.lines else { return String(localized: "Adds to \(name)") }
        return lines.count == 1 ? String(localized: "\(name), line \(lines.lowerBound)")
            : String(localized: "\(name), lines \(lines.lowerBound) to \(lines.upperBound)")
    }
}
