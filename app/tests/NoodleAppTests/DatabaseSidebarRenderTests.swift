import SwiftUI
import Testing
@testable import NoodleApp

extension RenderTests.PageRenderTests {
    @Test func databaseConnectActionFits() async throws {
        func draw(_ title: String, compact: String?, name: String) async throws -> Data {
            let row = SidebarRow(title: title, symbol: "plus", tone: Route.data.tone, selected: false, compactTitle: compact) {}
            let result = await RenderHarness.render(row, name: "database-connect-" + name, size: CGSize(width: 132, height: 42))
            try #require(result.inkRatio > 0)
            return result.image.bitmapBytes
        }

        let fitted = try await draw("Connect a Database", compact: "Connect…", name: "narrow")
        let short = try await draw("Connect…", compact: nil, name: "short")
        #expect(RenderHarness.changedPixels(fitted, short) == 0)
    }

    @Test func selectingTheConnectionKeepsItsFullName() async throws {
        func draw(_ width: CGFloat) async -> Data {
            let row = SidebarRow(title: "Sample Sales.sqlite", symbol: "cylinder.split.1x2", tone: Route.data.tone, selected: true) {}
            let result = await RenderHarness.render(row.frame(width: width, alignment: .leading).frame(width: 220, alignment: .leading),
                                                    name: "selected-database-\(Int(width))", size: CGSize(width: 220, height: 42))
            return result.image.bitmapBytes
        }
        let current = await draw(160)
        let unconstrained = await draw(220)
        #expect(RenderHarness.changedPixels(current, unconstrained) == 0)
    }

    @Test func databaseSidebarPrioritizesTableNames() async throws {
        func draw(_ title: String, _ badge: String?, width: CGFloat, name: String) async throws -> Data {
            let row = SidebarRow(title: title, symbol: "tablecells", tone: Route.data.tone, selected: false,
                                 nested: true, badge: badge, detail: "1,100 rows", compactTitle: badge == nil ? nil : title) {}
            let result = await RenderHarness.render(row, name: "database-sidebar-" + name, size: CGSize(width: width, height: 42))
            try #require(result.inkRatio > 0)
            return result.image.bitmapBytes
        }

        // Compare with the same row drawn without a count, at the same width and scale.
        let narrow = try await draw("payments", "1.1K", width: 150, name: "narrow")
        let nameOnly = try await draw("payments", nil, width: 150, name: "name")
        #expect(RenderHarness.changedPixels(narrow, nameOnly) == 0)
        let wide = try await draw("payments", "1.1K", width: 220, name: "wide")
        let noCount = try await draw("payments", nil, width: 220, name: "wide-name")
        #expect(RenderHarness.changedPixels(wide, noCount) > 0)

        let long = try await draw("payments_reconciliation", "1.1K", width: 150, name: "long")
        let longName = try await draw("payments_reconciliation", nil, width: 150, name: "long-name")
        #expect(RenderHarness.changedPixels(long, longName) == 0)
    }
}
