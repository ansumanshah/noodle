import Foundation
import NoodleCore
import NoodleRunners
import Observation

/// An Argo CD a team already runs, for reading only. The address and the token are in the Keychain.
@MainActor @Observable
final class ArgoStore {
    typealias Read = @Sendable (ArgoServer) async throws -> [ArgoApp]

    private static var live: ArgoStore?
    static func shared(demo: Bool) -> ArgoStore {
        if let live, live.demo == demo { return live }
        let made = demo ? DemoArgo.store() : ArgoStore()
        live = made
        return made
    }
    private static let secretID = UUID(uuid: (0x4E, 0x6F, 0x6F, 0x64, 0x6C, 0x65, 0x41, 0x72, 0x80, 0, 0, 0, 0, 0, 0, 1))

    private(set) var server: ArgoServer?
    private(set) var apps: [ArgoApp]?
    private(set) var problem: ServiceProblem?
    let demo: Bool
    @ObservationIgnored private let secrets: ToolServerSecrets
    @ObservationIgnored private let read: Read
    /// Goes up with every connect and disconnect, so only the newest one counts.
    @ObservationIgnored private var generation = 0

    init(secrets: ToolServerSecrets = .keychain, demo: Bool = false, read: @escaping Read = { try await ArgoClient($0).apps() }) {
        self.secrets = secrets; self.demo = demo; self.read = read
        let saved = secrets.load(Self.secretID)
        server = saved["address"].flatMap { try? ArgoServer($0, token: saved["token"] ?? "") }
    }

    /// Saved only once Argo CD has answered.
    func connect(_ address: String, token: String = "") async throws {
        let made = try ArgoServer(address, token: token)
        generation += 1
        let mine = generation, found = try await read(made)
        try Task.checkCancellation()
        guard mine == generation else { throw CancellationError() }
        try secrets.save(Self.secretID, ["address": made.url.absoluteString, "token": made.token])
        (server, apps, problem) = (made, found, nil)
    }

    func disconnect() throws {
        generation += 1
        try secrets.save(Self.secretID, [:])
        (server, apps, problem) = (nil, nil, nil)
    }

    func refresh() async {
        guard let server, problem?.isFinal != true else { return }
        do {
            let found = try await read(server)
            guard server == self.server else { return }
            if found != apps { apps = found }
            problem = nil
        } catch {
            guard server == self.server, !(error is CancellationError) else { return }
            problem = error as? ServiceProblem ?? ServiceProblem(error.localizedDescription)
        }
    }

    /// Made-up applications, already there when the page opens.
    func showDemo(_ made: [ArgoApp]) {
        server = try? ArgoServer("https://argocd.example.com")
        apps = made
    }
}
