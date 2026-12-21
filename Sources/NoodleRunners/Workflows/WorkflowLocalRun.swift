import Foundation
import NoodleCore

/// How `noodle workflows run` drives the pinned local runner (act): the arguments, and the mock values as the dotenv
/// files it reads. Values only ever go into files in a private folder, never into arguments or output.
public enum WorkflowLocalRun {
    /// Ubuntu image with the usual hosted-runner tools, built for arm64 as well.
    /// shortcut: pinned by tag, not digest; pin the digest once a run on Noodle is verified with it.
    public static let image = "ghcr.io/catthehacker/ubuntu:act-24.04"
    /// runs-on labels that map to the image. A job naming none of them (macos-*, noodle-macos, windows-*) is skipped.
    static let labels = ["ubuntu-latest", "ubuntu-24.04", "ubuntu-22.04", "ubuntu-latest-arm", "ubuntu-24.04-arm", "ubuntu-22.04-arm",
                         "noodle", "linux"]

    /// What a local run cannot show, printed before every run.
    public static let limits = [
        "Run only workflows you trust. The job runs code on this Mac's engine with open network access,",
        "  including to services listening on this Mac.",
        "A local run is not a full run. It cannot reproduce:",
        "  macOS and Windows jobs (skipped), GitHub's OIDC tokens and cloud logins, GitHub's artifact store,",
        "  most cache restores, real secrets and permissions, and calls to outside services unless a mock stands in.",
    ]

    /// Files the runner reads, all inside `folder` (created 0700 by the caller).
    public struct Files: Equatable, Sendable {
        public var workflow, secrets, vars, inputs, env: String
        public init(folder: String) {
            workflow = folder + "/workflow.yml"; secrets = folder + "/secrets"; vars = folder + "/vars"
            inputs = folder + "/inputs"; env = folder + "/env"
        }
    }

    /// `event`: the event name; `payload`: an event JSON file, if any.
    /// `repo`: the checkout. The runner copies it into the job (no `--bind`), so the job cannot change the real
    /// checkout, its `.git` or its ignored files.
    public static func arguments(files: Files, repo: String, event: String, payload: String?, job: String?) -> [String] {
        var args = [event, "--directory", repo, "--workflows", files.workflow, "--container-architecture", "linux/arm64",
                    // No engine socket in the job, and workflow-set container options and host paths are refused.
                    "--container-daemon-socket", "-", "--container-options-policy", "restrict", "--use-gitignore",
                    "--secret-file", files.secrets, "--var-file", files.vars, "--input-file", files.inputs,
                    // An empty file, so a real .env in the repo never reaches the job.
                    "--env-file", files.env]
        for label in labels { args += ["--platform", "\(label)=\(image)"] }
        if let payload { args += ["--eventpath", payload] }
        if let job { args += ["--job", job] }
        return args
    }

    /// `NAME="value"` lines with quotes, backslashes and newlines escaped, as dotenv reads them.
    public static func dotenv(_ values: [String: String]) -> String {
        values.sorted { $0.key < $1.key }.map { key, value in
            let escaped = value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\n", with: "\\n")
            return "\(key)=\"\(escaped)\"\n"
        }.joined()
    }

    /// Jobs the runner skips because none of their runs-on labels maps to the Linux image, so the plan says so up front.
    public static func unsupportedJobs(yaml: String) -> [String] {
        guard let jobs = (try? KubeYAML.parse(yaml))?.first?["jobs"] as? [String: Any] else { return [] }
        return jobs.keys.sorted().filter { id in
            guard let job = jobs[id] as? [String: Any], job["uses"] == nil else { return false }
            let names = WorkflowCheck.labels(job["runs-on"])
            return !names.contains { $0.contains("${{") } && !names.contains { labels.contains($0) }
        }
    }
}
