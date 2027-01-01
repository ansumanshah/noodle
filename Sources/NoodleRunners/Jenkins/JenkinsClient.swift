import Foundation

/// Reads a Jenkins: its recent builds and the end of a log. It starts, stops and changes nothing.
public struct JenkinsClient: Sendable {
    let server: JenkinsServer
    let session: URLSession

    public init(_ server: JenkinsServer, session: URLSession = ServiceReader.plain) { self.server = server; self.session = session }
    /// The newest builds of every job, folders and branches included, newest first.
    public func builds(limit: Int = 200) async throws -> [JenkinsBuild] {
        let (data, _) = try await read(server.request("/api/json", query: [URLQueryItem(name: "tree", value: Self.tree())]), most: 32 << 20)
        guard let data, let found = try? JSONDecoder().decode(Folder.self, from: data) else { throw ServiceProblem(String(localized: "Something else than Jenkins answered at \(server.url.absoluteString).")) }
        return Array(found.builds([]).sorted { $0.started > $1.started }.prefix(limit))
    }

    /// The last part of a log. Jenkins says how long the log is before it sends any of it, so only the end is ever read.
    public func logTail(_ build: JenkinsBuild, bytes: Int = 32 << 10) async throws -> String {
        func ask(_ start: Int) -> URLRequest? { server.request(build.path + "/logText/progressiveText", query: [URLQueryItem(name: "start", value: "\(start)")]) }
        let (_, size) = try await read(ask(0), most: 0)
        let start = max(0, size - bytes)
        // A running build writes on while this is asked.
        guard let data = try await read(ask(start), most: bytes + 1 << 20).data else { throw ServiceProblem(String(localized: "This log grows too fast to show here.")) }
        let text = String(decoding: data, as: UTF8.self)
        // Cut in the middle of a line, so begin with the next one.
        return start == 0 ? text : text.firstIndex(of: "\n").map { String(text[text.index(after: $0)...]) } ?? text
    }

    public func page(_ build: JenkinsBuild) -> URL? { server.request(build.path + "/")?.url }

    /// Folders can hold folders, and a pipeline holds its branches: four levels cover an organisation, a repository and a branch.
    static func tree(_ depth: Int = 4) -> String {
        "jobs[name,builds[number,result,timestamp,duration,building]{0,10}" + (depth > 1 ? "," + tree(depth - 1) : "") + "]"
    }

    private func read(_ request: URLRequest?, most: Int) async throws -> (data: Data?, size: Int) {
        let (data, response) = try await ServiceReader.read(request, most: most, session: session, name: "Jenkins", check: Self.check)
        return (data, response.value(forHTTPHeaderField: "X-Text-Size").flatMap { Int($0) } ?? 0)
    }

    private static func check(_ response: HTTPURLResponse) throws {
        switch response.statusCode {
        case 200: return
        case 401: throw ServiceProblem(String(localized: "Jenkins does not know that name and token."), needsSignIn: true)
        // A company's gateway answers this too while the VPN is off, and that passes.
        case 403: throw ServiceProblem(String(localized: "Jenkins needs a name and an API token that may read its jobs."), needsSignIn: true, isFinal: false)
        case 404: throw ServiceProblem(String(localized: "Jenkins has no such page. If it is under a path, such as /jenkins, add that to the address."))
        case 300..<400: throw ServiceProblem(String(localized: "That address sends visitors to another server. Use the address Jenkins itself has."))
        case 503: throw ServiceProblem(String(localized: "Jenkins is still starting."))
        case let status: throw ServiceProblem(String(localized: "Jenkins answered with an error (\(status))."))
        }
    }

    private struct Folder: Decodable {
        struct Build: Decodable { let number: Int; let result: String?; let timestamp: Double; let duration: Double; let building: Bool? }
        struct Job: Decodable { let name: String; let builds: [Build]?; let jobs: [Job]? }
        let jobs: [Job]

        func builds(_ path: [String]) -> [JenkinsBuild] { jobs.flatMap { Self.builds($0, path) } }
        /// A year is the longest build shown; a number no build can have must not end the app.
        private static func whole(_ seconds: Double) -> Int { seconds.isFinite ? Int(min(max(seconds, 0), 31_536_000)) : 0 }
        private static func builds(_ job: Job, _ path: [String]) -> [JenkinsBuild] {
            let path = path + [job.name]
            return (job.builds ?? []).map { build in
                let started = Date(timeIntervalSince1970: build.timestamp / 1000)
                let isRunning = build.building == true
                let result: BuildResult = switch build.result {
                case _ where isRunning: .running
                case "SUCCESS": .passed
                case "UNSTABLE": .unstable
                case "FAILURE": .failed
                case "ABORTED", "NOT_BUILT": .stopped
                default: .unknown
                }
                return JenkinsBuild(job: path, number: build.number, result: result, started: started,
                                    seconds: whole(isRunning ? Date.now.timeIntervalSince(started) : build.duration / 1000))
            } + (job.jobs ?? []).flatMap { builds($0, path) }
        }
    }
}
