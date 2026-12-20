import CoreImage
import SwiftUI
import Testing
@testable import NoodleApp

@MainActor @Suite struct ModelPhoneLinkTests {
    private let key = String(repeating: "ab12", count: 16)
    private let on: [String: Any] = ["httpsBaseURL": "https://studio.local:11346/v1", "caCertificate": "/tmp/ca.pem"]

    @Test func codeScansBackToTheChatPageWithTheKeyInTheFragment() throws {
        let link = try #require(ModelPhoneLink(network: on, key: key))
        #expect(link.page.absoluteString == "https://studio.local:11346/chat#\(key)" && link.page.query == nil)
        let code = CIImage(cgImage: try #require(link.code))
            .composited(over: CIImage(color: .white).cropped(to: CGRect(x: -80, y: -80, width: 800, height: 800)))
        let found = CIDetector(ofType: CIDetectorTypeQRCode, context: nil)?.features(in: code) as? [CIQRCodeFeature]
        #expect(found?.first?.messageString == link.page.absoluteString)
    }

    @Test func noLinkWithoutHTTPSOrWithAnUnreadableKey() {
        #expect(ModelPhoneLink(network: ["httpsNote": "port 11346 is in use"], key: key) == nil)
        #expect(ModelPhoneLink(network: on, key: "noodle: no key") == nil)
    }

    @Test(arguments: [false, true]) func sheetRenders(tailscale: Bool) async throws {
        let shared = tailscale ? on.merging(["tailscaleBaseURL": "https://studio.tail1.ts.net:11347/v1"]) { $1 } : on
        let link = try #require(ModelPhoneLink(network: shared, key: key))
        #expect((link.certificate == nil) == tailscale && link.page.port == (tailscale ? 11347 : 11346))
        let sheet = ModelPhoneSheet(load: { _ in .success(link) }).buttonStyle(.neutralAction)
        let r = await RenderHarness.render(sheet, name: tailscale ? "model-phone-sheet-tailscale" : "model-phone-sheet",
                                           size: CGSize(width: 380, height: 620))
        #expect(r.image != nil)
    }
}
