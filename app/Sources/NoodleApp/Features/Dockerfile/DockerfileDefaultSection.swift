import SwiftUI

/// Settings > Docker: make Noodle the app for Dockerfiles, and undo it.
struct DockerfileDefaultSection: View {
    @State private var model = DockerfileDefaultApp()

    var body: some View {
        Section {
            LabeledContent("Opens .dockerfile files", value: model.current?.deletingPathExtension().lastPathComponent ?? String(localized: "None"))
            if model.isNoodle {
                ButtonRow {
                    Button("Restore Previous App") { Task { await model.restorePrevious() } }
                        .disabled(model.busy || model.previous.isEmpty)
                }
                if model.previous.isEmpty {
                    Text("No other app opened these files before. To pick one, use Get Info in Finder.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else {
                ButtonRow {
                    Button("Open Dockerfiles with Noodle") { Task { await model.makeNoodleDefault() } }
                        .disabled(model.busy || !model.canChange)
                }
            }
            if let error = model.error { Text(error).font(.callout).foregroundStyle(Status.errorInk) }
        } header: {
            Text("Dockerfiles")
        } footer: {
            Text("""
                Files named just Dockerfile or Containerfile have no extension, so macOS cannot give them a default app. \
                Open them with Open With in Finder, drop them on Noodle in the Dock, or run noodle open in Terminal.
                """)
        }
        .task { model.refresh() }
    }
}
