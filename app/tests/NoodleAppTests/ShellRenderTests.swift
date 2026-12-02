import SwiftUI
import Testing
@testable import NoodleApp

/// The A1 gate: the whole window draws every route at the default and the minimum window size, light; dark at the minimum.
/// PNGs land in `app/.build/render/shell-<route>-<width>x<height>[-dark].png`. What each shows is `ShellContentTests`.
extension RenderTests.PageRenderTests {
    /// Dark mode only at the minimum: the default-size dark look is covered by the snapshots.
    private static let shellRenders: [(size: CGSize, dark: Bool)] = [
        (WorkspaceStyle.defaultWindowSize, false), (WorkspaceStyle.minWindowSize, false), (WorkspaceStyle.minWindowSize, true),
    ]

    @Test(arguments: Route.allCases) func shellRendersEveryRoute(_ route: Route) async {
        let env = await Fixture.loaded()
        env.nav.open(.route(route))
        for (size, dark) in Self.shellRenders {
            let name = "shell-\(route.rawValue)-\(Int(size.width))x\(Int(size.height))"
            let r = await RenderHarness.render(RootView(env: env), name: name, size: size, dark: dark)
            #expect(r.inkRatio > 0.02, "\(name)\(dark ? " dark" : "") rendered blank: \(r.png.path)")
        }
    }
}
