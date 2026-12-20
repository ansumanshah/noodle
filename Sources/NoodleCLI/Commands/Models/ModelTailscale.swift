import Foundation
import NoodleCore

/// Publishes the model server's HTTPS relay inside the user's tailnet with the Tailscale they already run. `tailscale serve`
/// answers on its own port with a certificate devices already trust; the model key is still needed. The entry exists only while
/// the relay runs: a program that took the relay's port later would be sent requests with the key.
struct ModelTailscale {
    /// Our port on the tailnet. Funnel (the public internet) accepts only 443, 8443 and 10000, so it can never expose this one.
    static let port = 11347

    let root: URL
    /// Runs the Tailscale CLI; nil when Tailscale is not installed. Tests pass a fake.
    var run: ((_ args: [String]) -> (code: Int32, out: String))? = ModelTailscale.installed

    private static var installed: (([String]) -> (code: Int32, out: String))? {
        ["/usr/local/bin/tailscale", "/opt/homebrew/bin/tailscale", "/Applications/Tailscale.app/Contents/MacOS/Tailscale"]
            .first(where: FileManager.default.isExecutableFile).map { path in
                // The app's own binary opens its window instead of acting as the CLI without this.
                // Its warnings go to stderr and would break the JSON.
                { runWithTimeout(path, $0, environment: env.merging(["TAILSCALE_BE_CLI": "1"]) { $1 }, timeout: 15,
                                 errorOutput: $0.contains("--json") ? FileHandle.nullDevice : nil) }
            }
    }

    private struct Status: Decodable {
        struct Device: Decodable { let DNSName: String? }
        let BackendState: String
        let `Self`: Device?
        let CertDomains: [String]?
    }

    private struct Serve: Decodable {
        struct Site: Decodable { let Handlers: [String: Handler]? }
        struct Handler: Decodable { let Proxy: String? }
        struct Listener: Decodable {}
        let TCP: [String: Listener]?
        let Web: [String: Site]?
    }

    /// Kept in `models/tailscale.json` while the user wants sharing. `target` is set only while our entry may exist, so it
    /// says exactly which entry is ours to replace or remove.
    private struct Saved: Codable { var url: String?; var target: String? }
    private var file: URL { root.appendingPathComponent("models/tailscale.json") }
    private var saved: Saved? { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } }
    private func save(_ saved: Saved) throws { try JSONEncoder().encode(saved).write(to: file, options: .atomic) }

    private static func target(_ httpsPort: Int) -> String { "https+insecure://127.0.0.1:\(httpsPort)" }

    /// The user turned sharing on; the model server then publishes whenever it runs.
    var wanted: Bool { saved != nil }

    /// `https://<mac>.<tailnet>.ts.net:11347/v1` while the relay on `httpsPort` is published from this home.
    func baseURL(httpsPort: Int) -> String? { saved.flatMap { $0.target == Self.target(httpsPort) ? $0.url : nil } }

    /// Call only while the relay listens on `httpsPort`: Tailscale sends it requests that carry the key.
    func publish(httpsPort: Int) throws {
        guard let run else { throw CLIError("Tailscale is not installed on this Mac. Get it from https://tailscale.com/download") }
        let answer = run(["status", "--json"])
        guard let status = try? JSONDecoder().decode(Status.self, from: Data(answer.out.utf8)), status.BackendState == "Running",
              let name = status.`Self`?.DNSName?.trimmingCharacters(in: ["."]), !name.isEmpty else {
            throw CLIError("Tailscale is not connected on this Mac. Open Tailscale and sign in")
        }
        // Without certificates `tailscale serve` waits for someone to turn them on.
        guard status.CertDomains?.contains(name) == true else {
            throw CLIError("HTTPS certificates are off for your Tailscale network. Turn them on at https://login.tailscale.com/admin/dns")
        }
        let target = Self.target(httpsPort), before = saved, current = try entry()
        guard current == .free || current == .proxy(target) || current == before?.target.map(Entry.proxy) else {
            throw CLIError("Tailscale already serves something else on port \(Self.port). See 'tailscale serve status'")
        }
        // Recorded first: a run killed after `serve` must still know the entry is ours.
        try save(Saved(url: "https://\(name):\(Self.port)/v1", target: target))
        let served = run(["serve", "--bg", "--yes", "--https=\(Self.port)", target])
        guard served.code == 0 else {
            if let before { try save(before) } else { try FileManager.default.removeItem(at: file) }
            throw CLIError("Tailscale could not share the model: \(served.out)")
        }
    }

    /// Opens the page once, which makes Tailscale fetch its certificate (39 s the first time, measured), so the phone does not
    /// wait for it. A Mac that cannot resolve its own tailnet name is still shared, so failure is ignored.
    static func openPage(_ baseURL: String) {
        _ = runWithTimeout("/usr/bin/curl", ["-fsS", "-o", "/dev/null", "--noproxy", "*", "--max-time", "90",
                                             baseURL.dropLast(3) + ModelPhonePage.path], timeout: 95)
    }

    /// Removes our entry and nothing else. Throws, and keeps the record, when it may still be there.
    func unpublish() throws {
        guard let saved, let target = saved.target else { return }
        guard let run else {
            throw CLIError("Tailscale's command line tool was not found. If Tailscale is still installed, run 'tailscale serve --https=\(Self.port) off'")
        }
        if try entry() == .proxy(target) {
            let removed = run(["serve", "--yes", "--https=\(Self.port)", "off"])
            guard removed.code == 0 else {
                throw CLIError("Tailscale still shares port \(Self.port). Run 'tailscale serve --https=\(Self.port) off': \(removed.out)")
            }
        }
        try save(Saved())
    }

    /// Unpublishes and stops publishing at model starts.
    func turnOff() throws {
        guard wanted else { return }
        try unpublish()
        try FileManager.default.removeItem(at: file)
    }

    private enum Entry: Equatable { case free, proxy(String), other }

    private func entry() throws -> Entry {
        guard let answer = run?(["serve", "status", "--json"]), answer.code == 0,
              let serve = try? JSONDecoder().decode(Serve.self, from: Data(answer.out.utf8)) else {
            throw CLIError("Tailscale did not say what it shares. Check 'tailscale serve status' for port \(Self.port)")
        }
        guard serve.TCP?["\(Self.port)"] != nil else { return .free }
        let handlers = serve.Web?.first { $0.key.hasSuffix(":\(Self.port)") }?.value.Handlers ?? [:]
        return handlers.count == 1 ? handlers["/"]?.Proxy.map(Entry.proxy) ?? .other : .other
    }
}
