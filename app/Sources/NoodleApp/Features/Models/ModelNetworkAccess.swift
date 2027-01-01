import NoodleCore
import NoodleModels
import Observation
import SwiftUI

/// Whether other devices may use the models on this Mac, and what they need. The CLI does the work; the Connections
/// page and Settings show the same state.
@MainActor @Observable
final class ModelNetworkAccess {
    private static var live: ModelNetworkAccess?
    /// Settings and Connections show the same one, so they cannot disagree.
    static func shared(demo: Bool) -> ModelNetworkAccess {
        if demo { return ModelNetworkAccess(demo: true) }
        if let live { return live }
        let made = ModelNetworkAccess(demo: false)
        live = made
        return made
    }

    private(set) var on = false
    private(set) var url: URL?
    /// The same address by number, for devices that cannot find this Mac by name.
    private(set) var ipURL: URL?
    private(set) var key = ""
    private(set) var busy = false
    var problem: String?

    let demo: Bool
    @ObservationIgnored private let root: URL
    @ObservationIgnored private let command: ([String], TimeInterval) async -> CLI.Result

    init(demo: Bool, root: URL = NoodlePaths.resolve().root,
         command: @escaping ([String], TimeInterval) async -> CLI.Result = { await CLI.run($0, timeout: $1) }) {
        self.demo = demo
        self.root = root
        self.command = command
        if demo {
            on = true
            url = URL(string: "http://studio.local:11345/v1")
            ipURL = URL(string: "http://192.168.1.20:11345/v1")
        } else {
            on = ModelNetworkSetting.enabled(root: root)
        }
    }

    func load() async {
        guard !demo else { return }
        on = ModelNetworkSetting.enabled(root: root)
        guard on else { (url, ipURL, key) = (nil, nil, ""); return }
        let info = await command(["model", "network", "--json"], 10)
        if let json = try? JSONSerialization.jsonObject(with: Data(info.output.utf8)) as? [String: Any] {
            url = (json["url"] as? String).flatMap(URL.init(string:))
            ipURL = (json["ipURL"] as? String).flatMap(URL.init(string:))
        }
        let saved = await command(["model", "key"], 10)
        key = saved.code == 0 ? saved.output.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }

    /// A running model restarts to open or close the door, which can take minutes for a large one.
    func set(_ value: Bool) async {
        guard value != on else { return }
        on = value
        await change(["model", "network", value ? "on" : "off"])
    }

    func newKey() async { await change(["model", "key", "--rotate"]) }

    private func change(_ arguments: [String]) async {
        guard !demo, !busy else { return }
        busy = true
        defer { busy = false }
        let result = await command(arguments, 240)
        problem = result.code == 0 ? nil : result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        await load()
    }
}

/// Connections > Other devices: one switch, then the address, the key and the phone code.
struct ModelNetworkCard: View {
    let store: ModelsPageStore
    @State private var access: ModelNetworkAccess
    @State private var showPhone = false
    @State private var askNewKey = false
    @State private var copiedKey = false

    init(store: ModelsPageStore, access: ModelNetworkAccess? = nil) {
        self.store = store
        _access = State(initialValue: access ?? .shared(demo: store.demo))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.panel) {
            HStack(spacing: Space.s) {
                Label("Other devices", systemImage: "laptopcomputer.and.iphone").font(.headline)
                Spacer(minLength: Space.s)
                if access.busy { ProgressView().controlSize(.small) }
                Toggle("Allow other devices to use my models", isOn: Binding(get: { access.on }, set: { value in
                    Task { await access.set(value) }
                }))
                .toggleStyle(.tintedSwitch).disabled(access.demo || access.busy || store.busy)
            }
            Text(access.on
                 ? "Phones, tablets and other computers on your network can use the models on this Mac, but only with your key. What they send stays on this Mac."
                 : "Off, so only this Mac can use your models. Turn it on to chat from your phone or use this Mac’s models on another computer. Every device needs your key.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if access.on { details.transition(.opacity) }
            if let problem = access.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(Status.errorInk)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
        .cardSurface()
        .motion(Motion.standard, value: access.on)
        .task(id: store.status.phase) { await access.load() }
        .sheet(isPresented: $showPhone) { ModelPhoneSheet(load: { await ModelPhoneLink.current(tailscale: $0) }) }
        .confirmationDialog("Make a new key?", isPresented: $askNewKey) {
            Button("New Key") { Task { await access.newKey() } }
        } message: {
            Text("Every app and device that uses the old key stops working until you give it the new one. A running model restarts.")
        }
        .autoReset($copiedKey, to: false)
    }

    @ViewBuilder private var details: some View {
        if let url = access.url {
            ModelEndpointAddress(title: String(localized: "Address"), url: url)
            if let ip = access.ipURL { ModelEndpointAddress(title: String(localized: "If that is not found, by number"), url: ip) }
        } else if !access.busy {
            Label("This Mac is not on a network right now.", systemImage: "wifi.slash").font(.callout).foregroundStyle(.secondary)
        }
        // Longer languages do not fit one row in a narrow window.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Control.gap) { actions }
            VStack(alignment: .leading, spacing: Control.gap) { actions }
        }
        .disabled(access.demo || access.busy)
    }

    @ViewBuilder private var actions: some View {
        Button("Chat on Your Phone…", systemImage: "qrcode") { showPhone = true }.buttonStyle(.primaryAction)
            .help("Shows a code to scan with your phone’s camera")
        Button(copiedKey ? "Copied" : "Copy Key", systemImage: copiedKey ? "checkmark" : "key") {
            copyToPasteboard(access.key, concealed: true)
            copiedKey = true
        }
        .buttonStyle(.neutralAction).disabled(access.key.isEmpty)
        .contentTransition(.symbolEffect(.replace))
        Button("New Key…") { askNewKey = true }.buttonStyle(.neutralAction)
            .help("Cuts off every device that has the old key")
    }
}
