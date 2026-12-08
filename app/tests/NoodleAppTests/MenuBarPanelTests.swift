import SwiftUI
import Testing
@testable import NoodleApp
import NoodleModels

@MainActor @Suite struct MenuBarPanelTests {
    @Test func memoryAndStateReadInPlainWords() {
        #expect(MenuBarSummary.memoryLine(modelBytes: 3_650_722_201, totalBytes: 17_179_869_184) == "Using 3.4 of 16 GB")
        #expect(MenuBarSummary.modelState(.ready, starting: false) == "Running")
        #expect(MenuBarSummary.modelState(.stopped, starting: true) == "Starting…")
        #expect(MenuBarSummary.modelState(nil, starting: false) == "Not running")
    }

    @Test func openingThePanelDoesNotMakeTheModelsStore() {
        #expect(MenuBarStore().activeStore == nil)
    }

    @Test func panelDrawsWithARunningModelAndAnAnswer() async {
        let env = await Fixture.loaded()
        let store = ModelsPageStore(demo: true, demoState: .running)
        let menu = MenuBarStore.shared
        menu.show(status: store.status, bytes: 3_650_722_201, store: store, asked: true)
        defer { menu.show(status: nil, bytes: nil, store: nil, asked: false) }
        ViewText(MenuBarModelCard(env: env, menu: menu), "menu bar model card")
            .expect(shows: ["Gemma 4 E2B", "Using 3.4 of 16 GB", "running locally", "Open in Chat"])
        let r = await RenderHarness.render(MenuBarContent(env: env).background(Color(nsColor: .windowBackgroundColor)),
                                           name: "menubar-panel", size: CGSize(width: MenuBarPanel.width, height: 800))
        #expect(r.inkRatio > 0.02, "menu bar panel rendered blank: \(r.png.path)")
    }
}
