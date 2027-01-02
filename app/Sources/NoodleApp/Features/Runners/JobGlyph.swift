import NoodleRunners
import SwiftUI

/// Green for a passed job, red for a failed one, a dotted ring while one runs, gray when none has run yet.
struct JobGlyph: View {
    let job: RunnerLastJob?
    let running: Bool
    private var result: ResultGlyph.Result {
        if running { return .running }
        guard let job else { return .none }
        return switch job.conclusion {
        case "success": .passed
        case "failure", "cancelled", "timed_out": .failed
        default: .stopped
        }
    }

    var body: some View {
        ResultGlyph(result: result).accessibilityLabel(running ? String(localized: "Running") : job?.conclusion ?? String(localized: "No jobs yet"))
    }
}
