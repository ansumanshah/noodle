import Foundation
import NoodleModels
import SwiftUI
import Testing
import ViewInspector
@testable import NoodleApp

@MainActor @Suite struct SplashSettingsTests {
    private func view(_ enabled: Bool, models: [ModelSplashStatus.Model], download: @escaping (String) -> Void = { _ in }, remove: @escaping (String) -> Void = { _ in }) -> SplashSettings {
        SplashSettings(status: .init(supported: true, enabled: enabled, models: models), setEnabled: { _ in }, download: download, remove: remove, cancel: {})
    }
    private let needs = ModelSplashStatus.Model(id: "qwen4-35b", name: "Qwen 4 35B", companion: "a/b", terms: "Apache-2.0", bytes: 790_328_400, ready: false)

    @Test func offersTheCompanionOnlyWhileOn() throws {
        var asked: [String] = []
        let on = view(true, models: [needs]) { asked.append($0) }
        #expect(throws: (any Error).self) { try view(false, models: [needs]).inspect().find(text: "Qwen 4 35B") }
        _ = try on.inspect().find(text: "Qwen 4 35B")
        try on.inspect().find(ViewType.Button.self).tap()
        #expect(asked == ["qwen4-35b"])
    }

    @Test func removesACompanion() throws {
        var removed: [String] = []
        let ready = ModelSplashStatus.Model(id: "q", name: "Q", companion: "a/b", terms: "Apache-2.0", bytes: 790_328_400, ready: true)
        try view(true, models: [ready], remove: { removed.append($0) }).inspect().find(ViewType.Button.self).tap()
        #expect(removed == ["q"])
    }

    @Test func saysWhenNoModelCanUseIt() throws {
        _ = try view(true, models: []).inspect().find(ViewType.Text.self) { try $0.string().hasPrefix("None of your models") }
    }
}

extension RenderTests {
    @Test func splashSettings() async {
        let models: [ModelSplashStatus.Model] = [
            .init(id: "qwen4", name: "Qwen 4 35B", companion: "a/b", terms: "Apache-2.0", bytes: 790_328_400, ready: true),
            .init(id: "glimmer", name: "Muse Glimmer 1.5 30B", companion: "c/d", terms: "Apache-2.0, with Meta's usage policy", bytes: 5_544_329_597, ready: false),
        ]
        let view = Form {
            SplashSettings(status: .init(supported: true, enabled: true, models: models), setEnabled: { _ in }, download: { _ in }, remove: { _ in }, cancel: {})
        }.formStyle(.grouped)
        let r = await RenderHarness.render(view, name: "splash-settings", size: CGSize(width: 710, height: 320), compositeAppKitControls: false)
        #expect(r.inkRatio > 0.02, "blank: \(r.png.path)")
    }
}
