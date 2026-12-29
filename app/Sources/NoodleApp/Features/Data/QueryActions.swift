import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Copy the selection with its headings or save all returned rows as CSV.
struct QueryActions: View {
    let store: DataStore
    let console: DataConsole
    @State private var operation: Task<Void, Never>?
    @State private var copied = false

    var body: some View {
        HStack(spacing: Space.m) {
            if operation != nil { ProgressView().controlSize(.mini) }
            Button(copied ? String(localized: "Copied") : copyTitle) { perform(.copy) }
                .help("Copy with column names for a spreadsheet")
                .accessibilityIdentifier("database-copy-result")
            Button("Save CSV…") { perform(.save) }
                .help("Save all returned rows with column names")
                .accessibilityIdentifier("database-save-csv")
        }
        .buttonStyle(.tonedLink)
        .disabled(operation != nil)
        .onDisappear { operation?.cancel() }
        .onChange(of: console.selected) { copied = false }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
    }

    private var copyTitle: String {
        console.selected == nil ? String(localized: "Copy Table") : String(localized: "Copy Row")
    }

    private enum Action { case copy, save }

    private func perform(_ action: Action) {
        guard operation == nil else { return }
        let result = QueryExport(store, console)
        operation = Task {
            defer { operation = nil }
            do {
                switch action {
                case .copy:
                    try await result.copy(to: .general)
                    copied = true
                case .save:
                    guard let window = NSApp.keyWindow else { return }
                    let panel = NSSavePanel()
                    panel.allowedContentTypes = [.commaSeparatedText]
                    panel.nameFieldStringValue = "results.csv"
                    if let output = console.output, output.isCut {
                        panel.message = String(localized: "Only the first \(output.rows.count.formatted()) rows will be saved.")
                    } else if console.selected != nil {
                        panel.message = String(localized: "The CSV will include all rows in the result, including unselected rows.")
                    }
                    try Task.checkCancellation()
                    guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return }
                    try await result.save(to: url)
                }
            } catch is CancellationError {
                // The user closed the view, or these rows no longer belong to the current query.
            } catch {
                if !Task.isCancelled, store.enforceAccess(), console.hasCurrentResult {
                    console.problem = action == .copy ? String(localized: "Could not copy the result.") : String(localized: "Could not save the CSV file.")
                }
            }
        }
    }
}
