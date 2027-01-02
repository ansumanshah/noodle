import NoodleCore
import SwiftUI

/// The two actions that need a name first.
enum LinuxMachineRequest: Identifiable {
    case snapshot(LinuxMachine)
    case duplicate(LinuxMachine, snapshot: LinuxMachineSnapshot?)

    var id: String {
        switch self {
        case .snapshot(let machine): "snapshot \(machine.name)"
        case .duplicate(let machine, let snapshot): "duplicate \(machine.name) \(snapshot?.name ?? "")"
        }
    }

    /// Why this name does not work, or nil.
    func problem(_ name: String, taken: [String]) -> String? {
        guard LinuxMachineName.isValid(name) else { return String(localized: "Use lowercase letters, digits and dashes, at most 31.") }
        if case .snapshot = self, name == LinuxMachineSnapshot.beforeRestore {
            return String(localized: "Noodle uses this name for the disk a restore replaces.")
        }
        return taken.contains(name) ? String(localized: "This name is taken.") : nil
    }
}

struct LinuxMachineNameSheet: View {
    let store: LinuxMachinesStore
    let request: LinuxMachineRequest
    let created: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var free: Int64?

    private var machine: LinuxMachine {
        switch request { case .snapshot(let machine), .duplicate(let machine, _): machine }
    }
    private var isSnapshot: Bool { if case .snapshot = request { true } else { false } }
    /// The state now, not the one when the sheet opened.
    private var running: Bool { store.items.first { $0.name == machine.name }?.isRunning ?? machine.isRunning }
    private var taken: [String] { isSnapshot ? (store.snapshots[machine.name] ?? []).map(\.name) : store.items.map(\.name) }
    private var problem: String? { request.problem(name, taken: taken) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            Text(title).font(.title2.weight(.semibold))
            VStack(alignment: .leading, spacing: Space.xs) {
                TextField("Name", text: $name).textFieldStyle(.roundedBorder).onSubmit(go)
                Text(name.isEmpty ? " " : problem ?? " ").font(.caption).foregroundStyle(Status.errorInk)
                    .contentTransition(.opacity)
            }
            VStack(alignment: .leading, spacing: Space.s) {
                ForEach(explanation, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
            }
            .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.buttonStyle(.neutralAction).keyboardShortcut(.cancelAction)
                Button(isSnapshot ? "Take Snapshot" : "Duplicate", action: go).buttonStyle(.primaryAction)
                    .keyboardShortcut(.defaultAction).disabled(problem != nil || store.busy)
            }
        }
        .padding(Space.xl).frame(width: 420)
        .motion(Motion.snappy, value: problem)
        .task {
            free = DiskSpace.free(at: AppEnvironment.shared.paths.root.appendingPathComponent("machines").path)
            // From the menu the machine may not be the selected one, whose snapshots are already known.
            if isSnapshot, store.snapshots[machine.name] == nil { await store.loadSnapshots(of: machine) }
            if name.isEmpty { name = isSnapshot ? LinuxMachineName.snapshot(after: taken) : LinuxMachineName.copy(of: machine.name, taken: taken) }
        }
    }

    private var title: String {
        switch request {
        case .snapshot(let machine): String(localized: "Snapshot of \(machine.name)")
        case .duplicate(let machine, nil): String(localized: "Duplicate \(machine.name)")
        case .duplicate(let machine, let snapshot?): String(localized: "New machine from “\(snapshot.title)” of \(machine.name)")
        }
    }

    private var explanation: [String] {
        var parts: [String]
        switch request {
        case .snapshot:
            parts = [String(localized: "Saves everything on the machine’s disk. Running programs, and files in a folder shared from your Mac, are not part of it."), space]
        case .duplicate(_, let snapshot):
            parts = [String(localized: "A second machine with everything on the disk of the first, also keys and logins you stored there. It gets its own address, machine ID and SSH host keys."), space]
            if let share = store.info[machine.name]?.sharedFolder { parts.append(String(localized: "Both share the Mac folder \(share).")) }
            if snapshot != nil { return parts }
        }
        if running { parts.append(String(localized: "\(machine.name) stops and starts again.")) }
        return parts
    }

    private var space: String {
        var text = String(localized: "It takes almost no space now.")
        if !isSnapshot {
            text += " " + String(localized: "As you use it that can grow to its full \(machine.diskGiB) GiB.")
        } else if let used = store.info[machine.name]?.diskUsed { text += " " + String(localized: "As the machine changes that can grow to \(used).") }
        if let free { text += " " + String(localized: "\(Fmt.bytes(Int(clamping: free))) is free.") }
        return text
    }

    /// The sheet closes at once: the machine's row shows the progress, and a failure is in the page's banner.
    private func go() {
        guard problem == nil, !store.busy else { return }
        let (store, machine, name) = (store, machine, name)
        switch request {
        case .snapshot: Task { _ = await store.takeSnapshot(name, of: machine) }
        case .duplicate(_, let snapshot):
            Task { if await store.duplicate(machine, as: name, from: snapshot) { created(name) } }
        }
        dismiss()
    }
}
