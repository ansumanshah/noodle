import SwiftUI
import AppKit

/// A heading and content on the shared box surface.
struct OverviewCard<Content: View>: View {
    let title: String
    var tone = WorkspaceStyle.containers
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline).foregroundStyle(tone.ink).accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .box()
        .accessibilityElement(children: .contain)
    }
}

/// The colour of a container's light: green running, orange warning, red failed, gray everything else. The same on every page.
enum ContainerLight {
    static func color(_ c: ContainerSummary, finished: [String: Date] = [:]) -> Color {
        switch c.state {
        case "running": c.status.contains("(unhealthy)") ? Status.warning : Status.running
        case "restarting", "paused": Status.warning
        case "dead": Status.error
        default: OverviewProblems.failing([c], finished: finished).isEmpty ? Status.idle : Status.error
        }
    }
}

/// A hairline between rows.
struct OverviewDivider: View {
    var body: some View { Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 0.5).accessibilityHidden(true) }
}

extension EnvironmentValues {
    /// True while the row is hovered or any control in it has keyboard focus. Labels can show more then.
    @Entry var overviewRowRevealed = false
}
