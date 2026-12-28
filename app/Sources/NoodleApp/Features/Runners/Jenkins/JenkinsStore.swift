import Foundation
import NoodleCore
import NoodleRunners
import Observation

/// One Jenkins and its recent builds. The address and the token are in the Keychain.
@MainActor @Observable
final class JenkinsStore {
    /// What the page needs from the outside, so tests and the demo can answer themselves.
    struct Outside: Sendable {
        var builds: @Sendable (JenkinsServer) async throws -> [JenkinsBuild] = { try await JenkinsClient($0).builds() }
        var log: @Sendable (JenkinsServer, JenkinsBuild) async throws -> String = { try await JenkinsClient($0).logTail($1) }
        var nearby: @Sendable () async -> [Nearby] = { await Nearby.find(DockerAPI(path: NoodlePaths.resolve().socket.path)) }
    }

    /// A Jenkins running in Noodle on this Mac.
    struct Nearby: Identifiable, Equatable, Sendable {
        let id: String, name: String, address: String

        static func find(_ docker: any DockerService) async -> [Nearby] {
            ((try? await docker.containers()) ?? []).filter { $0.state == "running" }.compactMap(Nearby.init).sorted { $0.name < $1.name }
        }
        init(id: String, name: String, address: String) { self.id = id; self.name = name; self.address = address }
        init?(_ container: ContainerSummary) {
            let image = container.image.split(separator: "/").suffix(2).joined(separator: "/").lowercased()
            guard image.contains("jenkins"), !image.contains("agent"),
                  let port = container.ports.first(where: { $0.type == "tcp" && $0.privatePort == 8080 && ["", "0.0.0.0", "127.0.0.1", "::"].contains($0.ip ?? "") })?.publicPort else { return nil }
            self.init(id: container.id, name: container.name, address: "http://127.0.0.1:\(port)")
        }
    }

    private static var live: JenkinsStore?
    static func shared(demo: Bool) -> JenkinsStore {
        if let live, live.demo == demo { return live }
        let made = demo ? DemoJenkins.store() : JenkinsStore()
        live = made
        return made
    }
    private static let secretID = UUID(uuid: (0x4E, 0x6F, 0x6F, 0x64, 0x6C, 0x65, 0x4A, 0x65, 0x80, 0, 0, 0, 0, 0, 0, 1))

    private(set) var server: JenkinsServer?
    private(set) var builds: [JenkinsBuild]?
    private(set) var problem: ServiceProblem?
    private(set) var nearby: [Nearby] = []
    /// The end of the open build's log, and which build that is.
    private(set) var log: (id: JenkinsBuild.ID, text: String)?
    let demo: Bool
    @ObservationIgnored private let secrets: ToolServerSecrets
    @ObservationIgnored private let outside: Outside
    /// Goes up with every connect and disconnect, so only the newest one counts.
    @ObservationIgnored private var generation = 0

    init(secrets: ToolServerSecrets = .keychain, outside: Outside = Outside(), demo: Bool = false) {
        self.secrets = secrets; self.outside = outside; self.demo = demo
        let saved = secrets.load(Self.secretID)
        server = saved["address"].flatMap { try? JenkinsServer($0, user: saved["user"] ?? "", token: saved["token"] ?? "") }
    }

    /// Saved only once Jenkins has answered.
    func connect(_ address: String, user: String = "", token: String = "") async throws {
        let made = try JenkinsServer(address, user: user, token: token)
        generation += 1
        let mine = generation, found = try await outside.builds(made)
        try Task.checkCancellation()
        guard mine == generation else { throw CancellationError() }
        try secrets.save(Self.secretID, ["address": made.url.absoluteString, "user": made.user, "token": made.token])
        (server, builds, problem, log) = (made, found, nil, nil)
    }

    func disconnect() throws {
        generation += 1
        try secrets.save(Self.secretID, [:])
        (server, builds, problem, log) = (nil, nil, nil, nil)
    }

    func refresh() async {
        guard let server else {
            let found = await outside.nearby()
            if self.server == nil, found != nearby { nearby = found }
            return
        }
        // Asked again and again with a token it refuses, a server may lock the person out.
        guard problem?.isFinal != true else { return }
        do {
            let found = try await outside.builds(server)
            guard server == self.server else { return }
            if found != builds { builds = found }
            problem = nil
        } catch {
            guard server == self.server, !(error is CancellationError) else { return }
            problem = error as? ServiceProblem ?? ServiceProblem(error.localizedDescription)
        }
    }

    func loadLog(_ build: JenkinsBuild) async {
        guard let server else { return }
        let text: String
        do { text = try await outside.log(server, build) } catch {
            guard !(error is CancellationError) else { return }
            text = error.localizedDescription
        }
        guard !Task.isCancelled, server == self.server else { return }
        if log?.id != build.id || log?.text != text { log = (build.id, text) }
    }

    /// Made-up builds, already there when the page opens.
    func showDemo(_ made: [JenkinsBuild]) {
        server = try? JenkinsServer("https://jenkins.example.com")
        builds = made
    }
}
