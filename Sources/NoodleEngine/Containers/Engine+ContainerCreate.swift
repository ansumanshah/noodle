import Foundation
import NoodleCore
import NoodleImages

// MARK: - Create

extension Engine {
    static let adjectives = ["admiring", "agitated", "amazing", "angry", "awesome", "blissful", "bold", "brave", "busy", "charming", "clever",
                             "cool", "dazzling", "determined", "eager", "elated", "epic", "focused", "frosty", "gifted", "happy", "hopeful",
                             "jolly", "keen", "kind", "laughing", "lucid", "modest", "nifty", "optimistic", "peaceful", "quirky", "relaxed",
                             "serene", "sharp", "silly", "stoic", "sweet", "tender", "upbeat", "vigilant", "wizardly", "zen"]
    static let surnames = ["archimedes", "bell", "boole", "curie", "darwin", "dijkstra", "euler", "faraday", "feynman", "galileo", "hopper",
                           "hypatia", "jemison", "kepler", "knuth", "lamport", "lovelace", "mayer", "noether", "newton", "pasteur",
                           "ritchie", "shannon", "thompson", "torvalds", "turing", "wescoff", "wilson", "yalow", "zhukovsky"]

    func randomName() -> String {
        for _ in 0..<50 {
            guard let adjective = Self.adjectives.randomElement(), let surname = Self.surnames.randomElement() else { break }
            let n = "\(adjective)_\(surname)"
            if !containers.values.contains(where: { $0.name == n }) { return n }
        }
        return "container_" + IDs.random64().prefix(8)
    }

    func mapImageError(_ e: Error, _ name: String) -> Error {
        if case ImageError.notFound = e { return EngineError.notFound("No such image: \(name)") }
        if let ie = e as? ImageError { return EngineError.internalError(ie.description) }
        return e
    }

    public func createContainer(name rawName: String?, request: ContainerCreateRequest, platform: String? = nil,
                                relayed: Bool = false) async throws -> (id: String, warnings: [String]) {
        var cfg = request.config
        var hc = request.hostConfig
        guard !cfg.Image.isEmpty else { throw EngineError.badRequest("no image specified") }
        do { _ = try ImageReference.parse(cfg.Image) } catch { throw EngineError.badRequest("\(error)") }
        let requestedPlatform = try platform.map { try Self.parsePlatform($0) }
        var image: LocalImage
        // Resolve after any removal finished (a removed image is a 404); re-check since one may start while resolving.
        repeat {
            guard await waitForImageRemovals() else { throw EngineError.conflict("an image is being removed; try again once it finishes") }
            do { image = try await imageStore.resolve(cfg.Image, platform: requestedPlatform) } catch { throw mapImageError(error, cfg.Image) }
        } while imageRemovals > 0
        imageLastUsed[image.id] = Date()
        if let requestedPlatform { try Self.checkPlatform(image, requestedPlatform, cfg.Image) }

        let name = try validatedName(rawName)
        try Self.validateRestartPolicy(hc)
        _ = try LogRotationConfig.validate(hc.LogConfig)

        let id = IDs.random64()
        let ic = image.config.config
        try applyImageDefaults(&cfg, ic, id: id)
        let requestedImage = cfg.Image
        let imageVolumes = Array((ic?.volumes ?? [:]).keys)
        if cfg.Tty { cfg.AttachStdin = cfg.AttachStdin || cfg.OpenStdin }
        try Self.refuseUnsupported(hc)
        try checkCpusetRange(hc.CpusetCpus, hc.CpusetMems)
        if hc.ShmSize == 0 { hc.ShmSize = 67_108_864 }
        if hc.NetworkMode.isEmpty { hc.NetworkMode = "default" }
        if cfg.NetworkDisabled == true { hc.NetworkMode = "none" }

        // network
        let primary = try primaryNetworkName(hc.NetworkMode)
        var endpoints = cfg.NetworkDisabled == true ? [:] : try requestedEndpoints(request, primary: primary)

        try applyLinks(&hc, endpoints: &endpoints, primary: primary, name: name)

        if endpoints[primary]?.requestedMAC == nil {
            endpoints[primary]?.requestedMAC = try Self.requestedMAC(cfg.MacAddress)
        }

        // Testcontainers for Java starts its reaper privileged by default (for SELinux hosts). Ryuk only needs the Docker
        // socket, which a privileged container cannot have here, so it runs as an ordinary container.
        if hc.Privileged, Self.isTestcontainersReaper(requestedImage) { hc.Privileged = false }

        var rec = ContainerRecord(id: id, name: name, created: Date(), image: requestedImage, imageID: image.id,
                                  config: cfg, hostConfig: hc)
        rec.endpoints = endpoints
        rec.requestedProject = ModelProject(labels: request.config.Labels)
        rec.primaryNetwork = primary
        let resolved = try resolveMounts(hc: hc, cfg: cfg, imageVolumes: imageVolumes, workload: Self.usesWorkload(rec), relayed: relayed)
        rec.mounts = resolved.points; rec.guestMounts = resolved.guest
        try checkPlacement(rec, image: image, primary: primary)
        containers[id] = rec
        scheduleSave()
        emit("container", "create", id: id, attributes: containerAttributes(rec))
        return (id, Self.discardedOptionWarnings(hc) + ignoredVolumeOptionWarnings(rec))
    }

    static func parsePlatform(_ platform: String) throws -> Platform {
        let parts = platform.split(separator: "/", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count), parts.allSatisfy({
            $0.range(of: "^[a-zA-Z0-9][a-zA-Z0-9_.-]*$", options: .regularExpression) != nil
        }), let parsed = Platform.parse(platform) else { throw EngineError.badRequest("invalid platform: \(platform)") }
        return parsed
    }

    static func checkPlatform(_ image: LocalImage, _ requested: Platform, _ reference: String) throws {
        guard image.runs(on: requested) else { throw EngineError.notFound("No such image: \(reference) for platform \(requested)") }
    }

    /// The image `name` stands for, for `platform` when the caller asks for one.
    func localImage(_ name: String, platform: String?) async throws -> LocalImage {
        let wanted = try platform.map { try Self.parsePlatform($0) }
        let image: LocalImage
        do { image = try await imageStore.resolve(name, platform: wanted) } catch { throw mapImageError(error, name) }
        if let wanted { try Self.checkPlatform(image, wanted, name) }
        return image
    }

    private func validatedName(_ rawName: String?) throws -> String {
        var name = rawName ?? ""
        if name.hasPrefix("/") { name.removeFirst() }
        if name.isEmpty { name = randomName() }
        guard name.range(of: "^[a-zA-Z0-9][a-zA-Z0-9_.-]+$", options: .regularExpression) != nil else {
            throw EngineError.invalid("Invalid container name (\(name)), only [a-zA-Z0-9][a-zA-Z0-9_.-] are allowed")
        }
        if let other = containers.values.first(where: { $0.name == name }) {
            throw EngineError.conflict("Container \"\(other.id)\" holds the name \"/\(name)\"; that name is already in use. Choose a different name, or release this one by renaming or removing its container.")
        }
        return name
    }

    private static func validateRestartPolicy(_ hc: HostConfig) throws {
        let policy = hc.RestartPolicy.Name
        guard ["", "no", "always", "unless-stopped", "on-failure"].contains(policy) else {
            throw EngineError.invalid("invalid restart policy '\(policy)'")
        }
        if hc.RestartPolicy.MaximumRetryCount < 0 { throw EngineError.invalid("maximum retry count cannot be negative") }
        if hc.RestartPolicy.MaximumRetryCount > 0 && policy != "on-failure" {
            throw EngineError.invalid("maximum retry count cannot be used with restart policy '\(policy)'")
        }
        if hc.AutoRemove && !(policy.isEmpty || policy == "no") {
            throw EngineError.invalid("can't create 'AutoRemove' container with restart policy")
        }
    }

    /// The image config fills what the request left empty: command, environment, user, labels, ports, healthcheck.
    /// The mark of an agent's container never comes from an image: one committed from such a container, or a published
    /// one, would hand a person's container to the agent.
    static func labels(image: [String: String]?, request: [String: String]?) -> [String: String] {
        (image ?? [:]).filter { $0.key != agentContainerLabel }.merging(request ?? [:]) { $1 }
    }

    private func applyImageDefaults(_ cfg: inout ContainerConfig, _ ic: ImageConfig.RuntimeConfig?, id: String) throws {
        // Moby's merge: an empty list counts as unset (docker-java sends "Cmd": []), and [""] clears the image's entrypoint.
        var ep = cfg.Entrypoint, cmd = cfg.Cmd
        if ep?.isEmpty ?? true {
            if cmd?.isEmpty ?? true { cmd = ic?.cmd }
            if ep == nil { ep = ic?.entrypoint }
        }
        if ep == [""] { ep = [] }
        if (ep ?? []).isEmpty && (cmd ?? []).isEmpty { throw EngineError.badRequest("No command specified") }
        if cfg.Entrypoint != nil && cmd == nil { cmd = [] }
        cfg.Entrypoint = ep; cfg.Cmd = cmd
        cfg.Env = Self.mergeEnv(ic?.env ?? [], cfg.Env ?? [])
        cfg.Env = try injectingProxy(into: cfg.Env ?? [])
        if cfg.User.isEmpty { cfg.User = ic?.user ?? "" }
        if cfg.WorkingDir.isEmpty { cfg.WorkingDir = ic?.workingDir ?? "" }
        if cfg.Hostname.isEmpty { cfg.Hostname = String(id.prefix(12)) }
        cfg.Labels = Self.labels(image: ic?.labels, request: cfg.Labels)
        if cfg.StopSignal == nil { cfg.StopSignal = ic?.stopSignal }
        if let ports = ic?.exposedPorts {
            let valid: [String: EmptyStruct] = ports.keys.filter { PortSpec.parse($0) != nil }.reduce(into: [:]) { $0[$1] = EmptyStruct() }
            cfg.ExposedPorts = (cfg.ExposedPorts ?? [:]).merging(valid) { a, _ in a }
        }
        try Self.validateHealthcheck(cfg.Healthcheck)
        if cfg.Healthcheck == nil, let h = ic?.healthcheck {
            var hcfg = HealthConfig()
            hcfg.Test = h.test; hcfg.Interval = h.interval; hcfg.Timeout = h.timeout
            hcfg.StartPeriod = h.startPeriod; hcfg.StartInterval = h.startInterval; hcfg.Retries = h.retries
            cfg.Healthcheck = hcfg
        }
        try Self.validateHealthcheck(cfg.Healthcheck)
    }

    private func requestedEndpoints(_ request: ContainerCreateRequest, primary: String) throws -> [String: EndpointRecord] {
        var endpoints: [String: EndpointRecord] = [:], settings: [String: EndpointSettings] = [:]
        for (netRef, ep) in request.networking.EndpointsConfig ?? [:] {
            let nid = try networkID(netRef == "default" ? "bridge" : netRef)
            let n = try networkRecord(nid)
            settings[n.name] = ep
            guard n.driver == "bridge" else { continue }
            var e = EndpointRecord(networkID: n.id, endpointID: IDs.random64(), aliases: ep.Aliases ?? [])
            e.staticIP = try requestedIP(ep, on: n)
            e.staticIP6 = try requestedIP6(ep, on: n)
            e.requestedMAC = try Self.requestedMAC(ep.MacAddress)
            e.links = ep.Links ?? []
            e.gwPriority = ep.GwPriority == 0 ? nil : ep.GwPriority; e.driverOpts = ep.DriverOpts
            endpoints[n.name] = e
        }
        if let n = networks.values.first(where: { $0.name == primary }), n.driver == "bridge", endpoints[primary] == nil {
            endpoints[primary] = EndpointRecord(networkID: n.id, endpointID: IDs.random64())
        }
        try validateGateway(endpoints, primary: primary)
        let order = NetworkOptions.order(endpoints, primary: primary)
        for (name, ep) in settings { try NetworkOptions.validate(ep, network: name, interface: order.firstIndex(of: name).map { "eth\($0)" }) }
        return endpoints
    }

    nonisolated static func isTestcontainersReaper(_ image: String) -> Bool {
        var repo = String(image.split(separator: "@").first ?? Substring(image))
        if let colon = repo.lastIndex(of: ":"), !repo[colon...].contains("/") { repo = String(repo[..<colon]) }
        return repo == "testcontainers/ryuk" || repo.hasSuffix("/testcontainers/ryuk")
    }

    /// Privileged and unconfined containers run in their own VM; refuse mixes that cannot work across that boundary.
    private func checkPlacement(_ rec: ContainerRecord, image: LocalImage, primary: String) throws {
        let cfg = rec.config, hc = rec.hostConfig
        try refuseJoiningPolicy(rec)
        try checkPidOwner(rec)
        if Self.usesWorkload(rec) {
            guard image.architecture == "arm64" || image.architecture == "aarch64" else {
                throw EngineError.invalid("image \(cfg.Image) is \(image.architecture). Privileged and unconfined containers run in a separate VM that shares nothing with the Mac, so it has no Rosetta and runs arm64 images only")
            }
            try validateWorkloadBinds(rec)
            if rec.guestMounts.contains(where: { $0.kind == "docker" }) {
                throw EngineError.invalid("the Docker socket is not available in privileged or unconfined containers: they run in a separate VM that shares nothing with the Mac")
            }
            if rec.guestMounts.contains(where: { $0.kind == "agent" }) {
                throw EngineError.invalid("SSH agent forwarding is not available in privileged or unconfined containers: "
                    + "they run in a separate VM that shares nothing with the Mac")
            }
            if primary.hasPrefix("container:") {
                let target = try resolveContainerID(String(primary.dropFirst(10)))
                guard let t = containers[target], Self.usesWorkload(t) else {
                    throw EngineError.invalid("a privileged or unconfined container cannot share the network of an ordinary container: they run in different VMs")
                }
            }
        } else if primary.hasPrefix("container:"), let t = containers[try resolveContainerID(String(primary.dropFirst(10)))], Self.usesWorkload(t) {
            throw EngineError.invalid("an ordinary container cannot share the network of a privileged or unconfined container: they run in different VMs")
        }
        for vf in hc.VolumesFrom ?? [] {
            let source = try resolveContainerID(String(vf.split(separator: ":").first ?? ""))
            if let s = containers[source], Self.usesWorkload(s) != Self.usesWorkload(rec) {
                throw EngineError.invalid("--volumes-from \(s.name) is not available: privileged or unconfined containers and ordinary containers run in different VMs, and volumes are per VM")
            }
        }
    }
}
