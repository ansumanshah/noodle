import Foundation

/// Reads from a service at an address someone typed: never more than asked for, and never on to another server.
public enum ServiceReader {
    private static let sameHost = SameHost()
    /// Keeps no cookies and nothing on disk, and gives up on a server that trickles.
    public static let plain: URLSession = {
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForResource = 60
        return URLSession(configuration: settings)
    }()

    /// At most `most` bytes, nil when there is more. `check` turns a status into words.
    static func read(_ request: URLRequest?, most: Int, session: URLSession, name: String, check: (HTTPURLResponse) throws -> Void) async throws -> (data: Data?, response: HTTPURLResponse) {
        guard let request, let url = request.url else { throw ServiceProblem(String(localized: "That is not a web address.")) }
        do {
            let (bytes, answer) = try await session.bytes(for: request, delegate: sameHost)
            defer { bytes.task.cancel() }
            guard let response = answer as? HTTPURLResponse else { throw ServiceProblem(String(localized: "\(url.host() ?? name) did not answer like a web server.")) }
            try check(response)
            guard most > 0, response.expectedContentLength <= Int64(most) else { return (nil, response) }
            var data = Data()
            for try await byte in bytes {
                guard data.count < most else { return (nil, response) }
                data.append(byte)
            }
            return (data, response)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            if [.serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate].contains(error.code) {
                throw ServiceProblem(String(localized: "This Mac does not trust the certificate of \(url.host() ?? name). A company's own certificate has to be in the Keychain, marked as trusted."))
            }
            throw ServiceProblem(String(localized: "\(name) at \(url.host() ?? String(localized: "that address")) does not answer. \(error.localizedDescription)"))
        }
    }
}

/// A redirect to another server would take the question there. The answer then is the redirect itself.
private final class SameHost: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        let from = task.originalRequest?.url, to = request.url
        return from?.host == to?.host && from?.port == to?.port && from?.scheme == to?.scheme ? request : nil
    }
}
