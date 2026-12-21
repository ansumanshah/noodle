import Foundation
import Testing
@testable import NoodleEngine

/// A prune filter that cannot be read is refused; dropped, it would widen the prune to everything.
@Suite struct PruneFilterTests {
    @Test func untilReadsGoDurationsTimestampsAndRefusesTheRest() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(Engine.parseUntil("1h30m", now: now) == now.addingTimeInterval(-5400))
        #expect(Engine.parseUntil("2h45m10s", now: now) == now.addingTimeInterval(-9910))
        #expect(Engine.parseUntil("1.5h", now: now) == now.addingTimeInterval(-5400))
        let ms = try #require(Engine.parseUntil("300ms", now: now))
        #expect(abs(now.timeIntervalSince(ms) - 0.3) < 1e-6)
        #expect(Engine.parseUntil("1700000000") == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(Engine.parseUntil("2026-01-02T03:04:05Z") != nil)
        for bad in ["soon", "1d", "h", "1h30", "", "1h-30m"] { #expect(Engine.parseUntil(bad) == nil, "\(bad)") }
        #expect(try Engine.untilCutoff(Filters()) == nil)
        #expect(throws: (any Error).self) { try Engine.untilCutoff(Filters(["until": ["1h30x"]])) }
    }

    @Test func onlyLabelHasANegatedFormAndUntilMustBeATime() {
        #expect(Filters(["until!": ["24h"]]).firstUnknownKey(allowed: FilterKeys.prune) == "until!")
        #expect(Filters(["label!": ["keep"], "until": ["1h"]]).firstUnknownKey(allowed: FilterKeys.prune) == nil)
        #expect(Filters(["dangling": ["true"]]).firstUnknownKey(allowed: FilterKeys.volumePrune) == "dangling")
        for bad in ["nan", "inf", "-inf"] { #expect(Engine.parseUntil(bad) == nil, "\(bad)") }
    }

    @Test func imagePruneAcceptsOnlyItsOwnKeys() {
        #expect(Filters(["lable": ["keep"]]).firstUnknownKey(allowed: FilterKeys.imagePrune) == "lable")
        #expect(Filters(["reference": ["a"]]).firstUnknownKey(allowed: FilterKeys.imagePrune) == "reference")
        let fine = Filters(["dangling": ["false"], "label": ["a"], "label!": ["b"], "until": ["1h"]])
        #expect(fine.firstUnknownKey(allowed: FilterKeys.imagePrune) == nil)
    }
}
