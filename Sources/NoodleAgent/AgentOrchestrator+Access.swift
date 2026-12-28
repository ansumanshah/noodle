import Foundation
import NoodleCore

// What a run may reach: the key, the pinned addresses, and proof that the engine enforces them.
extension AgentOrchestrator {
    /// What the proxy needs to call the model: the key, the addresses it may dial, and the config with the right upstream.
    func modelAccess(_ emit: (AgentEvent) -> Void) throws -> (AgentAPIKey, [String: [String]], AgentRunConfig) {
        guard config.local else {
            guard let keySource else { throw AgentError.key("no API key") }
            let key = try keySource.fetch()
            guard !key.isForeign(to: config.agent) else { throw AgentError.key("\(keySource) holds a key from another company, and \(config.model) needs one from \(config.agent.company)") }
            return (key, try resolvePins(), config)
        }
        emit(.status("loading \(config.model)"))
        let model = try AgentLocalModel.connect(config.model, noodle: noodle, image: config.image, docker: docker) { lock.withLock { stopReason != nil } }
        var config = config
        (config.upstream, config.contextTokens) = (model.upstream, model.contextTokens)
        return (model.secret, try resolvePins([AgentLocalModel.host: [model.address]]), config)
    }

    /// Pins every host the proxy may dial. The model upstream must resolve; an allowed host that does not is left out
    /// (the proxy refuses it). The guest policy holds at most 32 addresses.
    private func resolvePins(_ known: [String: [String]] = [:]) throws -> [String: [String]] {
        var pins = known
        let upstream = URL(string: config.upstream)?.host
        // Anthropic's address is not among those of a local run: its proxy cannot reach it.
        for host in AgentPins.hosts(for: config) where !(config.local && host == upstream) {
            let ips = resolveHost(host)
            if ips.isEmpty, host == upstream { throw AgentError.docker("cannot resolve \(host)") }
            if !ips.isEmpty { pins[host] = ips }
        }
        guard pins.values.reduce(0, { $0 + $1.count }) <= GuestEgressRule.maxRules else {
            throw AgentError.invalid("too many allowed hosts: the sandbox pins at most \(GuestEgressRule.maxRules) addresses. "
                + "`noodle agent allow --project <folder>` lists the ones kept for this project, and --remove drops one")
        }
        return pins
    }

    /// The proxy's IPv4 address on the internal network: the agent's only egress rule targets it. Also proves the
    /// guest enforces `dev.getnoodle.egress`: an older engine would ignore the label and leave the proxy unfiltered.
    func proxyAddress(_ plan: AgentSandboxPlan) throws -> String {
        let r = docker.run(plan.inspectProxyIP)
        let parts = r.out.split(separator: " ").map(String.init)
        guard r.code == 0, parts.count == 2, let rules = GuestEgressRule.parse(label: parts.joined(separator: ",")),
              rules.count == 2, rules.allSatisfy({ $0.port == 0 && $0.prefix == 32 }) else {
            throw AgentError.docker("cannot read the proxy's address: \(r.out)")
        }
        let probe = docker.run(plan.probeEgress(gateway: parts[1])).out
        guard probe == "EPERM" || probe == "timeout" else {
            throw AgentError.docker("this engine does not enforce the sandbox's egress policy (probe: \(probe)); update Noodle")
        }
        return parts[0]
    }
}
