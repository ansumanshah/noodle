import Foundation

/// Where a Jenkins is and how to sign in. The token is never shown or logged.
public struct JenkinsServer: Codable, Equatable, Sendable {
    public let url: URL
    public let user: String
    public let token: String

    /// A token goes out unprotected only to this Mac or the network it is on.
    public init(_ address: String, user: String = "", token: String = "") throws(ServiceProblem) {
        url = try ServiceAddress.url(address, name: "Jenkins", example: "https://jenkins.example.com")
        self.user = user.trimmingCharacters(in: .whitespacesAndNewlines)
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func request(_ path: String, query: [URLQueryItem] = []) -> URLRequest? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.percentEncodedPath += path
        if !query.isEmpty { parts.queryItems = query }
        guard let url = parts.url else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        if !user.isEmpty || !token.isEmpty { request.setValue("Basic " + Data("\(user):\(token)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization") }
        return request
    }
}

public struct JenkinsBuild: Identifiable, Equatable, Sendable {
    /// The folders the job is in, then its name, as Jenkins spells them.
    public let job: [String]
    public let number: Int
    public let result: BuildResult
    public let started: Date
    public let seconds: Int
    public var id: String { job.joined(separator: "/") + "#\(number)" }
    /// A branch called `feature/login` is a job called `feature%2Flogin`.
    public var name: String { job.map { $0.removingPercentEncoding ?? $0 }.joined(separator: " / ") }

    public init(job: [String], number: Int, result: BuildResult, started: Date, seconds: Int) {
        self.job = job; self.number = number; self.result = result; self.started = started; self.seconds = seconds
    }

    var path: String { job.map { "/job/" + ($0.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-_."))) ?? $0) }.joined() + "/\(number)" }
}
