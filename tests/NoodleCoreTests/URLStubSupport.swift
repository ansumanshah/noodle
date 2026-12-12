import Foundation

extension URLRequest {
    /// Path and absolute string of the request URL, empty when it has none, so stubs need no force unwrap.
    var urlPath: String { url?.path ?? "" }
    var urlString: String { url?.absoluteString ?? "" }
}

extension URLProtocol {
    /// Sends the response head to the client. Fails the load and returns false when the request has no valid URL or status.
    func sendResponse(status: Int, httpVersion: String? = nil, headers: [String: String]? = nil) -> Bool {
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: httpVersion, headerFields: headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return false
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        return true
    }
}
