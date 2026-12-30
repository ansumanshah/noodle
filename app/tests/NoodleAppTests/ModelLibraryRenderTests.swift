import NoodleModels
import SwiftUI
import Testing
@testable import NoodleApp

extension RenderTests {
    @MainActor @Suite struct ModelLibraryRenderTests {
        /// Explicit local QA only. Fixture.home redirects the process home during rendering, so read first.
        @Test(.enabled(if: ProcessInfo.processInfo.environment["NOODLE_LIBRARY_SNAPSHOT"] != nil))
        func installedLibrary() async throws {
            let file = try #require(ProcessInfo.processInfo.environment["NOODLE_LIBRARY_SNAPSHOT"])
            let catalog = try JSONDecoder().decode([LocalModel].self, from: Data(contentsOf: URL(filePath: file)))
            let models = catalog.filter { $0.source == nil && $0.installed && $0.downloadable && $0.kind == .chat }
            try #require(!models.isEmpty)
            let store = ModelsPageStore(demo: true)
            store.showDemoCatalog(models)
            let library = ModelLibraryView(store: store, initialFilter: .installed, importModel: {}, removeModel: { _ in },
                                           selectModel: { _ in }).environment(\.productTone, Route.library.tone)
            let rendered = await RenderHarness.render(library, name: "installed-library", size: CGSize(width: 920, height: 800),
                                                      compositeAppKitControls: false)
            #expect(rendered.inkRatio > 0.02)
        }

        @Test func codingFixture() async throws {
            let store = ModelsPageStore(demo: true)
            let fixture = LocalModel(id: "fixture", name: "Coding fixture", bytes: 5_000_000_000,
                                     installed: true, downloadable: false, backend: .mlx)
            let models = [fixture, ModelRecommendationTests.liquid]
            store.showDemoCatalog(models)
            var data = ModelBenchmarks()
            data.runs.append(.init(date: "2026-12-30", model: fixture.id, bytes: fixture.bytes, backend: fixture.backend,
                                   result: .init(rate: 25, peakMB: 5100, solved: 5, firstPass: 4,
                                                 setup: "Test engine · MLX · 4K", unitTested: true)))
            let view = ModelForYouView(store: store, models: models, memory: 16 << 30, benchmarks: data, selectModel: { _ in })
            let narrow = await RenderHarness.render(view.padding(Space.page), name: "models-coding-fixture",
                                                    size: CGSize(width: 550, height: 265), compositeAppKitControls: false)
            #expect(narrow.inkRatio > 0.01)
        }

        @Test func adviceAndComparison() async throws {
            let store = ModelsPageStore(demo: true, demoState: .installed)
            let models = [ModelRecommendationTests.liquid, ModelRecommendationTests.gemma, ModelRecommendationTests.small]
            store.showDemoCatalog(models)
            let plan = try #require(ModelRecommendation.pick(models, goal: .memory,
                                                             memory: .init(total: 16 << 30, containers: 0), benchmarks: .init(), speeds: store.speeds))
            let library = ModelLibraryView(store: store, totalMemory: 16 << 30, importModel: {}, removeModel: { _ in },
                                           selectModel: { _ in }).environment(\.productTone, Route.library.tone)
            let compare = ModelCompareSheet(store: store, models: models, benchmarks: .init(), memory: 16 << 30,
                                             preferred: plan.model.id)
            let optimize = ModelOptimizeSheet(store: store, plan: plan, selectModel: { _ in })
            let narrow = await RenderHarness.render(library, name: "models-for-you", size: CGSize(width: 550, height: 560),
                                                    compositeAppKitControls: false)
            let sheet = await RenderHarness.render(compare, name: "models-compare", size: CGSize(width: 760, height: 560),
                                                   compositeAppKitControls: false)
            let preview = await RenderHarness.render(optimize, name: "models-optimize", size: CGSize(width: 520, height: 460), dark: true)
            #expect(narrow.inkRatio > 0.02 && sheet.inkRatio > 0.02 && preview.inkRatio > 0.02)
        }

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
