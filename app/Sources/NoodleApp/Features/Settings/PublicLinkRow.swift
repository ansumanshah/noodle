import SwiftUI

/// One public link: state, URL, and its password, which can be turned on, changed or removed while the URL stays.
struct PublicLinkRow: View {
    let link: SettingsNetworkStore.PublicLink
    let store: SettingsNetworkStore
    let env: AppEnvironment
    @State private var editing = false
    @State private var password = ""
    @State private var confirmingRemove = false

    private var live: Bool { link.state == "running" || link.state == "starting" }
    private var locked: Bool { link.passwordProtected == true }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack {
                Text(verbatim: "\(link.containerName):\(link.containerPort)")
                if locked {
                    Image(systemName: "lock.fill").foregroundStyle(.secondary).accessibilityLabel("Password protected")
                }
                Spacer()
                Text(link.state).foregroundStyle(.secondary)
                if live {
                    Button(locked ? "Password" : "Add password") { password = ""; editing = true }
                        .accessibilityLabel(locked ? "Change or remove the password for \(link.containerName)" : "Add a password to \(link.containerName)")
                        .popover(isPresented: $editing, arrowEdge: .bottom) { editor }
                }
                Button("Stop", role: .destructive) {
                    Task { await store.stopLink(link.id, env: env) }
                }.buttonStyle(ControlButtonStyle(tint: Status.stopped))
            }
            if let url = link.url {
                HStack {
                    Text(url).textSelection(.enabled).font(.callout)
                    Spacer()
                    Button("Copy URL") {
                        copyToPasteboard(url)
                    }.accessibilityLabel("Copy public URL for \(link.containerName)")
                }
            }
            if let detail = link.detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(locked ? "Change the password" : "Ask visitors for a password").font(.headline)
            SecureField("8 to 256 characters", text: $password)
                .accessibilityLabel("Link password")
                .onSubmit(save)
            Text("The URL stays the same. Anyone signed in has to sign in again.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                if locked {
                    Button("Remove password", role: .destructive) { confirmingRemove = true }
                        .confirmationDialog("Remove the password?", isPresented: $confirmingRemove) {
                            Button("Remove password", role: .destructive) {
                                editing = false
                                Task { await store.setLinkPassword(link.id, password: nil, env: env) }
                            }
                        } message: {
                            Text("Anyone with the URL can connect again.")
                        }
                }
                Spacer()
                Button("Cancel") { editing = false }.buttonStyle(.neutralAction)
                Button(locked ? "Change" : "Turn on", action: save)
                    .buttonStyle(.primaryAction)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!(8...256).contains(password.utf8.count))
            }
        }
        .padding(Space.panel)
        .frame(width: Control.noticeWidth)
    }

    private func save() {
        guard (8...256).contains(password.utf8.count) else { return }
        let value = password
        password = ""
        editing = false
        Task { await store.setLinkPassword(link.id, password: value, env: env) }
    }
}
