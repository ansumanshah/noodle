import NoodleRunners
import SwiftUI

extension BuildResult {
    var word: String {
        switch self {
        case .waiting: String(localized: "Waiting")
        case .running: String(localized: "Running")
        case .passed: String(localized: "Passed")
        case .unstable: String(localized: "Unstable")
        case .failed: String(localized: "Failed")
        case .stopped: String(localized: "Stopped")
        case .unknown: String(localized: "No result")
        }
    }
}

struct BuildGlyph: View {
    let result: BuildResult

    private var look: (symbol: String, tint: Color) {
        switch result {
        case .waiting: ("clock", .secondary)
        case .running: ("circle.dotted", .secondary)
        case .passed: ("checkmark.circle.fill", Status.runningInk)
        case .unstable: ("exclamationmark.circle.fill", Status.warningInk)
        case .failed: ("xmark.circle.fill", Status.errorInk)
        case .stopped, .unknown: ("minus.circle.fill", .secondary)
        }
    }
    var body: some View {
        Image(systemName: look.symbol).foregroundStyle(look.tint).imageScale(.large)
            .symbolEffect(.rotate, isActive: result == .running).accessibilityLabel(result.word)
    }
}

/// One build or run in a list, wherever it ran.
struct BuildRow: View {
    let result: BuildResult
    let title: String, subtitle: String
    let started: Date
    let seconds: Int
    /// A job's path tells most at both ends, a sentence at its start.
    var cut = Text.TruncationMode.middle

    var body: some View {
        HStack(spacing: Space.s) {
            BuildGlyph(result: result)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).truncationMode(cut)
                Text(subtitle).font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            .lineLimit(1)
            Spacer(minLength: Space.xs)
            VStack(alignment: .trailing, spacing: 2) {
                Text(started, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                Text(result == .waiting ? "" : RunnerRows.duration(seconds)).monospacedDigit()
            }
            .font(.callout).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

/// Why a service could not be read, above what it said last.
struct ServiceTrouble: View {
    let problem: ServiceProblem
    var signIn: (() -> Void)?

    var body: some View {
        HStack(spacing: Control.gap) {
            Label(problem.localizedDescription, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Status.warningInk).textSelection(.enabled)
            Spacer(minLength: 0)
            if problem.needsSignIn, let signIn { Button("Sign In…", action: signIn) }
        }
        .font(.callout).padding(.horizontal, Space.page).padding(.vertical, Space.s)
    }
}
