import SwiftUI
import AppKit

struct SettingsNetworkSections: View {
    let env: AppEnvironment
    @State private var store = SettingsNetworkStore()

    var body: some View {
        Form {
            localNames
            publicLinks
            finder
            proxy
            Section {
                ButtonRow {
                    if store.busy { ProgressView().controlSize(.small) }
                    Button("Refresh") { Task { await store.refresh(env: env) } }
                }
                if env.demo { Text("Preview only. Network settings are unchanged.").foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        .disabled(store.busy || env.demo)
        .task { await store.refresh(env: env) }
    }

    private var localNames: some View {
        Section {
            Text("Local names give each web container an address like my-app.localhost, so you do not need to remember port numbers. This lists them:")
                .foregroundStyle(.secondary)
            CommandBlock(command: "noodle names")
        } header: {
            Text("Local names")
        } footer: {
            Text("A running container with a web port gets a name ending in .localhost, over HTTP and HTTPS. For HTTPS without a browser warning, run noodle names trust once.")
        }
    }

    private var publicLinks: some View {
        Section {
            if let note = store.linksNote {
                Text(note).foregroundStyle(.secondary)
            } else if store.links.isEmpty {
                Text("No public links. Create one with noodle link CONTAINER.").foregroundStyle(.secondary)
            }
            ForEach(store.links) { link in
                PublicLinkRow(link: link, store: store, env: env)
            }
        } header: {
            Text("Public links")
        } footer: {
            Text("""
                Anyone with the link can connect unless it has a password, which Noodle checks on this Mac before a request \
                reaches the app. Traffic passes through Cloudflare, which can read it, passwords included. The app behind \
                a link keeps its mounted folders and network access.
                """)
        }
    }

    private var finder: some View {
        Section {
            Toggle("Show Noodle in Finder", isOn: Binding(
                get: { store.showInFinder },
                set: { on in Task { await store.setShowInFinder(on, env: env) } }))
                .accessibilityLabel("Show Noodle in Finder")
            LabeledContent("Status", value: store.finder.mounted ? String(localized: "Mounted, read-only") : (store.finder.url == nil ? String(localized: "Off") : String(localized: "On, not mounted")))
            if let path = store.finder.mountpoint {
                Text(path).font(.caption).textSelection(.enabled)
            }
            ButtonRow {
                if store.mountingFinder { ProgressView().controlSize(.small) }
                Button("Open in Finder") { Task { await openFinder() } }
                    .disabled(env.demo || store.busy || store.mountingFinder)
            }
            if let note = store.finderNote { Text(note).foregroundStyle(.secondary) }
        } header: {
            Text("Finder view")
        } footer: {
            Text("Keeps Noodle under Locations in Finder, so you can browse container files and volumes, read-only. Browsing a stopped container does not start it.")
        }
    }

    private var proxy: some View {
        Section {
            Picker("Mode", selection: $store.proxy.mode) {
                Text("System").tag("system")
                Text("Custom").tag("custom")
                Text("Off").tag("off")
            }
            .accessibilityLabel("Proxy mode")
            if store.proxy.mode == "custom" {
                SecureField("HTTP proxy URL", text: Binding(
                    get: { store.proxy.url ?? "" },
                    set: { store.proxy.url = $0.isEmpty ? nil : $0 }))
                LabeledContent("HTTPS proxy", value: String(localized: "Uses the same HTTP proxy URL"))
                TextField("Skip proxy for (comma separated)", text: Binding(
                    get: { store.proxy.exceptions.joined(separator: ", ") },
                    set: { store.proxy.exceptions = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } }))
            }
            Toggle("Pass proxy to new containers", isOn: $store.proxy.injectIntoContainers)
                .accessibilityLabel("Pass proxy to new containers")
                .disabled(store.proxy.mode == "off")
            ButtonRow {
                Button("Revert") { store.proxy = store.savedProxy }
                    .disabled(store.proxy == store.savedProxy)
                Button("Save") { Task { await store.saveProxy(env: env) } }
                    .disabled(!store.loaded || store.proxy == store.savedProxy)
                Button("Test Connection") { Task { await store.testProxy(env: env) } }
                    .disabled(!store.loaded || store.proxy != store.savedProxy)
            }
            if let note = store.proxyNote { Text(note).foregroundStyle(.secondary) }
        } header: {
            Text("Proxy")
        } footer: {
            Text("""
                Used for image pulls and pushes. Custom takes one http:// proxy for both HTTP and HTTPS. The skip list takes \
                hosts, domain suffixes and IPv4 ranges. Passing the proxy to containers affects new containers only, and is \
                refused for a proxy with a password or one on loopback. Test Connection asks Docker Hub about one small image \
                with the saved settings and downloads nothing.
                """)
        }
        .disabled(!store.loaded)
    }

    private func openFinder() async {
        await store.openFinder(mount: { await store.mountFinder(env: env) }, open: { path in
            guard ProcessInfo.processInfo.environment["NOODLE_NO_ACTIVATE"] != "1" else { return }
            NSWorkspace.shared.open(URL(fileURLWithPath: path, isDirectory: true))
        })
    }
}
