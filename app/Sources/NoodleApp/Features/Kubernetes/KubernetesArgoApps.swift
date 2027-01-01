import NoodleCore
import SwiftUI

/// What Argo CD deploys in the cluster, and whether the cluster runs what Git says. Selecting an application shows where it
/// comes from, why it is not well, and Sync.
struct KubernetesArgoApps: View {
    let apps: [ArgoApp]
    let error: String?
    /// True when there are applications, so an empty list means the search hid them all.
    let filtered: Bool
    let syncing: ArgoApp.ID?
    @Binding var selection: ArgoApp.ID?
    let sync: (ArgoApp) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text("Argo CD").font(.headline)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Status.warningInk).textSelection(.enabled)
            } else if apps.isEmpty {
                Text(filtered ? "No applications match." : "Argo CD has no applications yet.").foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(apps) { app in
                        ArgoRow(app: app, isSyncing: isSyncing(app))
                            .frame(minHeight: RowSize.height - 2 * Space.xxs)
                            .selectableRow(selected: selection == app.id) { selection = app.id }
                    }
                }
                .selectionKeys(apps.map(\.id), selection: $selection)
                if let app = apps.first(where: { $0.id == selection }) { detail(app).transition(.opacity) }
            }
        }
    }

    private func isSyncing(_ app: ArgoApp) -> Bool { app.isSyncing || syncing == app.id }

    private func detail(_ app: ArgoApp) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Control.gap) {
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(app.source.isEmpty ? app.id : app.source).textSelection(.enabled)
                if !app.problem.isEmpty { Text(app.problem).foregroundStyle(Status.warningInk).textSelection(.enabled).lineLimit(4) }
            }
            .font(.callout)
            Spacer(minLength: 0)
            Button("Sync", systemImage: "arrow.triangle.2.circlepath") { sync(app) }
                .disabled(isSyncing(app) || syncing != nil)
                .help("Deploy what Git says now. Things removed from Git stay.")
        }
        .padding(.horizontal, Space.s)
    }
}

/// A glyph for the worse of the two states, then both in words.
struct ArgoRow: View {
    let app: ArgoApp
    var isSyncing = false

    private var look: (symbol: String, tint: Color) {
        if isSyncing || app.health == "Progressing" { return ("circle.dotted", .secondary) }
        if app.health == "Degraded" || app.health == "Missing" { return ("xmark.circle.fill", Status.errorInk) }
        if app.sync == "OutOfSync" { return ("exclamationmark.circle.fill", Status.warningInk) }
        return app.health == "Healthy" ? ("checkmark.circle.fill", Status.runningInk) : ("minus.circle.fill", .secondary)
    }
    private var words: String {
        isSyncing ? String(localized: "Syncing…") : "\(app.syncWord) · \(app.health)"
    }

    var body: some View {
        HStack(spacing: Space.s) {
            Image(systemName: look.symbol).foregroundStyle(look.tint).imageScale(.large)
                .symbolEffect(.rotate, isActive: isSyncing).accessibilityHidden(true)
            Text(app.name).truncationMode(.middle)
            Spacer(minLength: Space.xs)
            Text(words).foregroundStyle(.secondary).contentTransition(.opacity)
            Text(app.revision).font(.callout.monospaced()).unhyphenated().foregroundStyle(.secondary).frame(width: 72, alignment: .trailing)
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}
