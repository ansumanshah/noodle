import NoodleCore
import NoodleModels
import SwiftUI

/// Settings > Models > Splash. Only on Macs that can run it.
struct SplashSettings: View {
    let status: ModelSplashStatus
    var downloading: String?
    var progress: LocalModelPullProgress?
    var problem: String?
    let setEnabled: (Bool) -> Void
    let download: (String) -> Void
    let remove: (String) -> Void
    let cancel: () -> Void

    var body: some View {
        Section {
            Toggle("Use Splash for models that support it", isOn: Binding(get: { status.enabled }, set: { setEnabled($0) }))
                .accessibilityLabel("Use Splash for models that support it")
                .disabled(downloading != nil)
            if status.enabled {
                if status.models.isEmpty {
                    Text("None of your models run on Splash. It runs the MLX versions of Qwen 4 35B, Qwen3.8 27B, Qwen3.6 35B and Muse Glimmer 1.5 30B.")
                        .foregroundStyle(.secondary)
                }
                ForEach(status.models) { row($0) }
            }
            if let problem { Text(problem).foregroundStyle(.secondary) }
        } header: {
            Text("Splash")
        } footer: {
            Text("""
                Reads long prompts faster on some big models. Apps that ask those models for JSON, forced tool calls or embeddings \
                get an error while this is on. Applies the next time a model starts.
                """)
        }
    }

    @ViewBuilder private func row(_ model: ModelSplashStatus.Model) -> some View {
        if downloading == model.id {
            VStack(alignment: .leading, spacing: Space.s) {
                ModelDownloadProgressView(progress: progress)
                Button("Cancel", action: cancel)
            }
        } else {
            LabeledContent {
                if model.ready {
                    Button("Remove \(Int64(clamping: model.bytes).formatted(.byteCount(style: .file)))") { remove(model.id) }.disabled(downloading != nil)
                } else {
                    Button("Download \(Int64(clamping: model.bytes).formatted(.byteCount(style: .file)))") { download(model.id) }.disabled(downloading != nil)
                }
            } label: {
                Text(model.name)
                if model.ready {
                    Text("Ready")
                } else if model.metaPolicy {
                    Text("Needs a companion model. License: \(model.license), with Meta’s usage policy")
                } else {
                    Text("Needs a companion model. License: \(model.license)")
                }
            }
        }
    }
}

/// Reads and changes the setting through the CLI, like the rest of Settings.
struct SplashSettingsLive: View {
    let demo: Bool
    @State private var status: ModelSplashStatus?
    @State private var problem: String?
    @State private var downloading: String?
    @State private var progress: LocalModelPullProgress?
    @State private var task: Task<Void, Never>?

    var body: some View {
        Group {
            if let status, status.supported {
                SplashSettings(status: status, downloading: downloading, progress: progress, problem: problem,
                               setEnabled: { on in Task { await run([on ? "on" : "off"]) } },
                               download: { id in task = Task { await download(id) } },
                               remove: { id in Task { await run(["rm", id]) } }, cancel: { task?.cancel() })
            }
        }
        .task { await load() }
    }

    private func load() async {
        guard !demo, ModelSplash.Mac.current.runsSplash else { return }
        let result = await CLI.run(["model", "splash", "--json"], timeout: 30)
        if let next = try? JSONDecoder().decode(ModelSplashStatus.self, from: Data(result.output.utf8)) { status = next }
    }

    private func run(_ arguments: [String]) async {
        let result = await CLI.run(["model", "splash"] + arguments, timeout: 30)
        problem = result.code == 0 ? nil : result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        await load()
    }

    private func download(_ id: String) async {
        downloading = id
        problem = nil
        do {
            let result = try await ModelsPageStore.streamDownload(["model", "splash", "get", id, "--progress-json"], timeout: 4 * 3600) { progress = $0 }
            if result.code != 0, !Task.isCancelled { problem = result.output.trimmingCharacters(in: .whitespacesAndNewlines) }
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        downloading = nil
        progress = nil
        task = nil
        await Task { await load() }.value
    }
}
