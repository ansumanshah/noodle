import Foundation
import NoodleCore

// Public HTTPS links are separate helpers. This file does not implement Docker's legacy --link.

extension Engine {

    public func startPublicLink(_ ref: String, port: Int?, confirmed: Bool, allowPrivileged: Bool,
                                password: String? = nil, user: String? = nil) async throws -> PublicLinkStatus {
        guard !CompanySettings.current.arePublicLinksOff else { throw EngineError.badRequest("\(CompanyRefusal.publicLinks)") }
        guard confirmed else { throw EngineError.invalid("publishing requires --yes or interactive confirmation") }
        let gate = try await Self.linkGate(password: password, user: user)
        let target = try publicLinkTarget(ref, port: port, allowPrivileged: allowPrivileged)
        let startedAt = containers[target.containerID]?.startedAt
        let binary = try await Task.detached { try PublicLinkManager.binary(paths: self.paths) }.value
        // Downloading can suspend this actor. Recheck both identity and lifetime before opening anything.
        let checked = try publicLinkTarget(target.containerID, port: target.containerPort, allowPrivileged: allowPrivileged)
        guard checked.containerIP == target.containerIP, containers[target.containerID]?.startedAt == startedAt else {
            throw EngineError.invalid("container changed while preparing the link; run the command again")
        }
        guard let manager = PublicLinkRegistry.shared.manager(self, create: true) else {
            throw EngineError.unavailable("daemon is shutting down; public link was not started")
        }
        let guest = runtime(target.containerID).guest
        let listener = try PortListener(proto: "tcp", hostIP: "127.0.0.1", hostPort: 0,
                                        containerIP: target.containerIP, containerPort: target.containerPort,
                                        noodleOwned: true) { [weak self] op, ip, port in
            guard let self, await self.publicLinkStillValid(target, startedAt: startedAt) else {
                throw EngineError.invalid("container lifetime ended")
            }
            let stream = try await guest.openStream(op, ["ip": .string(ip), "port": .int(Int64(port))])
            guard await self.publicLinkStillValid(target, startedAt: startedAt) else {
                stream.close()
                throw EngineError.invalid("container lifetime ended while connecting")
            }
            return stream
        }
        // The manager owns the listener, not Engine.listeners: container teardown must not free the port while the helper may
        // still be alive. Per-connection checks and the lifecycle events stop traffic instead.
        // Every link gets the proxy, so a password can be added later without a new URL.
        let proxy: PublicLinkProxy
        do {
            let made = try PublicLinkProxy(gate: gate, upstreamPort: listener.hostPort)
            try await Task.detached { try made.start() }.value
            proxy = made
        } catch { listener.stop(); throw error }
        let id: String
        do {
            id = try manager.prepare(target, listener: listener, proxy: proxy, protected: gate != nil, liveContainers: Set(containers.keys))
        } catch { proxy.stop(); throw error }
        do {
            try await Task.detached { try manager.launch(id, binary: binary) }.value
            for _ in 0..<150 {
                try Task.checkCancellation()
                guard let status = manager.status(id) else { throw EngineError.internalError("link disappeared") }
                if status.state == "running" { return status }
                if status.state != "starting" { throw EngineError.unavailable(status.detail ?? "tunnel stopped") }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw EngineError.unavailable("cloudflared did not provide a public URL within 15 seconds")
        } catch {
            manager.stop(id, reason: "link startup failed")
            throw error
        }
    }

    /// Password on (or rotated) with a password, off with nil. The link keeps its URL.
    public func setPublicLinkAuth(_ id: String, password: String?, user: String? = nil) async throws -> PublicLinkStatus {
        let gate = try await Self.linkGate(password: password, user: user)
        guard let manager = PublicLinkRegistry.shared.manager(self, create: false) else { throw EngineError.notFound("No live public link: \(id)") }
        return try manager.setAuth(id, gate: gate)
    }

    /// PBKDF2 is slow on purpose: it runs off this actor. The secret is never logged or kept beyond the hash.
    static func linkGate(password: String?, user: String?) async throws -> LinkAuthGate? {
        guard let password else {
            if user != nil { throw EngineError.invalid("a user name needs a password") }
            return nil
        }
        guard (8...256).contains(password.utf8.count) else { throw EngineError.invalid("the password must be 8 to 256 bytes") }
        if let user, user.isEmpty || user.utf8.count > 64 || user.contains(":") || user.unicodeScalars.contains(where: { $0.value < 0x21 }) {
            throw EngineError.invalid("the user name must be 1 to 64 characters with no colon or spaces")
        }
        return await Task.detached { LinkAuthGate(password: PasswordHash(password: password), user: user) }.value
    }

    private func publicLinkStillValid(_ target: PublicLinkTarget, startedAt: Date?) -> Bool {
        guard let c = containers[target.containerID] else { return false }
        return c.status == .running && c.startedAt == startedAt && c.endpoints[c.primaryNetwork]?.ip == target.containerIP
            && namespaceSiblings(of: target.containerID).isEmpty
    }

    /// Other live containers (starting, running, paused or restarting) whose network mode joins this container's namespace.
    func namespaceSiblings(of id: String) -> [ContainerRecord] {
        guard let c = containers[id] else { return [] }
        return containers.values.filter { other in
            guard other.id != id, other.isRunningLike || starting.contains(other.id),
                  other.hostConfig.NetworkMode.hasPrefix("container:") else { return false }
            if let joined = other.joinedNetwork { return joined == id }
            let target = String(other.hostConfig.NetworkMode.dropFirst("container:".count))
            return target == id || target == c.name || (target.count >= 4 && id.hasPrefix(target))
        }
    }

    public func publicLinks() -> [PublicLinkStatus] {
        PublicLinkRegistry.shared.manager(self, create: true)?.all() ?? []
    }

    public func stopPublicLink(_ id: String) async throws {
        guard let manager = PublicLinkRegistry.shared.manager(self, create: true) else { return }
        if id == "--all" {
            let statuses = manager.all()
            manager.stopAll(reason: "stopped by user")
            await Task.detached { manager.waitForExit(statuses.map(\.id)) }.value
            return
        }
        guard manager.status(id) != nil else { throw EngineError.notFound("No such public link: \(id)") }
        manager.stop(id, reason: "stopped by user")
        await Task.detached { manager.waitForExit([id]) }.value
    }

    // Called from Engine.shutdown and Engine.emit before publishing lifecycle events.
    func shutdownPublicLinks() async {
        guard let manager = PublicLinkRegistry.shared.close(self) else { return }
        let ids = manager.all().map(\.id)
        manager.stopAll(reason: "daemon stopped; links are never restored")
        await Task.detached { manager.waitForExit(ids) }.value
    }
    func revokePublicLinks(type: String, action: String, id: String, attributes: [String: String]) {
        let containerID: String
        if type == "network", action == "disconnect", let affected = attributes["container"] {
            containerID = affected
        } else if type == "container", ["die", "stop", "destroy", "kill", "pause"].contains(action) {
            containerID = id
        } else if type == "container", ["start", "unpause", "restart"].contains(action) {
            // A sibling that joins a published container's namespace later would be exposed by the link.
            guard let joined = containers[id], joined.hostConfig.NetworkMode.hasPrefix("container:") else { return }
            let target = String(joined.hostConfig.NetworkMode.dropFirst("container:".count))
            for owner in containers.values where owner.id != id && (target == owner.id || target == owner.name || (target.count >= 4 && owner.id.hasPrefix(target))) {
                PublicLinkRegistry.shared.manager(self, create: false)?.stopContainer(owner.id)
            }
            return
        } else { return }
        PublicLinkRegistry.shared.manager(self, create: false)?.stopContainer(containerID)
    }
}
