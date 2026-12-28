import Foundation
import Observation
import AppKit
import NoodleCore

@MainActor @Observable
final class RunModel {
    struct Run: Identifiable, Hashable {
        let id = UUID()
        var command: String
        var output = ""
        var exitCode: Int?
        var running = true
        var failed: String?
    }
    var command = ""
    private(set) var runs: [Run] = []
    /// The container the last command found without a shell.
    private(set) var withoutShell: String?

    init(withoutShell: String? = nil) { self.withoutShell = withoutShell }

    func submit(id: String, service: any DockerService) async {
        let text = command.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        command = ""
        let run = Run(command: text)
        Motion.animate { runs.insert(run, at: 0); if runs.count > 20 { runs.removeLast(runs.count - 20) } }
        do {
            let r = try await service.exec(id, argv: ["sh", "-c", text], timeout: 60)
            finish(run.id, container: id, r)
        } catch {
            update(run.id) { $0.failed = error.localizedDescription; $0.running = false }
        }
    }

    func finish(_ run: UUID, container: String, _ result: ContainerExecResult) {
        let missing = DebugShell.isMissing(output: result.output, exitCode: result.exitCode)
        Motion.animate { withoutShell = missing ? container : nil }
        update(run) {
            $0.running = false
            if missing { $0.failed = String(localized: "This container has no shell, so the command did not run."); return }
            $0.output = result.output; $0.exitCode = result.exitCode
        }
    }

    private func update(_ id: UUID, _ f: (inout Run) -> Void) {
        guard let i = runs.firstIndex(where: { $0.id == id }) else { return }
        Motion.animate { f(&runs[i]) }
    }
}
