import Foundation

/// GitHub numbers steps independently of array indexes, including skipped steps and post-job cleanup.
public struct GitHubStep: Identifiable, Equatable, Sendable {
    public let id: Int
    public let name: String
    public let result: BuildResult
    public let start: Date?
    public let end: Date?

    public init(id: Int, name: String, result: BuildResult, start: Date?, end: Date?) {
        self.id = id; self.name = name; self.result = result; self.start = start; self.end = end
    }

    init?(_ item: [String: Any]) {
        guard let number = item["number"] as? Int, let name = item["name"] as? String else { return nil }
        id = number
        self.name = name
        let conclusion = item["conclusion"] as? String
        result = BuildResult(status: item["status"] as? String ?? (conclusion == nil ? "queued" : "completed"), conclusion: conclusion)
        start = (item["started_at"] as? String).flatMap(Self.date)
        end = (item["completed_at"] as? String).flatMap(Self.date)
    }

    static func date(_ text: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)) ?? (try? Date.ISO8601FormatStyle().parse(text))
    }
}

/// Offsets in the displayed text, in the UTF-16 units NSTextView uses. Never written to runner history.
public struct GitHubJobLog: Sendable {
    public let text: String
    public let offsets: [Int: Int]
    public let failure: Int?
    /// Only the end of a very long log is kept.
    public let isCut: Bool

    public init(_ raw: String, steps: [GitHubStep], isCut: Bool = false) {
        self.isCut = isCut
        var lines: [(at: Date, offset: Int)] = []
        var errors: [(at: Date, offset: Int)] = []
        var output = ""
        var position = 0
        for line in raw.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var body = line.drop(while: { $0 == "\u{feff}" })
            if let space = body.prefix(40).firstIndex(of: " "), let at = GitHubStep.date(String(body[..<space])) {
                lines.append((at, position))
                body = body[body.index(after: space)...]
                if body.hasPrefix("##[error]") { errors.append((at, position)) }
            }
            output.append(contentsOf: body)
            output.append("\n")
            position += body.utf16.count + 1
        }
        var offsets: [Int: Int] = [:]
        var failure: Int?
        for step in steps {
            guard let start = step.start else { continue }
            // GitHub rounds the step times to seconds. The last second can include several log lines.
            let end = step.end?.addingTimeInterval(1) ?? .distantFuture
            let first = lines.first { $0.at >= start && $0.at < end }?.offset
            if step.result == .failed {
                let error = errors.first { $0.at >= start && $0.at < end }?.offset
                offsets[step.id] = error ?? first
                if failure == nil { failure = offsets[step.id] }
            } else {
                offsets[step.id] = first
            }
        }
        self.text = output
        self.offsets = offsets
        self.failure = failure ?? errors.first?.offset
    }
}

/// The log endpoint issues a temporary storage URL. Never forward GitHub credentials or cookies.
final class GitHubLogRedirect: NSObject, URLSessionTaskDelegate {
    static func download(from: URL?, to: URL?) -> URLRequest? {
        guard let from, let to, to.scheme == "https", let host = to.host?.lowercased(),
              to.user == nil, to.password == nil else { return nil }
        let same = host == from.host && to.port == from.port
        let storage = (to.port == nil || to.port == 443) &&
            (host.hasSuffix(".blob.core.windows.net") || host.hasSuffix(".actions.githubusercontent.com"))
        guard same || storage else { return nil }
        var clean = URLRequest(url: to, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        clean.httpShouldHandleCookies = false
        return clean
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        Self.download(from: task.originalRequest?.url, to: request.url)
    }
}

/// The end of a stream, from the start of a line. A failure is nearly always there.
struct LogTail {
    let limit: Int
    private(set) var isCut = false
    private var data = Data()

    init(limit: Int) { self.limit = limit }

    mutating func append(_ byte: UInt8) {
        data.append(byte)
        if data.count >= limit * 2 { trim() }
    }

    mutating func finish() -> String {
        if data.count > limit { trim() }
        guard isCut, let end = data.dropLast().firstIndex(of: UInt8(ascii: "\n")) else { return String(decoding: data, as: UTF8.self) }
        return String(decoding: data[data.index(after: end)...], as: UTF8.self)
    }

    private mutating func trim() {
        data = Data(data.suffix(limit))
        isCut = true
    }
}

extension GitHubRunnersAPI {
    /// Shown at once. A longer log keeps its end.
    static let shownLog = 4 << 20
    private static let mostLog = 256 << 20

    func jobLog(_ repo: GitHubRepo, job: GitHubRunJob) async throws -> GitHubJobLog {
        var request = request("/repos/\(repo.name)/actions/jobs/\(job.id)/logs")
        request.httpShouldHandleCookies = false
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: GitHubLogRedirect())
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else { throw RunnerAPIError.network }
            guard http.statusCode == 200 else {
                if http.statusCode == 404 || http.statusCode == 410 { throw ServiceProblem(String(localized: "GitHub has no log available for this job.")) }
                throw Self.failure(http)
            }
            guard response.expectedContentLength <= Self.mostLog else { throw RunnerAPIError.tooLarge }
            var tail = LogTail(limit: Self.shownLog), read = 0
            for try await byte in bytes {
                read += 1
                guard read <= Self.mostLog else { throw RunnerAPIError.tooLarge }
                tail.append(byte)
            }
            try Task.checkCancellation()
            let text = tail.finish()
            return GitHubJobLog(text, steps: job.steps, isCut: tail.isCut)
        } catch let error as RunnerAPIError { throw error }
        catch let problem as ServiceProblem { throw problem }
        catch { throw RunnerAPIError.network }
    }
}
