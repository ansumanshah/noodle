import SwiftUI

/// Right-click menu for a row. Copies the real command, since machines have no SSH server.
struct LinuxMachineMenu: View {
    let store: LinuxMachinesStore
    let machine: LinuxMachine
    let env: AppEnvironment
    let ask: (LinuxMachineRequest) -> Void
    let delete: () -> Void

    var body: some View {
        let usable = machine.state != "incomplete"
        Button("Open Shell", systemImage: "terminal") { store.openShell(machine) }.disabled(!usable || env.demo || store.busy)
        Button("Copy Shell Command", systemImage: "doc.on.doc") {
            copyToPasteboard(machine.shellCommand)
        }
        Divider()
        if machine.isRunning {
            Button("Stop", systemImage: "stop.fill") { Task { await store.perform("stop", machine: machine) } }
                .disabled(store.busy)
            Button("Restart", systemImage: "arrow.trianglehead.2.clockwise") { Task { await store.perform("restart", machine: machine) } }
                .disabled(store.busy)
        } else if usable {
            Button("Start", systemImage: "play.fill") { Task { await store.perform("start", machine: machine) } }
                .disabled(store.busy)
        }
        if usable {
            Divider()
            Button("Take Snapshot…", systemImage: "camera") { ask(.snapshot(machine)) }.disabled(store.busy)
            Button("Duplicate…", systemImage: "plus.square.on.square") { ask(.duplicate(machine, snapshot: nil)) }.disabled(store.busy)
        }
        Divider()
        Button("Delete…", systemImage: "trash", role: .destructive, action: delete)
            .disabled(store.busy)
    }
}
