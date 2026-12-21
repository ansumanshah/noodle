import Foundation
import NoodleCore

/// Reasons a workflow must not run locally at all: it asks for access to this Mac, or the plan cannot see all its steps.
extension WorkflowMockPlan {
    /// Container options that reach past the job's own container. Noodle shares Mac folders into its VM, so a volume
    /// or a privileged container can read or change files on this Mac.
    static let hostOptions = ["-v", "--volume", "--mount", "--privileged", "--cap-add", "--pid", "--network host", "--net host",
                              "--network=host", "--net=host", "--device", "--security-opt", "--userns", "--ipc"]

    static func refusals(yaml: String, steps: [WorkflowStep]) -> [String] {
        guard let jobs = (try? KubeYAML.parse(yaml))?.first?["jobs"] as? [String: Any] else {
            return ["cannot read the workflow's jobs"]
        }
        let mapped = Set(WorkflowLines(yaml).jobs.map(\.key))
        var out: [String] = []
        for id in jobs.keys.sorted() {
            guard let job = jobs[id] as? [String: Any] else { continue }
            if !mapped.contains(id) { out.append("cannot map job \(id) in the file, so its steps could run unmocked"); continue }
            // Every step the parser sees must be one the plan can mock, or a step meant to be stood in for runs for real.
            if let parsed = job["steps"] as? [Any], parsed.count != steps.filter({ $0.job == id }).count {
                out.append("cannot map the steps of job \(id). Put each step's first key on its `-` line.")
            }
            var containers: [(String, Any)] = []
            if let container = job["container"] { containers.append(("its container", container)) }
            if let services = job["services"] as? [String: Any] {
                containers += services.keys.sorted().map { ("service \($0)", services[$0] ?? "") }
            }
            for (what, value) in containers {
                guard let map = value as? [String: Any] else { continue }
                if map["volumes"] != nil { out.append("job \(id) mounts volumes into \(what), which could reach files on this Mac") }
                let options = (map["options"] as? String ?? "").lowercased()
                if let hit = hostOptions.first(where: { option(options, has: $0) }) {
                    out.append("job \(id) gives \(what) \(hit), which could reach this Mac")
                }
            }
        }
        return out
    }

    /// Whole-word match, so `--volume` is found but `--volumes-from-cache` or a `-v` inside a value is not.
    static func option(_ options: String, has flag: String) -> Bool {
        let words = options.split(whereSeparator: \.isWhitespace).map(String.init)
        if flag.contains(" ") { return (" " + words.joined(separator: " ") + " ").contains(" " + flag + " ") }
        return words.contains { $0 == flag || $0.hasPrefix(flag + "=") || (flag == "-v" && $0.hasPrefix("-v") && $0.count > 2 && !$0.hasPrefix("--")) }
    }
}
