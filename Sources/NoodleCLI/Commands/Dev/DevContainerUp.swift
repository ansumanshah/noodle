import Foundation
import NoodleCore

/// `noodle dev up`: the official devcontainers CLI (MIT) does the work against Noodle's engine.
enum DevContainerUp {
    struct Result: Decodable {
        let outcome: String
        let containerId: String?
        let remoteWorkspaceFolder: String?
    }

    static func run(folder: String) throws -> Int32 {
        let workspace = URL(fileURLWithPath: folder).standardizedFileURL.path
        guard let tool = which("devcontainer").map({ [$0] }) ?? which("bunx").map({ [$0, "@devcontainers/cli@0.92.0"] }) else {
            throw CLIError("The devcontainers CLI is not installed. Run `brew install devcontainer`, then try again.", exitCode: 127)
        }
        guard let docker = which("docker") else { throw CLIError("docker CLI not found. Run `noodle tools install`.", exitCode: 127) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool[0])
        process.arguments = Array(tool.dropFirst()) + ["up", "--docker-path", docker, "--workspace-folder", workspace]
        process.environment = engineDockerEnvironment
        let pipe = Pipe()
        process.standardOutput = pipe   // the result JSON; progress goes to stderr, which is inherited
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
        let result = lines.last.flatMap { try? JSONDecoder().decode(Result.self, from: Data($0.utf8)) }
        guard process.terminationStatus == 0, result?.outcome == "success", let id = result?.containerId else {
            if !data.isEmpty { err(String(decoding: data, as: UTF8.self)) }
            return process.terminationStatus == 0 ? 1 : process.terminationStatus
        }
        let inspected = runWithTimeout(docker, ["-H", "unix://" + socketPath, "inspect", "-f", "{{.Name}}", id], environment: engineDockerEnvironment, timeout: 30)
        let name = inspected.code == 0 ? String(inspected.out.drop { $0 == "/" }) : String(id.prefix(12))
        out(instructions(name: name, folder: result?.remoteWorkspaceFolder ?? "/workspaces", socket: socketPath))
        return 0
    }

    static func instructions(name: String, folder: String, socket: String) -> String {
        """
        Dev container \(name) is running. Workspace: \(folder)

        VS Code: run "Dev Containers: Attach to Running Container..." and pick \(name).
        Zed:     open the folder, then "Project: Open Remote" and open it in a dev container.
        Both use the current docker context. If it is not noodle (`noodle setup`), quit the editor and start it with:
          DOCKER_HOST=unix://\(socket) code .   (or zed .)
        """
    }
}
