import Foundation
import os
import Security

/// Requests to one database that speaks HTTP. No cookies, no cache, no proxy, and never on to another server.
final class DataHTTP: Sendable {
    private let address: DataAddress
    private let session: URLSession

    init(_ address: DataAddress) {
        self.address = address
        let settings = URLSessionConfiguration.ephemeral
        (settings.httpShouldSetCookies, settings.urlCache, settings.waitsForConnectivity) = (false, nil, false)
        settings.connectionProxyDictionary = [:]
        session = URLSession(configuration: settings, delegate: Trust(address), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }

    func request(_ path: String, _ settings: [String: String] = [:], seconds: Int) throws -> URLRequest {
        var parts = URLComponents()
        (parts.scheme, parts.host, parts.port) = (address.encryption == .off ? "http" : "https", address.host.contains(":") ? "[\(address.host)]" : address.host, address.port)
        parts.percentEncodedPath = path
        if !settings.isEmpty { parts.percentEncodedQuery = Self.query(settings) }
        guard let url = parts.url else { throw DataRefusal(String(localized: "The address of this database is not complete.")) }
        return URLRequest(url: url, timeoutInterval: Double(seconds) + 10)
    }

    /// In the order of the names, with everything but plain letters and digits escaped: a signature covers exactly these bytes.
    static func query(_ settings: [String: String]) -> String { settings.sorted { $0.key < $1.key }.map { "\(encoded($0.key))=\(encoded($0.value))" }.joined(separator: "&") }
    static func encoded(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: plain) ?? text }
    private static let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// Far above any answer Noodle asks for. A server that never stops would otherwise fill the memory.
    private static let most = 256 << 20

    func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        do {
            let (body, response) = try await Reply(most: Self.most).read(session.dataTask(with: request))
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, body)
        } catch let error as URLError {
            if error.code == .cancelled || Task.isCancelled { throw CancellationError() }
            if [.serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .secureConnectionFailed].contains(error.code) { throw DataRefusal(PostgresReader.unverified) }
            if error.code == .timedOut { throw DataRefusal(String(localized: "\(address.host) did not answer in time. Try again.")) }
            throw DataRefusal(String(localized: "Could not connect to \(address.host) on port \(String(address.port)). Check the address and that the database is running."))
        }
    }
}

/// What one request brings back, up to a size.
private final class Reply: NSObject, URLSessionDataDelegate {
    private struct State { var body = Data(), isTooLong = false, waiting: CheckedContinuation<(Data, URLResponse?), any Error>? }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let most: Int
    init(most: Int) { self.most = most }

    func read(_ task: URLSessionDataTask) async throws -> (Data, URLResponse?) {
        task.delegate = self
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiting in
                state.withLock { $0.waiting = waiting }
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    func urlSession(_: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let isTooLong = state.withLock { state in
            state.isTooLong = state.isTooLong || state.body.count + data.count > most
            if !state.isTooLong { state.body.append(data) }
            return state.isTooLong
        }
        if isTooLong { dataTask.cancel() }
    }

    func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (waiting, body, isTooLong) = state.withLock { state in
            defer { state.waiting = nil }
            return (state.waiting, state.body, state.isTooLong)
        }
        if isTooLong { waiting?.resume(throwing: DataRefusal(String(localized: "The database sent far more than was asked for, so Noodle stopped reading."))) } else if let error { waiting?.resume(throwing: error) } else { waiting?.resume(returning: (body, task.response)) }
    }
}

/// Which certificates are believed. Never follows a server elsewhere: the password would go along.
private final class Trust: NSObject, URLSessionTaskDelegate, Sendable {
    private let address: DataAddress
    init(_ address: DataAddress) { self.address = address }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = challenge.protectionSpace.serverTrust else { return (.performDefaultHandling, nil) }
        if address.encryption == .unverified { return (.useCredential, URLCredential(trust: trust)) }
        guard let file = address.certificateFile else { return (.performDefaultHandling, nil) }
        let own = Self.certificates(file)
        guard !own.isEmpty, SecTrustSetAnchorCertificates(trust, own as CFArray) == errSecSuccess, SecTrustEvaluateWithError(trust, nil) else { return (.cancelAuthenticationChallenge, nil) }
        return (.useCredential, URLCredential(trust: trust))
    }

    private static func certificates(_ file: String) -> [SecCertificate] {
        guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return [] }
        return text.matches(of: #/-----BEGIN CERTIFICATE-----([\s\S]*?)-----END CERTIFICATE-----/#).compactMap {
            Data(base64Encoded: String($0.output.1), options: .ignoreUnknownCharacters).flatMap { SecCertificateCreateWithData(nil, $0 as CFData) }
        }
    }
}
