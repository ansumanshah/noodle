import Foundation
import NoodleModels
import SwiftUI
import Testing
import ViewInspector
@testable import NoodleApp

@MainActor @Suite struct ModelLicenseTests {
    static let page = URL(string: "https://example.com/LICENSE.md")
    static func model(_ license: String?, name: String = "Video") -> LocalModel {
        var model = LocalModel(id: "m-\(license ?? "none")", name: name, bytes: 4_000_000_000, installed: false, downloadable: true, backend: .mlx)
        model.license = license.map { ModelLicense(id: $0, url: page) }
        return model
    }

    /// How many downloads one press of the row's button starts.
    private func press(_ license: String?) throws -> Int {
        var downloads = 0
        let button = ModelDownloadButton(model: Self.model(license)) { downloads += 1 }
        try button.inspect().find(ViewType.Button.self).tap()
        return downloads
    }

    @Test func aLimitedLicenseStopsTheFirstPressAndAnOpenOneDoesNot() throws {
        #expect(try press("Apache-2.0") == 1)
        #expect(try press(nil) == 1)
        #expect(try press(ModelLicense.ltx) == 0)
        #expect(try press(ModelLicense.lfm) == 0)
        #expect(try press("LicenseRef-Someone-Else") == 0, "An unknown license with limits asks too.")
    }

    @Test func licensesReadInPlainWords() {
        #expect(ModelLicense(id: "Apache-2.0", url: nil).label == "Apache 2.0 license")
        #expect(ModelLicense(id: "Apache-2.0", url: nil).limitText == nil)
        let ltx = ModelLicense(id: ModelLicense.ltx, url: nil)
        #expect(ltx.label == "LTX-2 Community License" && ltx.limitText == ltx.limit)
        let lfm = ModelLicense(id: ModelLicense.lfm, url: nil)
        #expect(lfm.label == "LFM Open License 1.0" && lfm.limitText == lfm.limit)
        #expect(lfm.limitText?.contains("$10 million") == true)
        let other = ModelLicense(id: "LicenseRef-Someone-Else", url: nil)
        #expect(other.label == "Someone Else" && other.limitText != nil && other.limitText == other.limit)
    }

    @Test func oneClickPicksNeverHaveALimitedLicense() {
        let limited = Self.model(ModelLicense.ltx)
        #expect(ModelLibraryPolicy.recommended([limited], totalMemory: 64 << 30) == nil)
        let open = Self.model("Apache-2.0")
        #expect(ModelLibraryPolicy.recommended([limited, open], totalMemory: 64 << 30)?.id == open.id)
    }

    @Test func olderOutputWithoutALicenseStillReads() throws {
        let json = #"{"id":"gemma4","name":"Gemma 4","bytes":1,"installed":false,"downloadable":true}"#
        #expect(try JSONDecoder().decode(LocalModel.self, from: Data(json.utf8)).license == nil)
    }

    @Test func theLibraryNamesTheLicenseBeforeDownload() {
        let store = ModelsPageStore(demo: true, demoState: .installed)
        store.showDemoCatalog([Self.model("Apache-2.0", name: "Open"), Self.model(ModelLicense.ltx)])
        ViewText(ModelLibraryView(store: store, totalMemory: 64 << 30, bandwidth: 120, importModel: {}, removeModel: { _ in },
                                  selectModel: { _ in }), "models-library-license")
            .expect(shows: ["Apache 2.0 license", "LTX-2 Community License"])
    }
}
