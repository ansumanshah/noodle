import SwiftUI
import AppKit
import NoodleCore

struct SettingsView: View {
    let env: AppEnvironment
    /// Tab tags. A page that sends people to Settings sets `selectionKey` first, so the window opens on the tab it means.
    static let selectionKey = "settingsTab"
    static let dockerTab = "docker"
    @AppStorage(SettingsView.selectionKey) private var tab = "resources"
    var body: some View {
        TabView(selection: $tab) {
            ResourcesSettings(env: env).tabItem { Label("Resources", systemImage: "cpu") }.tag("resources")
            SharingSettings(env: env).tabItem { Label("File Sharing", systemImage: "folder") }.tag("sharing")
            DockerSettings(env: env).tabItem { Label("Docker", systemImage: "shippingbox") }.tag("docker")
            SettingsNetworkSections(env: env).tabItem { Label("Network", systemImage: "network") }.tag("network")
            ModelSettings(env: env).tabItem { Label("Models", systemImage: "cube") }.tag("models")
            ImportSettings(env: env).tabItem { Label("Import", systemImage: "square.and.arrow.down") }.tag("import")
            AppearanceSettings().tabItem { Label("Appearance", systemImage: "textformat.size") }.tag("appearance")
            DiagnosticsSettings(env: env).tabItem { Label("Diagnostics", systemImage: "stethoscope") }.tag("diagnostics")
            PrivacySettings(env: env).tabItem { Label("Privacy", systemImage: "hand.raised") }.tag("privacy")
            UpdatesSettings(env: env).tabItem { Label("Updates", systemImage: "arrow.down.circle") }.tag("updates")
        }
        .tint(WorkspaceStyle.accent)
        .buttonStyle(.neutralAction)
        .frame(minWidth: 710, idealWidth: 710, minHeight: 480, idealHeight: 480)
        .compactScrollbars()
    }
}

struct ResourcesSettings: View {
    let env: AppEnvironment
    @State private var settings = VMSettings.defaults()
    @State private var saved = VMSettings.defaults()
    @State private var note: String?
    @State private var restartPending = false
    /// Days before an unused image is removed; nil is off. Written to vm.json as soon as it changes.
    @State private var pruneDays: Int?
    private let hostCPUs = ProcessInfo.processInfo.activeProcessorCount
    private let hostMiB = Int(ProcessInfo.processInfo.physicalMemory / 1_048_576)

    var body: some View {
        Form {
            Section {
                // Every value sits at the trailing edge, just before its control, so the three rows read alike.
                LabeledContent("Processors") {
                    HStack(spacing: Space.s) {
                        Text("\(settings.cpus)").monospacedDigit()
                        Stepper("Processors", value: $settings.cpus, in: 1...hostCPUs).labelsHidden()
                    }
                }
                LabeledContent("Memory") {
                    HStack(spacing: Space.s) {
                        Text(Fmt.bytes(settings.memoryMiB * 1_048_576)).monospacedDigit()
                        Slider(value: Binding(get: { Double(settings.memoryMiB) }, set: { settings.memoryMiB = Int($0 / 256) * 256 }),
                               in: 512...Double(max(1024, hostMiB / 2))).frame(width: 220)
                            .accessibilityLabel("Memory")
                    }
                }
                LabeledContent("Storage for new setups") {
                    HStack(spacing: Space.s) {
                        Text("\(settings.diskGiB) GB").monospacedDigit()
                        Stepper("Storage for new setups", value: $settings.diskGiB, in: 1...max(1024, saved.diskGiB)).labelsHidden()
                    }
                }
            } header: {
                Text("Containers can use")
            } footer: {
                Text("Processor and memory changes apply the next time Noodle starts.")
                Text("Storage is used only when Noodle creates new storage. Existing storage keeps its size.")
            }
            Section {
                Toggle("Remove unused images", isOn: Binding(get: { pruneDays != nil }, set: { setPruneDays($0 ? 7 : nil) }))
                    .disabled(env.demo)
                if let days = pruneDays {
                    LabeledContent("After") {
                        HStack(spacing: Space.s) {
                            Text(days == 1 ? "1 day" : "\(days) days").monospacedDigit()
                            Stepper("Days before removal", value: Binding(get: { days }, set: { setPruneDays($0) }), in: 1...365)
                                .labelsHidden()
                        }
                    }
                }
            } header: {
                Text("Disk space")
            } footer: {
                Text("Images no container has used for this long are removed once a day. Volumes are never touched.")
            }
            DataFolderSection(env: env)
            Section {
                HStack {
                    Spacer()
                    Button("Save") { save() }.disabled(settings == saved || env.demo)
                }
                if restartPending {
                    HStack {
                        Text("Restart Noodle to use the new processors and memory.").font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Button("Restart Now") { restartPending = false; restart() }.disabled(env.demo)
                    }
                }
                if let note { Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            let s = env.demo ? VMSettings.defaults() : VMSettings.load(paths: env.paths)
            settings = s
            saved = s
            pruneDays = s.imagePruneDays.flatMap { $0 > 0 ? $0 : nil }
        }
    }

    private func setPruneDays(_ days: Int?) {
        guard !env.demo else { return }
        do {
            try VMSettings.setImagePruneDays(days, paths: env.paths)
            pruneDays = days
        } catch { note = error.localizedDescription }
    }

    /// Only processors and memory change a running VM; the disk size applies to new setups alone.
    private var needsRestart: Bool { settings.cpus != saved.cpus || settings.memoryMiB != saved.memoryMiB }

    private func save() {
        guard !env.demo else { return }
        do {
            let changed = needsRestart
            // vm.json may have changed while the form was open (`noodle share`, a hand-edited "host_loopback").
            settings = settings.keepingFileManagedValues(from: VMSettings.load(paths: env.paths))
            try settings.save(paths: env.paths)
            env.reloadVMSettings()
            saved = settings
            restartPending = restartPending || changed
            note = String(localized: "Saved.")
        } catch { note = error.localizedDescription }
    }

    private func restart() {
        note = String(localized: "Restarting Noodle…")
        Task {
            await env.stopDaemon()
            if let error = env.connection.message {
                note = String(localized: "Could not stop Noodle: \(error)")
            } else if (try? await env.service.ping()) != nil {
                note = String(localized: "Noodle is still running.")
            } else {
                await env.startDaemon()
                if let error = env.connection.message {
                    note = String(localized: "Could not start Noodle: \(error)")
                } else if (try? await env.service.ping()) != nil {
                    note = String(localized: "Noodle restarted.")
                } else {
                    note = String(localized: "Noodle did not start.")
                }
            }
        }
    }
}

struct AppearanceSettings: View {
    @AppStorage("terminalTheme") private var terminalTheme = "github"
    @AppStorage("logFontSize") private var size = 12.0
    @AppStorage("logTimestamps") private var times = true
    var body: some View {
        Form {
            Section("Terminal") {
                Picker("Theme", selection: $terminalTheme) {
                    ForEach(TerminalTheme.allCases) { theme in
                        Text(theme.title).tag(theme.rawValue)
                    }
                }
                .accessibilityLabel("Theme")
                CommandBlock(command: "docker --context noodle ps")
            }
            Section {
                LabeledContent("Font size") {
                    HStack { Slider(value: $size, in: 10...18, step: 1).frame(width: 180).accessibilityLabel("Font size").accessibilityValue("\(Int(size)) points"); Text("\(Int(size)) pt").monospacedDigit().frame(width: 44, alignment: .trailing) }
                }
                Toggle("Show timestamps", isOn: $times).accessibilityLabel("Show timestamps")
            } header: { Text("Container logs") }
            LauncherSettingsSection()
        }
        .formStyle(.grouped)
    }
}
