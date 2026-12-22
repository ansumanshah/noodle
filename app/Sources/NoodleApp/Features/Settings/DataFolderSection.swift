import AppKit
import NoodleCore
import SwiftUI

/// Settings > Resources: where Noodle keeps its data, and moving it to another disk through `noodle storage move`.
/// The move stops Noodle, copies and checks the folder, starts from the new one, and only then deletes the old one.
struct DataFolderSection: View {
    let env: AppEnvironment
    @State private var chosen: URL?
    @State private var moving = false
    @State private var note: String?

    var body: some View {
        Section {
            LabeledContent("Location") {
                HStack(spacing: Space.s) {
                    Text(env.paths.root.path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    if moving { ProgressView().controlSize(.small) }
                    Button("Move…") { choose() }.disabled(env.demo || moving || env.connection.transition != nil)
                }
            }
            if let note { Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        } header: {
            Text("Data folder")
        } footer: {
            Text("Images, containers, volumes and models live here. Move it to a local disk with more room, such as an external drive.")
        }
        .confirmationDialog("Move Noodle's data?", isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }),
                            titleVisibility: .visible, presenting: chosen) { url in
            Button("Move") { Task { await move(to: url) } }
        } message: { url in
            Text("Noodle stops, so running containers stop. It copies everything to \(url.path), checks the copy, starts from there, then deletes the old folder. Agent changes you have not applied are discarded. Keep that disk connected while Noodle runs.")
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "Choose a new or empty folder for Noodle's data.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        chosen = url
    }

    private func move(to url: URL) async {
        moving = true
        note = String(localized: "Moving. This can take a few minutes for a large folder.")
        env.connection.transition = .stopping
        ModelChatPersistence.pause()
        env.nav.setupMutationRunning = true   // no quit or restart now: a new copy of the app would save to the old folder
        let r = await CLI.run(["storage", "move", url.path], timeout: 6 * 3600)
        env.connection.transition = nil
        env.nav.setupMutationRunning = false
        moving = false
        guard r.code == 0 else {
            ModelChatPersistence.resume()
            note = r.output.split(separator: "\n").last.map(String.init) ?? String(localized: "The move failed. Noodle still uses its old folder.")
            await env.sync.refreshNow()
            return
        }
        ModelChatPersistence.resume(moved: (env.paths.root, url))
        if let kept = r.output.split(separator: "\n").first(where: { $0.contains(DataFolderMove.runsFrom) }) {
            let alert = NSAlert()
            alert.messageText = String(localized: "The old folder is still there")
            alert.informativeText = String(kept)
            alert.addButton(withTitle: String(localized: "Restart Noodle"))
            alert.runModal()
        }
        // Every path in this app was read at launch, so the app restarts to follow the new folder.
        note = String(localized: "Moved. Restarting Noodle…")
        if Relaunch.spawn(menuBarOnly: false) {
            try? await Task.sleep(for: .milliseconds(800))
            NSApp.terminate(nil)
        }
    }
}
