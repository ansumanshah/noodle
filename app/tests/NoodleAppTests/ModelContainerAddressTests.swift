import Foundation
import Testing
@testable import NoodleApp

@MainActor @Suite struct ModelContainerAddressTests {
    @Test func theKeyInAContainerAddressIsNotOnScreen() throws {
        let secret = String(repeating: "0a", count: 32)
        let url = try #require(URL(string: "http://host.docker.internal:64302/model-runner/\(secret)/v1"))
        #expect(ModelEndpointAddress.shown(url) == "http://host.docker.internal:64302/model-runner/••••••••/v1")
        let own = try #require(URL(string: "http://127.0.0.1:11345/v1"))
        #expect(ModelEndpointAddress.shown(own) == own.absoluteString)
    }

    @Test func theDemoHasAnAddressForContainers() async throws {
        let connection = try await DemoDocker(mode: .normal).modelConnection()
        #expect(connection.host.hasPrefix("http://host.docker.internal:"))
    }
}
