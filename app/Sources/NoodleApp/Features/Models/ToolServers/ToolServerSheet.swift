import AppKit
import NoodleCore
import SwiftUI

/// Add: paste a setup, then check what the server gets. Edit opens on the second step.
struct ToolServerSheet: View {
    let store: ToolServersStore
    let done: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var draft: ToolServerDraft?
    @State private var waiting: [ToolServerDraft] = []
    @State private var reach = Reach.off
    @State private var sites = ""
    @State private var problem: String?
    private let isEdit: Bool

    enum Reach: Hashable { case off, sites, internet }

    init(store: ToolServersStore, editing server: ToolServer? = nil, draft: ToolServerDraft? = nil, done: @escaping (UUID) -> Void) {
        self.store = store
        self.done = done
        isEdit = server != nil
        let first = server.map { ToolServerDraft(server: $0, values: store.secrets.load($0.id)) } ?? draft
        _draft = State(initialValue: first)
        _reach = State(initialValue: Self.reach(first))
        _sites = State(initialValue: Self.sites(first))
    }

    private static func reach(_ draft: ToolServerDraft?) -> Reach {
        switch draft?.server.network { case .sites: .sites; case .internet: .internet; default: .off }
    }
    private static func sites(_ draft: ToolServerDraft?) -> String {
        if case .sites(let sites) = draft?.server.network { sites.joined(separator: ", ") } else { "" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text(isEdit ? "Edit Tools" : "Add Tools").font(.title3.weight(.semibold))
            if let draft { form(draft).transition(.swap) } else { paste.transition(.swap) }
            if let problem {
                Text(problem).font(.callout).foregroundStyle(Status.errorInk).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            buttons
        }
        .padding(Space.page)
        .frame(width: ToolServerMetrics.sheetWidth)
        .motion(Motion.standard, value: draft?.server.id)
    }

    private var paste: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text("Paste the setup from the server’s README: its mcpServers JSON, an npx, uvx or docker run command, or an image name.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text).font(.callout.monospaced()).scrollContentBackground(.hidden).padding(Space.s)
                .frame(height: ToolServerMetrics.pasteHeight)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: Radius.control, style: .continuous))
                .accessibilityLabel("Setup")
        }
    }

    private func form(_ draft: ToolServerDraft) -> some View {
        VStack(alignment: .leading, spacing: Space.m) {
            TextField("Name", text: field(\.server.name)).textFieldStyle(.roundedBorder)
            Text(draft.server.source == .image ? "\(draft.server.image) \(draft.server.commandLine)" : draft.server.commandLine)
                .font(.caption.monospaced()).unhyphenated().foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled)
            ForEach(draft.notes, id: \.self) { note in
                Label(note, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Status.warningInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !draft.server.variables.isEmpty { values(draft.server.variables) }
            network
            folders(draft.server.mounts)
            if !waiting.isEmpty { Text("\(waiting.count) more to add after this one.").font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func values(_ names: [String]) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            ForEach(names, id: \.self) { name in
                HStack(spacing: Space.s) {
                    Text(name).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                    SecureField(name, text: Binding(get: { draft?.values[name] ?? "" }, set: { draft?.values[name] = $0 }))
                        .textFieldStyle(.roundedBorder).labelsHidden().frame(maxWidth: .infinity)
                    Button("Remove \(name)", systemImage: "xmark.circle.fill") {
                        draft?.server.variables.removeAll { $0 == name }
                        draft?.values[name] = nil
                    }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).help("Leave this value out")
                }
            }
            Text("Noodle saves these values in Keychain and passes them to the server when it starts. Give each key only the access it needs.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var network: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            LabeledContent("Network") {
                FilterChips(items: [Reach.off, .sites, .internet], selection: $reach) { reach in
                    switch reach {
                    case .off: String(localized: "Off")
                    case .sites: String(localized: "Some sites")
                    case .internet: String(localized: "Internet")
                    }
                }
                .accessibilityElement(children: .contain).accessibilityLabel("Network")
            }
            if reach == .sites {
                TextField("api.github.com, example.com", text: $sites).textFieldStyle(.roundedBorder).transition(.opacity)
            }
            Text(reach == .internet ? "It can send what it sees to any site. It never reaches this Mac or your local network."
                 : reach == .sites ? "It reaches only these sites, over HTTPS unless you add a port." : "It can’t send anything anywhere. Tools that call a web service need their site.")
                .font(.caption).foregroundStyle(reach == .internet ? Status.warningInk : .secondary).fixedSize(horizontal: false, vertical: true)
        }
        .motion(Motion.snappy, value: reach)
    }

    private func folders(_ mounts: [ToolServer.Mount]) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            ForEach(mounts, id: \.self) { mount in
                HStack(spacing: Space.s) {
                    Image(systemName: mount.isFolder ? "folder" : "externaldrive").foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(mount.source).font(.callout).lineLimit(1).truncationMode(.middle).help("\(mount.source), at \(mount.target)")
                    Spacer(minLength: 0)
                    Toggle("Can change files", isOn: Binding(get: { mount.writable }, set: { value in
                        if let index = draft?.server.mounts.firstIndex(of: mount) { draft?.server.mounts[index].writable = value }
                    }))
                    .toggleStyle(.checkbox)
                    Button("Remove folder", systemImage: "xmark.circle.fill") { draft?.server.mounts.removeAll { $0 == mount } }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            Button("Share a Folder…", systemImage: "folder.badge.plus", action: chooseFolder).buttonStyle(.neutralAction)
        }
    }

    private var buttons: some View {
        HStack(spacing: Control.gap) {
            Spacer(minLength: 0)
            Button("Cancel", role: .cancel) { dismiss() }.buttonStyle(.neutralAction).keyboardShortcut(.cancelAction)
            if draft == nil {
                Button("Continue") { read() }.buttonStyle(.primaryAction).keyboardShortcut(.defaultAction)
                    .disabled(text.allSatisfy(\.isWhitespace))
            } else {
                Button(isEdit ? "Save" : "Add") { add() }.buttonStyle(.primaryAction).keyboardShortcut(.defaultAction)
            }
        }
    }

    private func field(_ path: WritableKeyPath<ToolServerDraft, String>) -> Binding<String> {
        Binding(get: { draft?[keyPath: path] ?? "" }, set: { draft?[keyPath: path] = $0 })
    }

    private func read() {
        do {
            waiting = try ToolServerImport.parse(text)
            problem = nil
            next()
        } catch { problem = error.localizedDescription }
    }

    private func next() {
        guard !waiting.isEmpty else { dismiss(); return }
        let one = waiting.removeFirst()
        (reach, sites, draft) = (Self.reach(one), Self.sites(one), one)
    }

    private func add() {
        guard var ready = draft else { return }
        do {
            ready.server.network = reach == .internet ? .internet : reach == .off ? .off : try .parse(sites: sites)
            ready.server.name = ready.server.name.trimmingCharacters(in: .whitespacesAndNewlines)
            for mount in ready.server.mounts where mount.isFolder {
                try ChatAgentFolderCheck.refuse(URL(fileURLWithPath: mount.source).resolvingSymlinksInPath(), protected: [NoodlePaths.resolve().root])
            }
            if let missing = ready.server.variables.first(where: { ready.values[$0]?.isEmpty != false }) {
                throw ToolServerProblem(String(localized: "Fill in \(missing) first."))
            }
        } catch { problem = error.localizedDescription; return }
        problem = nil
        let final = ready
        done(final.server.id)
        Task { await store.put(final) }
        next()
    }

    private func chooseFolder() {
        guard let path = NSOpenPanel.folder(prompt: String(localized: "Share"))?.standardizedFileURL.path,
              draft?.server.mounts.contains(where: { $0.source == path }) == false else { return }
        draft?.server.mounts.append(.init(source: path, target: path))
    }
}
