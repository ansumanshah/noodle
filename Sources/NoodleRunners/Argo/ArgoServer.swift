import Foundation
import NoodleCore

/// An Argo CD a team already runs, and a token that reads it.
public struct ArgoServer: Equatable, Sendable {
    public let url: URL
    public let token: String

    public init(_ address: String, token: String = "") throws(ServiceProblem) {
        url = try ServiceAddress.url(address, name: "Argo CD", example: "https://argocd.example.com")
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func page(_ app: ArgoApp) -> URL { url.appending(path: "applications/\(app.namespace)/\(app.name)") }
}

/// Reads the applications of an Argo CD. It deploys and changes nothing.
public struct ArgoClient: Sendable {
    let server: ArgoServer
    let session: URLSession
    public init(_ server: ArgoServer, session: URLSession = ServiceReader.plain) { self.server = server; self.session = session }

    public func apps() async throws -> [ArgoApp] {
        var request = URLRequest(url: server.url.appending(path: "api/v1/applications"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        if !server.token.isEmpty { request.setValue("Bearer " + server.token, forHTTPHeaderField: "Authorization") }
        let data = try await ServiceReader.read(request, most: 64 << 20, session: session, name: "Argo CD", check: Self.check).data
        guard let data else { throw ServiceProblem(String(localized: "This Argo CD has more applications than Noodle can show.")) }
        guard let apps = ArgoApp.list(data) else { throw ServiceProblem(String(localized: "Something else than Argo CD answered at \(server.url.absoluteString).")) }
        return apps
    }

    private static func check(_ response: HTTPURLResponse) throws {
        switch response.statusCode {
        case 200: return
        case 401: throw ServiceProblem(String(localized: "Argo CD does not accept this token. It may have run out."), needsSignIn: true)
        // A company's gateway answers this too while the VPN is off, and that passes.
        case 403: throw ServiceProblem(String(localized: "This token may not see the applications. It needs the right to get applications."), needsSignIn: true, isFinal: false)
        case 404: throw ServiceProblem(String(localized: "Argo CD has no such page. If it is under a path, such as /argo-cd, add that to the address."))
        case 300..<400: throw ServiceProblem(String(localized: "That address sends visitors to another server. Use the address Argo CD itself has."))
        case let status: throw ServiceProblem(String(localized: "Argo CD answered with an error (\(status))."))
        }
    }
}
