import Foundation
import Testing
import NoodleCore
@testable import NoodleImages

private final class HardeningProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: @Sendable (URLRequest) -> (Int, [String: String], Data) = { _ in (500, [:], Data()) }
    nonisolated(unsafe) static var tokenFetches = 0
    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if request.url?.path == "/token" { Self.tokenFetches += 1 }
        let (status, headers, body) = Self.handler(request)
        guard sendResponse(status: status, headers: headers) else { return }
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite(.serialized) struct RegistryHardeningTests {
    private let blob = Data(repeating: 7, count: 100_000)
    private var digest: String { Digest.sha256(blob) }

    private func rig(host: String) throws -> (RegistryClient, BlobStore, ImageReference, URL) {
        let root = testFolder.appendingPathComponent("noodle-hard-\(UUID().uuidString)")
        let paths = NoodlePaths(root: root)
        try paths.ensureDirectories()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [HardeningProtocol.self]
        HardeningProtocol.tokenFetches = 0
        let client = RegistryClient(config: DockerConfig(configDir: URL(fileURLWithPath: "/nonexistent"), environment: [:]),
                                    tempDirectory: paths.tmpDir, sessionConfiguration: cfg)
        return (client, BlobStore(paths: paths), try ImageReference.parse("\(host)/t/blob:1"), root)
    }

    @Test func oversizedBlobStreamFails() async throws {
        let (client, store, ref, root) = try rig(host: "127.0.0.1:5000"); defer { try? FileManager.default.removeItem(at: root) }
        HardeningProtocol.handler = { [blob] req in
            req.urlPath == "/v2/" ? (200, [:], Data()) : (200, [:], blob + blob)
        }
        await #expect(throws: (any Error).self) {
            try await client.fetchBlob(ref, digest: digest, expectedSize: Int64(blob.count), into: store)
        }
        #expect(!store.has(digest))
    }

    /// The token server's answer decides what a person is told: wrong name, wrong sign-in or a server in trouble.
    @Test(arguments: [(401, false, "denied"), (403, false, "denied"), (401, true, "unauthorized"), (403, true, "unauthorized"),
                      (429, false, "registry"), (503, true, "registry")])
    func aRefusedTokenSaysWhoIsAtFault(status: Int, signedIn: Bool, expected: String) async throws {
        let (client, _, _, root) = try rig(host: "registry.example"); defer { try? FileManager.default.removeItem(at: root) }
        HardeningProtocol.handler = { req in
            if req.urlPath == "/token" { return (status, [:], Data()) }
            return (401, ["WWW-Authenticate": "Bearer realm=\"https://registry.example/token\",service=\"r\""], Data())
        }
        let credential = signedIn ? RegistryCredential(username: "me", password: "old", identityToken: nil) : nil
        do {
            _ = try await client.authorization(scheme: "https", host: "registry.example", scope: "repository:t/blob:pull", credential: credential)
            Issue.record("a refused token was accepted")
        } catch let error as ImageError {
            #expect("\(Mirror(reflecting: error).children.first?.label ?? "")" == expected)
        }
    }

    @Test func tokenIsReusedAcrossBlobsAndClearedOn401() async throws {
        let (client, store, ref, root) = try rig(host: "registry.example"); defer { try? FileManager.default.removeItem(at: root) }
        let other = Data(repeating: 9, count: 5_000)
        let otherDigest = Digest.sha256(other)
        nonisolated(unsafe) var rejectOnce = false
        HardeningProtocol.handler = { [blob] req in
            let path = req.urlPath
            if path == "/v2" || path == "/v2/" { return (401, ["WWW-Authenticate": "Bearer realm=\"https://registry.example/token\",service=\"r\""], Data()) }
            if path == "/token" { return (200, [:], Data("{\"token\":\"t\",\"expires_in\":300}".utf8)) }
            if rejectOnce { rejectOnce = false; return (401, [:], Data()) }
            return (200, [:], path.hasSuffix(otherDigest) ? other : blob)
        }
        try await client.fetchBlob(ref, digest: digest, expectedSize: nil, into: store)
        try await client.fetchBlob(ref, digest: otherDigest, expectedSize: nil, into: store)
        #expect(HardeningProtocol.tokenFetches == 1, "got \(HardeningProtocol.tokenFetches)")
        let third = Data(repeating: 3, count: 100)
        let thirdDigest = Digest.sha256(third)
        HardeningProtocol.handler = { req in
            let path = req.urlPath
            if path == "/v2" || path == "/v2/" { return (401, ["WWW-Authenticate": "Bearer realm=\"https://registry.example/token\",service=\"r\""], Data()) }
            if path == "/token" { return (200, [:], Data("{\"token\":\"t\",\"expires_in\":300}".utf8)) }
            if rejectOnce { rejectOnce = false; return (401, [:], Data()) }
            return (200, [:], third)
        }
        rejectOnce = true
        try await client.fetchBlob(ref, digest: thirdDigest, expectedSize: nil, into: store)
        #expect(HardeningProtocol.tokenFetches == 2, "got \(HardeningProtocol.tokenFetches)")
    }
}
