import AppKit
import SwiftUI
import Testing
@testable import NoodleApp

/// The header never draws under the window buttons or the sidebar, however narrow its column is.
extension RenderTests.PageRenderTests {
    /// (column width, sidebar hidden, first x the header may draw at)
    private static let fits: [(width: CGFloat, hidden: Bool, clear: CGFloat)] = [
        (480, true, 88), (680, true, 88), (900, true, 88), (1100, true, 88),
        (440, false, Space.toolbarInset - 2), (760, false, Space.toolbarInset - 2),
    ]

    @Test func headerStaysClearOfTheWindowButtons() async throws {
        let env = Fixture.env()
        env.nav.open(.route(.chat))
        let terminal = TerminalWorkspace(socketPath: env.paths.socket.path, docker: URL(fileURLWithPath: "/usr/bin/docker"), demo: true)
        for fit in Self.fits {
            let size = CGSize(width: fit.width, height: WindowToolbar.height)
            let name = "toolbar-\(Int(fit.width))-\(fit.hidden ? "hidden" : "shown")"
            let view = WindowToolbar(env: env, terminal: terminal, sidebarHidden: fit.hidden, pageActions: [], width: fit.width) {}
                .frame(width: fit.width, height: WindowToolbar.height)
            let r = await RenderHarness.render(view, name: name, size: size)
            let rep = try #require(NSBitmapImageRep(data: r.pngData))
            let first = try #require(Self.inkInset(rep), "\(name) rendered blank: \(r.png.path)")
            let x = CGFloat(first) * fit.width / CGFloat(rep.pixelsWide)
            #expect(x >= fit.clear, "\(name) draws at x=\(x), left of \(fit.clear): \(r.png.path)")
        }
    }

    @Test func databaseControlsStartAtThePageMargin() async throws {
        let env = Fixture.env()
        env.nav.route = .tables
        let terminal = TerminalWorkspace(socketPath: env.paths.socket.path, docker: URL(fileURLWithPath: "/usr/bin/docker"), demo: true)
        let workspace = DataWorkspace()
        workspace.newQuery()
        for width in [CGFloat(560), 760, 980] {
            let size = CGSize(width: width, height: WindowToolbar.height)
            let toolbar = WindowToolbar(env: env, terminal: terminal, sidebarHidden: false, pageActions: [], width: width) {}
            for (name, view) in [("toolbar", AnyView(toolbar)), ("tabs", AnyView(DataTabStrip(workspace: workspace)))] {
                let label = "data-\(name)-\(Int(width))"
                let result = await RenderHarness.render(view.frame(width: width, height: size.height), name: label, size: size)
                let rep = try #require(NSBitmapImageRep(data: result.pngData))
                let first = try #require(Self.inkInset(rep))
                let leading = CGFloat(first) * width / CGFloat(rep.pixelsWide)
                #expect(abs(leading - Space.page) <= 1, "\(label) begins at \(leading) instead of \(Space.page)")
            }
        }
    }

    @Test func tableSearchLeavesRoomForTheToolbarButtons() async throws {
        let env = Fixture.env()
        let paths = env.paths
        let terminal = TerminalWorkspace(socketPath: paths.socket.path, docker: TerminalLaunch.docker(paths: paths), demo: true)
        let store = DataDemo.workspace(.chat)
        for route in [Route.tables, .data] {
            env.nav.route = route
            env.nav.search = "sales"
            let actions = DataHeading(store: store, showsDetails: .constant(false), showsOverview: route == .data).actions
            for (width, hidden) in [(CGFloat(440), false), (480, false), (680, true)] {
                let size = CGSize(width: width, height: WindowToolbar.height)
                let label = "toolbar-search-\(route)-\(Int(width))"
                let toolbar = WindowToolbar(env: env, terminal: terminal, sidebarHidden: hidden, pageActions: actions, width: width) {}
                let result = await RenderHarness.render(toolbar, name: label, size: size)
                let rep = try #require(NSBitmapImageRep(data: result.pngData))
                let leading = try #require(Self.inkInset(rep))
                let trailing = try #require(Self.inkInset(rep, from: .trailing))
                let scale = CGFloat(rep.pixelsWide) / width
                #expect(CGFloat(leading) / scale >= (hidden ? 88 : Space.toolbarInset - 1), "\(label) crosses the leading edge")
                #expect(abs(CGFloat(trailing) / scale - Space.toolbarInset) <= 1, "\(label) loses its trailing controls")
            }
        }
    }

    /// Count background pixels from either side until the first toolbar control.
    private static func inkInset(_ rep: NSBitmapImageRep, from edge: HorizontalEdge = .leading) -> Int? {
        guard let bg = rep.colorAt(x: 0, y: 0) else { return nil }
        for offset in 0..<rep.pixelsWide {
            let x = edge == .leading ? offset : rep.pixelsWide - 1 - offset
            for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
                guard let c = rep.colorAt(x: x, y: y) else { continue }
                if abs(c.redComponent - bg.redComponent) + abs(c.greenComponent - bg.greenComponent) + abs(c.blueComponent - bg.blueComponent) > 0.06 { return offset }
            }
        }
        return nil
    }
}
