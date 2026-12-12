import Testing
@testable import NoodleCore

@Suite struct KubectlPinTests {
    @Test func kubectlIsAPinnedSingleBinaryNotADockerPlugin() throws {
        let pin = try #require(Tools.extras.first { $0.name == "kubectl" })
        #expect(pin.kind == .binary)
        #expect(pin.version == "1.37.4")
        #expect(pin.sha256 == "8d1fa50cc2f7d4bce004a0fd91c3e4d25cb4f8af4ba72c0ca2f6087c594b4e70")
        #expect(pin.url(mirror: nil) == "https://dl.k8s.io/release/v1.37.4/bin/darwin/arm64/kubectl")
        #expect(!Tools.pluginNames.contains("kubectl"))
        #expect(!Tools.pins.contains { $0.name == "kubectl" })
    }
}
