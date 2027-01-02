import SwiftUI

struct ImageRunForm: View {
    let env: AppEnvironment
    /// The tag or ID to run. By tag, the container shows `alpine:latest` and not a digest.
    let reference: String
    /// Set when the tag holds several versions.
    var platform: ImagePlatform?
    let close: () -> Void
    @State private var name = ""
    @State private var running = false
    @State private var error: String?
    @State private var task: Task<Void, Never>?
    @State private var ended: (container: ContainerSummary, outcome: ImageRunOutcome)?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Run Image").font(.headline)
            if let ended { result(ended.container, ended.outcome).transition(.swap) } else { form.transition(.swap) }
        }
        .motion(Motion.snappy, value: ended?.container.id)
        .motion(Motion.snappy, value: running)
        .motion(Motion.snappy, value: error)
        .onDisappear { task?.cancel() }
    }

    @ViewBuilder private func result(_ container: ContainerSummary, _ outcome: ImageRunOutcome) -> some View {
        Text(outcome.text(container.name)).fixedSize(horizontal: false, vertical: true)
        HStack {
            Spacer()
            Button("Done", action: close).buttonStyle(.neutralAction)
            Button("Show Logs") {
                env.nav.tab = .logs
                env.nav.open(container: container.id)
            }.buttonStyle(.primaryAction)
        }
    }

    @ViewBuilder private var form: some View {
        TextField("Container name (optional)", text: $name)
            .accessibilityLabel("Container name (optional)")
            .disabled(running).onSubmit { start() }
        Text("Runs the image’s default command with no published ports.")
            .font(.callout).foregroundStyle(.secondary)
        if running { ProgressView("Starting container…") }
        if let error { Text(error).foregroundStyle(Status.errorInk).textSelection(.enabled).frame(maxHeight: 120) }
        HStack {
            Spacer()
            Button("Cancel") { task?.cancel(); close() }.buttonStyle(.neutralAction)
            Button("Run") { start() }.buttonStyle(.primaryAction).disabled(running)
        }
    }

    nonisolated static func arguments(name: String, reference: String, platform: ImagePlatform?) -> [String] {
        ["run", "--detach"] + (name.isEmpty ? [] : ["--name", name]) + (platform.map { ["--platform", $0.name] } ?? []) + ["--", reference]
    }

    private func start() {
        guard !running else { return }
        running = true
        error = nil
        let containerName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let paths = env.paths
        task = Task {
            let docker = await blocking { SetupProbe.discovery(paths).docker() }
            guard !Task.isCancelled else { return }
            guard let docker else {
                error = String(localized: "Docker CLI unavailable. Run noodle tools install.")
                running = false
                return
            }
            let result = await CLI.stream(executable: docker, Self.arguments(name: containerName, reference: reference, platform: platform),
                environment: SetupProbe.dockerEnvironment(socket: paths.socket.path), timeout: 60) { _ in }
            guard !Task.isCancelled else { return }
            guard result.code == 0 else {
                running = false
                error = DockerFailure.run(result.output, code: result.code, name: containerName)
                return
            }
            ended = await outcome(of: result.output)
            guard !Task.isCancelled else { return }
            running = false
            if ended == nil { close() }
        }
    }

    /// Nil while it runs. A command that ends by itself does so within a moment, so one more look after a second.
    private func outcome(of output: String) async -> (ContainerSummary, ImageRunOutcome)? {
        let id = output.split(separator: "\n").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        for attempt in 0..<2 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(1)) }
            do { try await env.containers.refresh() } catch { env.containers.actionError = error.localizedDescription }
            if let container = env.containers.items.first(where: { $0.id == id }), let outcome = ImageRunOutcome(container) { return (container, outcome) }
        }
        return nil
    }
}
