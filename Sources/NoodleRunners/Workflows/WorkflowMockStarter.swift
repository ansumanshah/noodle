import Foundation
import NoodleCore

/// The starter mock file `noodle workflows mock init` writes: every name the workflow reads with an obvious fake value,
/// and the steps that cannot run on this Mac already marked as skipped, so the first run works without editing.
public enum WorkflowMockStarter {
    /// Actions that publish, deploy, log in to a cloud, or talk to GitHub's artifact store, with why they are skipped.
    static let outsideActions: [(prefix: String, why: String)] = [
        ("aws-actions/configure-aws-credentials", "cloud login"), ("google-github-actions/auth", "cloud login"),
        ("azure/login", "cloud login"), ("docker/login-action", "registry login"),
        ("actions/upload-artifact", "uploads to GitHub"), ("actions/download-artifact", "downloads from GitHub"),
        ("actions/deploy-pages", "deploys"), ("actions/upload-pages-artifact", "uploads to GitHub"),
        ("peaceiris/actions-gh-pages", "deploys"), ("jamesives/github-pages-deploy-action", "deploys"),
        ("softprops/action-gh-release", "publishes a release"), ("pypa/gh-action-pypi-publish", "publishes"),
        ("cloudflare/wrangler-action", "deploys"), ("amondnet/vercel-action", "deploys"),
        ("codecov/codecov-action", "uploads coverage"), ("slackapi/slack-github-action", "sends a notification"),
        ("actions/attest-build-provenance", "signs with GitHub's OIDC token"), ("github/codeql-action/upload-sarif", "uploads to GitHub"),
    ]
    /// Commands in `run:` that reach outside services.
    static let outsideCommands: [(text: String, why: String)] = [
        ("npm publish", "publishes"), ("cargo publish", "publishes"), ("twine upload", "publishes"), ("gh release", "publishes a release"),
        ("git push", "pushes"), ("docker push", "pushes an image"), ("fly deploy", "deploys"), ("vercel deploy", "deploys"),
        ("wrangler deploy", "deploys"), ("terraform apply", "changes cloud resources"), ("kubectl apply", "changes a cluster"),
    ]

    /// Why a step cannot run here, or nil when it can.
    public static func outsideReason(_ step: WorkflowStep) -> String? {
        if let uses = step.uses?.lowercased(), let hit = outsideActions.first(where: { uses.hasPrefix($0.prefix) }) { return hit.why }
        if let run = step.run?.lowercased(), let hit = outsideCommands.first(where: { run.contains($0.text) }) { return hit.why }
        return nil
    }

    /// Fake values read as fake at a glance, so one is never mistaken for a real secret.
    static func fake(_ name: String) -> String { "fake-" + name.lowercased().replacingOccurrences(of: "_", with: "-") }

    /// The events the workflow runs on, the first one used for the run.
    public static func events(yaml: String) -> [String] {
        guard let on = (try? KubeYAML.parse(yaml))?.first?["on"] else { return ["push"] }
        if let one = on as? String { return [one] }
        if let list = on as? [Any] { return list.compactMap { $0 as? String } }
        if let map = on as? [String: Any] { return map.keys.sorted { ($0 == "push" ? 0 : 1, $0) < ($1 == "push" ? 0 : 1, $1) } }
        return ["push"]
    }

    public static func file(yaml: String, workflow: String) -> String {
        let names = WorkflowNames.find(yaml: yaml)
        let event = events(yaml: yaml).first ?? "push"
        var out = [
            "# Stand-ins for running \(workflow) on this Mac with `noodle workflows run`.",
            "# Every value here is fake on purpose. Never put a real secret in this file.",
            "event: \(KubeYAML.quote(".noodle/events/\(event).json"))",
        ]
        func section(_ key: String, _ list: [String]) {
            out.append(list.isEmpty ? "\(key): {}" : "\(key):")
            out += list.map { "  \($0): \(KubeYAML.quote(fake($0)))" }
        }
        section("secrets", names.secrets)
        section("vars", names.vars)
        section("inputs", names.inputs)
        out += [
            "# Per step, by id, name or action: skip: true, run: a script instead, outputs: NAME: value, exit: a status.",
        ]
        var steps: [String] = []
        var seen = Set<String>()
        for step in WorkflowSteps.steps(yaml: yaml) {
            guard let why = outsideReason(step), let match = step.id ?? step.name ?? step.uses, seen.insert(match).inserted else { continue }
            steps += ["  - match: \(KubeYAML.quote(match))", "    skip: true", "    why: \(KubeYAML.quote(why))  # cannot run on this Mac"]
        }
        out.append(steps.isEmpty ? "steps: []" : "steps:")
        out += steps
        let text = WorkflowLines(yaml)
        let services = Set(text.jobs.flatMap { job in text.child(job.line, "services").map { text.children($0).map(\.key) } ?? [] }).sorted()
        out.append("# Service containers run on Noodle as written. To use another image, write NAME: \"image:tag\" between the braces.")
        out.append("services: {}")
        out += services.map { "# \($0): \"image:tag\"" }
        return out.joined(separator: "\n") + "\n"
    }

    /// A sample event payload, enough for the usual `github.event` reads.
    public static func payload(event: String, inputs: [String]) -> String {
        let repo: [String: Any] = ["full_name": "example/repo", "name": "repo", "default_branch": "main", "private": true]
        var body: [String: Any] = ["repository": repo, "sender": ["login": "local-user"]]
        switch event {
        case "pull_request", "pull_request_target":
            body["action"] = "opened"; body["number"] = 1
            body["pull_request"] = ["number": 1, "title": "Local test", "head": ["ref": "feature", "sha": String(repeating: "0", count: 40)],
                                    "base": ["ref": "main"], "draft": false]
        case "push":
            body["ref"] = "refs/heads/main"; body["before"] = String(repeating: "0", count: 40); body["after"] = String(repeating: "1", count: 40)
        case "workflow_dispatch":
            body["inputs"] = Dictionary(uniqueKeysWithValues: inputs.map { ($0, fake($0)) })
        case "release": body["action"] = "published"; body["release"] = ["tag_name": "v0.0.0-local", "name": "Local release"]
        default: break
        }
        let data = (try? JSONSerialization.data(withJSONObject: body, options: [.prettyPrinted, .sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self) + "\n"
    }
}
