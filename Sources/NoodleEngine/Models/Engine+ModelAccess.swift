import Foundation
import NoodleCore

// MARK: - Which projects may use the models (ADR 0043)

extension Engine {
    private var modelRulesFile: URL { paths.root.appendingPathComponent("models/docker-projects.json") }
    private struct Rule: Codable { var name: String; var folder: String; var allowed: Bool }

    public func setModelRunnerOpener(_ open: (@Sendable () async -> Void)?) { modelRunnerOpener = open }
    public func setModelRunnerKey(_ key: String?) { modelRunnerKey = key }

    /// A file that cannot be read may hold a "no", so nobody gets in until it is fixed.
    private func modelRules() throws -> [ModelProject: Bool] {
        if let modelProjectRules { return modelProjectRules }
        var rules: [ModelProject: Bool] = [:]
        if FileManager.default.fileExists(atPath: modelRulesFile.path) {
            do {
                for rule in try JSONDecoder().decode([Rule].self, from: Data(contentsOf: modelRulesFile)) {
                    rules[.init(name: rule.name, folder: rule.folder)] = rule.allowed
                }
            } catch {
                throw DockerModelRunnerError(500, "Noodle could not read which projects may use the models. Fix or remove \(modelRulesFile.path)")
            }
        }
        modelProjectRules = rules
        return rules
    }

    public func setModelAccess(_ project: ModelProject, allowed: Bool) throws {
        var rules = try modelRules()
        rules[project] = allowed
        let saved = rules.map { Rule(name: $0.key.name, folder: $0.key.folder, allowed: $0.value) }.sorted { ($0.name, $0.folder) < ($1.name, $1.folder) }
        try PrivateFile.write(JSONEncoder().encode(saved), to: modelRulesFile)
        modelProjectRules = rules
        modelProjectsAsking.removeAll { $0 == project }
    }

    /// Compose put the keyed address into one of the project's containers. Only `models:` does that, and the key is random.
    private func askedForModels(_ project: ModelProject) -> Bool {
        containers.values.contains { $0.requestedProject == project && holdsModelKey($0) }
    }

    private func holdsModelKey(_ c: ContainerRecord) -> Bool {
        guard let modelRunnerKey else { return false }
        return (c.config.Env ?? []).contains { $0.contains("/model-runner/" + modelRunnerKey) }
    }

    /// Everybody behind an address: the container that has it and those that joined its network.
    private func callers(at address: String) -> [ContainerRecord] {
        var found = containers.values.filter { c in
            (c.isRunningLike || starting.contains(c.id)) && !Self.usesWorkload(c) && c.endpoints.values.contains { $0.ip == address }
        }
        var next = 0
        // A container may join one that itself joined another.
        while next < found.count {
            for sibling in namespaceSiblings(of: found[next].id) where !found.contains(where: { $0.id == sibling.id }) { found.append(sibling) }
            next += 1
        }
        return found
    }

    /// A caller without a name of its own: it uses the VM's network, or that of a container which is gone.
    private func hasNoAddress(_ c: ContainerRecord) -> Bool {
        guard c.isRunningLike else { return false }
        if c.primaryNetwork == "host" { return true }
        guard let owner = c.joinedNetwork else { return false }
        return containers[owner]?.isRunningLike != true || containers[owner].map(hasNoAddress) == true
    }

    /// Nobody can be named, so a refused project that could be the one asking keeps all of them out.
    private func refuseUnnamed(_ rules: [ModelProject: Bool], possible: (ContainerRecord) -> Bool) throws {
        guard let refused = containers.values.filter(possible).compactMap(anyProject).first(where: { rules[$0] == false }) else { return }
        throw DockerModelRunnerError(403, "Noodle cannot tell who is asking, and the project \(refused.name) may not use the models on this Mac. "
            + "Allow it in Noodle under Models > Connections, or stop its containers.")
    }

    /// Throws the plain answer for a caller that may not use the models. Asked for every request, so a change counts at once.
    public func checkModelAccess(_ caller: ModelCaller) throws {
        let rules = try modelRules()
        guard let address = caller.address else {
            // Meant for privileged containers. An ordinary one that has the key can find this way too, past the relay.
            return try refuseUnnamed(rules) { $0.isRunningLike && (Self.usesWorkload($0) || !settings.hostLoopback || holdsModelKey($0)) }
        }
        let callers = callers(at: address)
        if caller.hasKey {
            if callers.isEmpty { try refuseUnnamed(rules, possible: hasNoAddress) }
            for project in callers.compactMap(anyProject) where rules[project] == false { throw refusal(project) }
            return
        }
        guard !callers.isEmpty else {
            throw DockerModelRunnerError(403, "Noodle cannot tell who is asking. Build steps and containers on the host network need the address with a key: "
                + "copy it in Noodle from Models > Connections.")
        }
        for container in callers {
            if container.requestedProject == nil, let project = anyProject(container) {
                throw DockerModelRunnerError(403, "Noodle cannot tell whether the container \(container.name) belongs to the project \(project.name). "
                    + "Create it again with docker compose up --force-recreate.")
            }
            guard let project = container.requestedProject else {
                throw DockerModelRunnerError(403, "The container \(container.name) is not part of a Compose project, so it needs the address with a key: "
                    + "copy it in Noodle from Models > Connections.")
            }
            switch rules[project] {
            case true?: continue
            case false?: throw refusal(project)
            case nil:
                if askedForModels(project) { continue }
                modelProjectsAsking.removeAll { $0 == project }
                modelProjectsAsking = (modelProjectsAsking + [project]).suffix(50)
                throw DockerModelRunnerError(403, "The project \(project.name) may not use the models on this Mac yet. Allow it in Noodle under Models > Connections, "
                    + "or ask for a model with models: in its Compose file.")
            }
        }
    }

    /// Also believes the image's labels, which is only good enough to refuse someone.
    private func anyProject(_ c: ContainerRecord) -> ModelProject? { c.requestedProject ?? ModelProject(labels: c.config.Labels) }

    private func refusal(_ project: ModelProject) -> DockerModelRunnerError {
        DockerModelRunnerError(403, "The project \(project.name) may not use the models on this Mac any more. Allow it in Noodle under Models > Connections.")
    }

    /// Projects without containers are left out unless they are allowed. A "no" stays stored and shows up again with them.
    public func modelProjects() throws -> [ModelProjectAccess] {
        let rules = try modelRules()
        let present = Set(containers.values.compactMap(anyProject))
        let asked = Set(containers.values.filter(holdsModelKey).compactMap(\.requestedProject))
        return Set(rules.keys).union(asked).union(modelProjectsAsking).filter { rules[$0] == true || present.contains($0) }.map { project in
            let state: ModelProjectAccess.State = switch rules[project] {
            case true?: .allowed
            case false?: .refused
            case nil: asked.contains(project) ? .asked : .waiting
            }
            return ModelProjectAccess(name: project.name, folder: project.folder, state: state)
        }.sorted { ($0.name, $0.folder) < ($1.name, $1.folder) }
    }
}
