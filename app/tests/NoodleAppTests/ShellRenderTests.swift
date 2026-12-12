import SwiftUI
import Testing
@testable import NoodleApp

/// The A1 gate: the whole window draws every route at the default and the minimum window size, light; dark at the minimum.
/// PNGs land in `app/.build/render/shell-<route>-<width>x<height>[-dark].png`. What each shows is `ShellContentTests`.
extension RenderTests.PageRenderTests {
    // Three tests, not one loop, so the test runner can put each size in its own process (scripts/test-app-shards.sh).
    @Test(arguments: Route.allCases) func shellRendersEveryRoute(_ route: Route) async {
        await Self.renderShell(route, size: WorkspaceStyle.defaultWindowSize, dark: false)
    }

    @Test(arguments: Route.allCases) func shellRendersEveryRouteAtMinimumSize(_ route: Route) async {
        await Self.renderShell(route, size: WorkspaceStyle.minWindowSize, dark: false)
    }

    /// Dark mode only at the minimum: the default-size dark look is covered by the snapshots.
    @Test(arguments: Route.allCases) func shellRendersEveryRouteDark(_ route: Route) async {
        await Self.renderShell(route, size: WorkspaceStyle.minWindowSize, dark: true)
    }

    private static func renderShell(_ route: Route, size: CGSize, dark: Bool) async {
        let env = await Fixture.loaded()
        env.nav.open(.route(route))
        let name = "shell-\(route.rawValue)-\(Int(size.width))x\(Int(size.height))"
        let r = await RenderHarness.render(RootView(env: env), name: name, size: size, dark: dark)
        #expect(r.inkRatio > 0.02, "\(name)\(dark ? " dark" : "") rendered blank: \(r.png.path)")
    }
}
