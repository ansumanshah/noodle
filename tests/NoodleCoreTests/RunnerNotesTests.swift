import Foundation
import Testing
@testable import NoodleRunners

/// The app translates the helper's notes by recognising their English. Each note is built by the code that writes
/// it, so a reworded one fails here instead of turning up in English.
@Suite struct RunnerNotesTests {
    @Test func everyHoldReasonIsKnown() {
        let holds: [RunnerHold] = [.disk(freeBytes: 8_000_000_000, needsBytes: 10_000_000_000),
                                   .guestDisk(freeBytes: 1_500_000_000, needsBytes: 6_000_000_000), .memory(.critical)]
        for hold in holds {
            let reason = String(hold.text.split(separator: ": ", maxSplits: 1).last ?? "")
            #expect(RunnerNotes.translation(of: reason) != nil, "\(hold.text)")
        }
    }

    @Test func everyHelperNoteIsKnown() {
        let labels = [["noodle-macos"], ["noodle-macos", "xcode-1"], ["noodle", "gpu"]]
        var notes = [RunnerNotes.engineStopped, RunnerNotes.signInRetrying, RunnerNotes.signInStopped, RunnerNotes.limited(seconds: 40)]
        notes += [RunnerCache.missingRoot("/Volumes/nowhere/cache") ?? "", RunnerVisibility.reason("acme/web", false) ?? ""]
        notes += labels.enumerated().map { index, wanted in
            RunnerLabels.refusal(forJobLabels: wanted, repo: "acme/web", macosAllowed: index > 0, xcodeMajor: "27") ?? ""
        }
        let errors: [RunnerAPIError] = [.forbidden, .singleSignOn, .http(502), .network, .tooLarge]
        notes += errors.map { "acme/web: \($0.localizedDescription)" }
        notes += ["acme/web: Linux runners keep failing to start: no space. Trying again in 30 s.",
                  "acme/web: macOS runners keep failing to start. Trying again in 30 s."]
        let path = "/Volumes/x/base"
        let machines: [RunnerVMError] = [.missing(path), .suspended(path), .inUse(path), .tooLarge(path), .clone("no space")]
        notes += machines.map(\.localizedDescription)
        notes += [RunnerNotes.noSignIn, RunnerNotes.downloading(repo: "acme/web"),
                  RunnerNotes.cannotStart(repo: "acme/web", kind: .linux, reason: "no space"),
                  RunnerStoreError.unreadable("/x/repos.json", "bad data").localizedDescription]
        notes += machines.map { "acme/web: \($0.localizedDescription)" }
        for note in notes { #expect(RunnerNotes.translation(of: note) != nil, "\(note)") }
    }

    @Test func unknownLinesStayAsWritten() {
        #expect(RunnerNotes.shown("something new\nacme/web: something else") == "something new\nacme/web: something else")
    }
}
