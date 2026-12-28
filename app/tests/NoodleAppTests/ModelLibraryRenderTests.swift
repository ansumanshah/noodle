import NoodleModels
import SwiftUI
import Testing
@testable import NoodleApp

extension RenderTests {
    @MainActor @Suite struct ModelLibraryRenderTests {
        /// The Library on a 16 GB M4: Picked for your Mac, Runs well and Too big for this Mac. PNG in `app/.build/render/`.
        @Test func libraryAt16GB() async {
            let store = ModelsPageStore(demo: true, demoState: .installed)
            store.showDemoCatalog(ModelLibraryFitTests.catalog.map { model in
                var model = model
                model.license = ModelLicense(id: "Apache-2.0", url: nil)
                return model
            } + [ModelLicenseTests.model(ModelLicense.ltx, name: "LTX 2.5 · video with sound")])
            let view = ModelLibraryView(store: store, totalMemory: 16 << 30, bandwidth: 120, importModel: {},
                                        removeModel: { _ in }, selectModel: { _ in })
                .environment(\.productTone, Route.library.tone).buttonStyle(.neutralAction)
            let r = await RenderHarness.render(view, name: "models-library-16gb", size: CGSize(width: 920, height: 900),
                                               compositeAppKitControls: false)
            #expect(r.inkRatio > 0.02, "library rendered blank: \(r.png.path)")
        }
    }
}
