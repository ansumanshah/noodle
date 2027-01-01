import Foundation
import NoodleCore
import Observation

/// Settings reads happen on appearance or explicit refresh, never on a timer.
@MainActor
@Observable
final class SettingsNetworkStore {
    struct PublicLink: Decodable, Identifiable {
        let id: String
        let containerName: String
        let containerPort: Int
        let state: String
        let url: String?
        let detail: String?
        var passwordProtected: Bool?
    }

    struct FinderStatus: Decodable {
        var url: String?
        var mounted = false
        var mountpoint: String?
    }

    // The app depends on NoodleCore only. This DTO matches NoodleImages.ProxySettings's wire keys.
    struct ProxyConfiguration: Codable, Equatable {
        var mode = "system"
        var url: String?
        var exceptions: [String] = []
        var injectIntoContainers = false
    }

    var links: [PublicLink] = []
    var finder = FinderStatus()
    var showInFinder = false
    var proxy = ProxyConfiguration()
    var savedProxy = ProxyConfiguration()
    var busy = false
    @ObservationIgnored private var passwordSaves: Task<Void, Never>?
    var loaded = false
    var linksNote: String?
    var finderNote: String?
    var mountingFinder = false
    var proxyNote: String?

    private func request(_ env: AppEnvironment, _ method: String, _ route: String,
                         body: Data? = nil, timeout: Double = 10) async throws -> Data {
        let reply = try await DockerSocket(path: env.paths.socket.path).request(
            method, route, body: body, contentType: body == nil ? nil : "application/json", timeout: timeout)
        guard (200..<300).contains(reply.status) else {
            // Proxy failures can contain credentials; never echo arbitrary server errors.
            throw HTTPFailure(status: reply.status, message: String(localized: "Settings request failed (HTTP \(reply.status))."))
        }
        return reply.body
    }

    func refresh(env: AppEnvironment) async {
        guard !busy, !env.demo else { return }
        busy = true
        defer { busy = false }
        do {
            links = try JSONDecoder().decode([PublicLink].self, from: await request(env, "GET", "/noodle/links"))
            linksNote = nil
        } catch { linksNote = String(localized: "Could not load public links. \(error.localizedDescription)") }
        showInFinder = VMSettings.load(paths: env.paths).showInFinder == true
        do {
            finder = try JSONDecoder().decode(FinderStatus.self, from: await request(env, "GET", "/noodle/finder"))
            finderNote = nil
        } catch { finderNote = String(localized: "Could not load Finder state. \(error.localizedDescription)") }
        do {
            let value = try JSONDecoder().decode(ProxyConfiguration.self, from: await request(env, "GET", "/noodle/proxy"))
            proxy = value
            savedProxy = value
            loaded = true
            proxyNote = nil
        } catch { proxyNote = String(localized: "Could not load proxy settings. \(error.localizedDescription)") }
    }

    func stopLink(_ id: String, env: AppEnvironment) async {
        guard !busy, !env.demo else { return }
        busy = true
        do {
            let data = try JSONEncoder().encode(["id": id])
            _ = try await request(env, "POST", "/noodle/links/stop", body: data)
            links = try JSONDecoder().decode([PublicLink].self, from: await request(env, "GET", "/noodle/links"))
            linksNote = nil
        } catch { linksNote = String(localized: "Could not stop or refresh the link. \(error.localizedDescription)") }
        busy = false
    }

    /// Password on or rotated with a value, off with nil. The link keeps its URL. The password is sent only to noodled.
    func setLinkPassword(_ id: String, password: String?, env: AppEnvironment) async {
        guard !env.demo else { return }
        // Saves run one at a time in the order asked, so "set" then "remove" cannot swap.
        let earlier = passwordSaves
        let save = Task { await earlier?.value; await self.applyLinkPassword(id, password: password, env: env) }
        passwordSaves = save
        await save.value
    }

    private func applyLinkPassword(_ id: String, password: String?, env: AppEnvironment) async {
        // Waits instead of returning: a dropped save would leave the link open without a password.
        while busy { try? await Task.sleep(for: .milliseconds(50)) }
        busy = true
        defer { busy = false }
        do {
            var body = ["id": id]
            if let password { body["password"] = password }
            _ = try await request(env, "POST", "/noodle/links/auth", body: try JSONEncoder().encode(body))
            links = try JSONDecoder().decode([PublicLink].self, from: await request(env, "GET", "/noodle/links"))
            linksNote = nil
        } catch { linksNote = String(localized: "Could not change the link password. Use 8 to 256 characters. \(error.localizedDescription)") }
    }

    /// The switch: keeps Noodle in Finder's Locations now and at every engine start.
    func setShowInFinder(_ on: Bool, env: AppEnvironment) async { await runFinder(["show", on ? "on" : "off"], env: env) }

    /// Mounts for now, without changing the setting.
    func mountFinder(env: AppEnvironment) async { await runFinder(["mount"], env: env) }

    private func runFinder(_ arguments: [String], env: AppEnvironment) async {
        guard !busy, !env.demo else { return }
        busy = true
        let result = await CLI.run(["finder"] + arguments, timeout: 30)
        showInFinder = VMSettings.load(paths: env.paths).showInFinder == true
        finderNote = result.code == 0 ? nil : String(localized: "Finder operation failed. Refresh to check its state. \(result.output.trimmingCharacters(in: .whitespacesAndNewlines))")
        do {
            finder = try JSONDecoder().decode(FinderStatus.self, from: await request(env, "GET", "/noodle/finder"))
        } catch { finderNote = String(localized: "Could not refresh Finder state. \(error.localizedDescription)") }
        busy = false
    }

    /// One click: mount first when needed (the only time the view is turned on), then open the folder.
    func openFinder(mount: () async -> Void, open: (String) -> Void) async {
        if !finder.mounted {
            mountingFinder = true
            await mount()
            mountingFinder = false
        }
        guard finder.mounted, let path = finder.mountpoint else {
            if finderNote == nil { finderNote = String(localized: "Could not mount the Finder view.") }
            return
        }
        open(path)
    }

    func saveProxy(env: AppEnvironment) async {
        guard !busy, !env.demo, loaded else { return }
        busy = true
        defer { busy = false }
        do {
            let body = try JSONEncoder().encode(proxy)
            let value = try JSONDecoder().decode(ProxyConfiguration.self,
                from: await request(env, "POST", "/noodle/proxy", body: body))
            proxy = value
            savedProxy = value
            proxyNote = String(localized: "Saved. Container injection applies to new containers only.")
        } catch { proxyNote = String(localized: "Could not save proxy settings. Check the HTTP URL and container injection settings. Credentials cannot be injected.") }
    }

    func testProxy(env: AppEnvironment) async {
        guard !busy, !env.demo, loaded, proxy == savedProxy else { return }
        busy = true
        defer { busy = false }
        do {
            // Fetch a manifest through the daemon's registry client, without pulling image layers or starting a VM.
            _ = try await request(env, "GET", "/distribution/docker.io/library/alpine:latest/json", timeout: 20)
            proxyNote = String(localized: "Registry connection succeeded using the saved settings.")
        } catch { proxyNote = String(localized: "Registry connection failed or timed out. Check the proxy, bypass rules and internet connection.") }
    }
}
