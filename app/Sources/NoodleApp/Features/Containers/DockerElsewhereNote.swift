import NoodleCore
import SwiftUI

/// Shown on Containers while plain `docker` goes to another engine, because that is where the gap is visible.
struct DockerElsewhereNote: View {
    let target: String
    let choose: () -> Void
    let dismiss: () -> Void

    /// "Docker Desktop" for its context name, else the name as Docker shows it.
    private var name: String { SetupEngine(name: target, socket: "", reachable: false, inUse: true).displayName }

    var body: some View {
        HStack(spacing: Space.m) {
            Image(systemName: "arrow.triangle.branch").font(.title3.weight(.medium)).foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("docker in your terminal goes to \(name), so containers you start there appear in \(name), not here.")
                .font(.callout).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            // The action never truncates: the sentence wraps instead.
            Button("Use Noodle for docker…", action: choose).buttonStyle(.neutralAction).fixedSize()
            Button("Dismiss", systemImage: "xmark", action: dismiss).labelStyle(.iconOnly).buttonStyle(.borderless).hoverFill()
                .foregroundStyle(.secondary)
        }
        .cardSurface(padding: Space.m, tinted: false)
        .padding(.horizontal, Space.page).padding(.top, Space.s)
    }
}
