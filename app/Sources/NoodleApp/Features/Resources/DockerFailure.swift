import Foundation

/// What the docker command or the engine said, in the words a person needs.
enum DockerFailure {
    /// The reason alone: without "docker: Error response from daemon:", progress lines and the pointer to `--help`.
    static func reason(_ output: String) -> String? {
        let lines = output.split(separator: "\n").filter { !$0.hasPrefix("Run 'docker ") }
        let marker = "Error response from daemon: "
        guard let at = lines.firstIndex(where: { $0.contains(marker) }), let start = lines[at].range(of: marker) else {
            let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : String(text.suffix(4096))
        }
        return ([lines[at][start.upperBound...]] + lines[(at + 1)...]).joined(separator: "\n")
    }

    static func run(_ output: String, code: Int32, name: String) -> String {
        guard let reason = reason(output) else { return String(localized: "Could not run the image (\(Int(code))).") }
        if !name.isEmpty, reason.contains("name is already in use") {
            return String(localized: "Another container is already called \(name). Choose a different name.")
        }
        if reason.hasPrefix("Invalid container name") {
            return String(localized: "A container name starts with a letter or digit. After that it can also have dots, dashes and underscores, but no spaces.")
        }
        return reason
    }

    static func pull(_ output: String, code: Int32, image: String) -> String {
        guard let reason = reason(output) else { return String(localized: "Could not pull the image (\(Int(code))).") }
        // Registries answer the same for a name that does not exist and one that needs a sign-in.
        if reason.contains("pull access denied") {
            return String(localized: "There is no public image called \(image). Check the name. If it is private, sign in with docker login first.")
        }
        return reason
    }

    /// The containers that keep an image from being deleted, by name.
    static func inUse(_ image: String, by containers: [String]) -> String {
        let names = containers.count > 4 ? containers.prefix(3) + [String(localized: "\(containers.count - 3) more")] : containers[...]
        return containers.count == 1
            ? String(localized: "\(image) is in use by \(containers[0]). Delete that container first.")
            : String(localized: "\(image) is in use by \(names.formatted(.list(type: .and))). Delete those containers first.")
    }
}

/// How a container that Run Image started ended up, when it is not running any more.
enum ImageRunOutcome: Equatable {
    case finished, failed(Int)

    init?(_ container: ContainerSummary) {
        guard !container.isRunning, container.status.hasPrefix("Exited (") else { return nil }
        let code = Int(container.status.dropFirst(8).prefix { $0 != ")" }) ?? 1
        self = code == 0 ? .finished : .failed(code)
    }

    func text(_ name: String) -> String {
        switch self {
        case .finished: String(localized: "\(name) has already finished. The image’s default command ends by itself.")
        case .failed(let code): String(localized: "\(name) stopped with exit code \(code). Its log may say why.")
        }
    }
}
