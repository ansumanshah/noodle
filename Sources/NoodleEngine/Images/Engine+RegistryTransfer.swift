import Foundation
import NoodleCore
import NoodleImages

extension Engine {
    // MARK: pull / push

    /// Decode the `X-Registry-Auth` header (base64url JSON).
    public nonisolated static func decodeRegistryAuth(_ header: String?) -> RegistryCredential? {
        guard var h = header, !h.isEmpty else { return nil }
        h = h.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while h.count % 4 != 0 { h += "=" }
        guard let d = Data(base64Encoded: h), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        let user = o["username"] as? String, pass = o["password"] as? String
        let token = (o["identitytoken"] as? String) ?? (o["registrytoken"] as? String)
        if user == nil && pass == nil && token == nil { return nil }
        return RegistryCredential(username: user, password: pass, identityToken: token)
    }

    /// Pull, unpack into the guest as layers arrive. Events carry Docker's progress fields.
    public func pullImage(_ fromImage: String, tag: String? = nil, platform: String? = nil, registryAuth: String? = nil) -> AsyncThrowingStream<ProgressEvent, Error> {
        AsyncThrowingStream { cont in
            let task = Task {
                do {
                    var ref = fromImage
                    if let tag, !tag.isEmpty { ref = tag.hasPrefix("sha256:") ? "\(fromImage)@\(tag)" : "\(fromImage):\(tag)" }
                    do { _ = try ImageReference.parse(ref) } catch { throw EngineError.badRequest("\(error)") }
                    let plat = platform.flatMap { Platform.parse($0) }
                    try await self.runPull(ref, platform: plat, credential: Self.decodeRegistryAuth(registryAuth)) { cont.yield($0) }
                    cont.finish()
                } catch {
                    cont.finish(throwing: error is ImageError ? EngineError.internalError("\(error)") : error)
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    @discardableResult
    func runPull(_ ref: String, platform: Platform?, credential: RegistryCredential?, takingTag: Bool = true,
                 progress: @escaping ProgressHandler) async throws -> LocalImage {
        defer { malloc_zone_pressure_relief(nil, 0) }   // hand freed download/unpack buffers back to the OS
        return try await withActivity {
            let boot = Task { try await self.ensureGuest() }
            defer { boot.cancel() }
            let image: LocalImage
            do {
                image = try await imageStore.pull(ref, platform: platform, credential: credential, takingTag: takingTag, progress: progress) { [self] layer in
                    try await boot.value
                    try await ensureLayer(layer)
                }.image
            } catch let e as ImageError {
                throw Self.pullError(e, ref: ref)
            }
            emit("image", "pull", id: ref, attributes: ["name": ref])
            return image
        }
    }

    /// Docker's words for a name that does not exist or needs a sign-in: registries answer both the same way.
    static func pullError(_ error: ImageError, ref: String) -> EngineError {
        switch error {
        case .notFound, .denied: .notFound("pull access denied for \(ref), repository does not exist or may require 'docker login'")
        default: .internalError(error.description)
        }
    }

    public func pushImage(_ name: String, tag: String? = nil, platform: String? = nil, registryAuth: String? = nil) -> AsyncThrowingStream<ProgressEvent, Error> {
        AsyncThrowingStream { cont in
            let task = Task {
                do {
                    var ref = name
                    if let tag, !tag.isEmpty { ref += tag.hasPrefix("sha256:") ? "@\(tag)" : ":\(tag)" }
                    let wanted = try platform.map { try Self.parsePlatform($0) }
                    if wanted != nil { _ = try await self.localImage(ref, platform: platform) }
                    try await self.withActivity {
                        _ = try await self.imageStore.push(ref, platform: wanted, credential: Self.decodeRegistryAuth(registryAuth)) { cont.yield($0) }
                    }
                    self.emit("image", "push", id: ref, attributes: ["name": ref])
                    cont.finish()
                } catch let e as ImageError {
                    cont.finish(throwing: e.isNotFound ? EngineError.notFound("An image does not exist locally with the tag: \(name)") : EngineError.internalError(e.description))
                } catch { cont.finish(throwing: error) }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }
    /// `POST /auth`: check credentials against the registry. Nothing is stored here; the Docker CLI keeps its own credentials.
    public func registryLogin(serverAddress: String, username: String?, password: String?, identityToken: String?) async throws {
        let cred = RegistryCredential(username: username, password: password, identityToken: identityToken)
        do {
            try await imageStore.registry.login(serverAddress: serverAddress, credential: cred)
        } catch let e as ImageError {
            if case .unauthorized = e { throw EngineError.unauthorized(e.description) }
            throw EngineError.internalError(e.description)
        }
    }
}
