import Foundation
import NoodleModels
import SwiftUI
import Testing
@testable import NoodleApp

@MainActor @Suite struct ExternalModelLibraryTests {
    private func external(_ bytes: UInt64, unsupported: String? = nil) -> LocalModel {
        var model = LocalModel(id: "ollama-big", name: "big:latest", bytes: bytes, installed: unsupported == nil, downloadable: false)
        model.source = "Ollama"
        model.location = NSHomeDirectory() + "/.ollama/models/blobs/sha256-a"
        model.unsupported = unsupported
        return model
    }

    @Test func anotherAppsModelGetsTheSameFitCheckAsACatalogOne() {
        let model = external(20_000_000_000)
        #expect(ModelLibraryPolicy.libraryFit(model, totalMemory: 16 << 30)?.tier == .big)
        #expect(ModelLibraryPolicy.fit(model, totalMemory: 16 << 30) == .tooBig)
    }

    @Test func rowNamesItsAppAndPathAndIsSearchableByApp() {
        let model = external(1_000)
        #expect(ExternalModelText.subtitle(model, running: false) == "From Ollama · GGUF")
        #expect(ExternalModelText.location(model) == "~/.ollama/models/blobs/sha256-a")
        #expect(ModelLibraryPolicy.models([model], query: "ollama", filter: .installed).count == 1)
        let broken = external(1_000, unsupported: "No.")
        #expect(ExternalModelText.subtitle(broken, running: false) == "From Ollama")
        #expect(ModelLibraryPolicy.state(model: broken, status: .init(phase: .stopped), activity: nil, progress: nil) == .importNeeded)
        #expect(ModelLibraryPolicy.models([broken], query: "", filter: .installed).count == 1)
    }
}

extension RenderTests {
    @MainActor @Suite struct ExternalModelRenderTests {
        /// Borrowed rows, one loadable and one not. PNG in `app/.build/render/`.
        @Test func libraryWithOtherAppsModels() async {
            var good = LocalModel(id: "ollama-llama3.2-latest", name: "llama3.2:latest", bytes: 2_019_000_000, installed: true, downloadable: false)
            good.source = "Ollama"
            good.location = NSHomeDirectory() + "/.ollama/models/blobs/sha256-" + String(repeating: "a", count: 64)
            var bad = LocalModel(id: "lmstudio-acme-awq", name: "acme/Model-AWQ", bytes: 14_000_000_000, installed: false,
                                 downloadable: false, backend: .mlx)
            bad.source = "LM Studio"
            bad.location = NSHomeDirectory() + "/.lmstudio/models/acme/Model-AWQ"
            bad.unsupported = "Uses AWQ quantization. Noodle runs MLX and GGUF models."
            let store = ModelsPageStore(demo: true, demoState: .installed)
            store.showDemoCatalog([good, bad])
            let view = ModelLibraryView(store: store, totalMemory: 16 << 30, bandwidth: 120, importModel: {},
                                        removeModel: { _ in }, selectModel: { _ in })
                .environment(\.productTone, Route.library.tone).buttonStyle(.neutralAction)
            let r = await RenderHarness.render(view, name: "models-library-other-apps", size: CGSize(width: 920, height: 620),
                                               compositeAppKitControls: false)
            #expect(r.inkRatio > 0.02, "library rendered blank: \(r.png.path)")
        }
    }
}
