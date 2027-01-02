import AppKit
import NoodleCore
import SwiftUI
import NoodleModels

/// Where models install. The CLI saves the choice and tells a running model server to rescan.
struct ModelSettings: View {
    let env: AppEnvironment
    @State private var folder = ""
    @State private var custom = false
    @State private var missing = false
    @State private var busy = false
    @State private var note: String?
    @State private var keepAlive = "5m"
    @State private var parallel = 0
    @State private var network: ModelNetworkAccess
    @State private var showPhone = false
    @State private var savedPrompts: Int64 = 0
    @State private var confirmingClear = false

    init(env: AppEnvironment) {
        self.env = env
        _network = State(initialValue: .shared(demo: env.demo))
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Folder") {
                    Text(folder).textSelection(.enabled).truncationMode(.middle).lineLimit(1)
                }
                if missing {
                    Label("This folder is not available. Connect its drive or choose another folder.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
                ButtonRow {
                    Button("Change…") { choose() }
                    Button("Use Default") { Task { await apply(["--reset"]) } }.disabled(!custom)
                }
                .disabled(env.demo || busy)
            } header: {
                Text("Model location")
            } footer: {
                Text("New downloads and imports go to this folder, which can be on an external drive. Models already installed stay in their old folder.")
            }
            Section {
                Picker("Keep a model loaded for", selection: $keepAlive) {
                    ForEach(ModelKeepAliveSetting.presets, id: \.duration) { Text($0.title).tag($0.duration) }
                }
                .accessibilityLabel("Keep a model loaded for")
                .onChange(of: keepAlive) { _, value in
                    // load() sets the picker too; only a real change is saved.
                    guard value != (ModelKeepAliveSetting.savedText(root: env.paths.root) ?? "5m") else { return }
                    Task { await run(["model", "keep-alive", value]) }
                }
                Text("An unused model unloads after this long. The next request loads it again.")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("Requests at once", selection: $parallel) {
                    Text("Default").tag(0)
                    ForEach(ModelParallelSetting.range, id: \.self) { Text("\($0)").tag($0) }
                }
                .accessibilityLabel("Requests at once")
                .onChange(of: parallel) { _, value in
                    guard value != (ModelParallelSetting.saved(root: env.paths.root) ?? 0) else { return }
                    Task { await run(["model", "parallel", value == 0 ? "--reset" : String(value)]) }
                }
                Text("How many requests a model answers together. Applies to llama.cpp and MLX models, the next time a model starts.")
                    .font(.caption).foregroundStyle(.secondary)
                ButtonRow {
                    Button("Unload Now") { Task { await run(["model", "stop"]) } }
                }
            } header: {
                Text("Memory")
            }
            .disabled(env.demo || busy)
            SplashSettingsLive(demo: env.demo)
            Section {
                LabeledContent("On disk") { Text(savedPrompts == 0 ? String(localized: "None") : Fmt.bytes(Int(clamping: savedPrompts))).monospacedDigit() }
                ButtonRow {
                    Button("Clear Saved Prompts…") { confirmingClear = true }.disabled(savedPrompts == 0)
                }
            } header: {
                Text("Saved prompts")
            } footer: {
                Text("""
                    Models keep what they have read on this Mac, so a long chat picks up quickly after a restart. This can include \
                    text from chats you deleted. Unload the model before you clear it.
                    """)
            }
            .disabled(env.demo || busy)
            Section {
                Toggle("Allow other devices to use my models", isOn: Binding(get: { network.on }, set: { value in
                    Task { await network.set(value) }
                }))
                .accessibilityLabel("Allow other devices to use my models")
                if network.on {
                    copyRow("Address", network.url?.absoluteString ?? String(localized: "Not on a network"))
                    if let ip = network.ipURL { copyRow("Or by IP address", ip.absoluteString) }
                    copyRow("Key", network.key, secret: true)
                    ButtonRow {
                        Button("Chat on Your Phone…") { showPhone = true }
                        Button("New Key") { Task { await network.newKey() } }
                    }
                }
                if let problem = network.problem { Text(problem).foregroundStyle(.secondary) }
            } header: {
                Text("Network")
            } footer: {
                Text(network.on ? """
                    Other devices on your network can chat with and use the models on this Mac with this key. Their prompts run on \
                    this Mac. Turn this off or make a new key to cut access. A new key restarts a running model.
                    """
                             : "Off: only this Mac can use your models.")
            }
            .disabled(env.demo || busy || network.busy)
            if let note { Text(note).foregroundStyle(.secondary) }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showPhone) { ModelPhoneSheet(load: { await ModelPhoneLink.current(tailscale: $0) }) }
        .confirmationDialog("Clear saved prompts?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Clear Saved Prompts", role: .destructive) {
                Task { await run(["model", "cache", "--clear"]); await measureSavedPrompts() }
            }
        } message: {
            Text("Models read long chats again the next time. Your chats stay in place.")
        }
        .onAppear(perform: load)
        .task { await measureSavedPrompts() }
    }

    private func copyRow(_ title: LocalizedStringKey, _ value: String, secret: Bool = false) -> some View {
        LabeledContent(title) {
            HStack {
                Text(secret ? String(repeating: "•", count: 12) : value).textSelection(.enabled).truncationMode(.middle).lineLimit(1)
                Button("Copy", systemImage: "doc.on.doc") {
                    copyToPasteboard(value, concealed: secret)
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless).hoverFill().help("Copy").disabled(value.isEmpty)
            }
        }
    }

    private func load() {
        Task { await network.load() }
        folder = ModelLocation.weights(root: env.paths.root).path
        custom = ModelLocation.custom(root: env.paths.root) != nil
        keepAlive = ModelKeepAliveSetting.savedText(root: env.paths.root) ?? "5m"
        parallel = ModelParallelSetting.saved(root: env.paths.root) ?? 0
        missing = ModelLocation.unavailable(root: env.paths.root) != nil
    }

    private func measureSavedPrompts() async {
        let folders = env.demo ? [] : ModelPromptCache.directories(in: env.paths.root.appendingPathComponent("models"))
        savedPrompts = await Task.detached { folders.reduce(Int64(0)) { $0 + StorageUsage.allocatedBytes(of: $1, linkedOnce: true) } }.value
    }

    private func choose() {
        guard let url = NSOpenPanel.folder(prompt: String(localized: "Use Folder"), creating: true) else { return }
        Task { await apply([url.path]) }
    }

    private func run(_ arguments: [String], timeout: TimeInterval = 60) async {
        busy = true
        defer { busy = false }
        let result = await CLI.run(arguments, timeout: timeout)
        note = result.code == 0 ? nil : result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func apply(_ arguments: [String]) async {
        busy = true
        defer { busy = false }
        let result = await CLI.run(["model", "location"] + arguments, timeout: 30)
        note = result.code == 0 ? nil : result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        load()
    }
}
