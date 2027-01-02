import SwiftUI

/// The snapshots of one machine, with what can be done with each.
struct LinuxMachineSnapshotsCard: View {
    let store: LinuxMachinesStore
    let machine: LinuxMachine
    let ask: (LinuxMachineRequest) -> Void
    @State private var restoring: Restore?
    @State private var deleting: LinuxMachineSnapshot?

    /// The snapshot and the kept disk the question names, fixed when it opens.
    private struct Restore { let snapshot: LinuxMachineSnapshot; let losing: Date? }

    private var snapshots: [LinuxMachineSnapshot]? { store.snapshots[machine.name] }
    private var problem: String? { store.snapshotsProblem[machine.name] }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Control.gap) {
                Text("Snapshots").font(.headline)
                Spacer()
                Button("Take Snapshot", systemImage: "camera") { ask(.snapshot(machine)) }.buttonStyle(.neutralAction)
                    .disabled(store.busy || snapshots == nil)
            }
            if let problem {
                HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Status.errorInk)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Space.s)
                    Button("Try Again") { Task { await store.loadSnapshots(of: machine) } }.buttonStyle(.neutralAction)
                }
            }
            if let snapshots {
                if snapshots.isEmpty {
                    Text("Take one before an upgrade or an experiment, and go back to it if that goes wrong.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(snapshots) { snapshot in
                    row(snapshot).transition(.row)
                }
            } else if problem == nil {
                Text("Loading snapshots…").font(.callout).foregroundStyle(.secondary)
            }
        }
        .box()
        .motion(Motion.standard, loaded: snapshots)
        .motion(Motion.standard, value: problem)
        .confirmationDialog("Restore \(machine.name) to “\(restoring?.snapshot.title ?? "")”?", isPresented: $restoring.isPresent(),
                            titleVisibility: .visible) {
            if let restoring {
                Button("Restore", role: .destructive) {
                    Task { _ = await store.restore(restoring.snapshot, of: machine, losing: restoring.losing) }
                }
            }
        } message: {
            Text(Self.restoreMessage(running: machine.isRunning, losing: restoring?.losing))
        }
        .confirmationDialog("Delete “\(deleting?.title ?? "")”?", isPresented: $deleting.isPresent(), titleVisibility: .visible) {
            if let deleting {
                Button("Delete", role: .destructive) { Task { _ = await store.deleteSnapshot(deleting, of: machine) } }
            }
        } message: {
            Text("It was saved on \(deleting?.dateText ?? ""). You cannot go back to it afterwards. The machine itself does not change.")
        }
    }

    static func restoreMessage(running: Bool, losing: Date?) -> String {
        var parts = [String(localized: "The disk goes back to how it was then. The disk of now is kept as “Before last restore”, so you can undo this.")]
        if let losing {
            let date = losing.formatted(date: .abbreviated, time: .shortened)
            parts.append(String(localized: "The one kept on \(date) is deleted."))
        }
        if running { parts.append(String(localized: "The machine stops and starts again.")) }
        return parts.joined(separator: " ")
    }

    private func row(_ snapshot: LinuxMachineSnapshot) -> some View {
        HStack(spacing: Space.s) {
            VStack(alignment: .leading, spacing: 0) {
                Text(snapshot.title).lineLimit(1).truncationMode(.middle)
                Text(snapshot.dateText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: Space.s)
            Text(Fmt.bytes(Int(clamping: snapshot.ownBytes))).font(.callout.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                .help("Space only this snapshot uses. Deleting it frees this much.")
                .accessibilityLabel("Uses \(Fmt.bytes(Int(clamping: snapshot.ownBytes))) by itself")
            icon("Restore \(snapshot.title)", "clock.arrow.circlepath") {
                restoring = Restore(snapshot: snapshot, losing: store.keptDiskLost(restoring: snapshot.name, of: machine))
            }
            icon("New machine from \(snapshot.title)", "plus.square.on.square") { ask(.duplicate(machine, snapshot: snapshot)) }
            icon("Delete \(snapshot.title)", "trash") { deleting = snapshot }
        }
        .frame(minHeight: RowSize.height)
    }

    private func icon(_ title: LocalizedStringKey, _ symbol: String, _ act: @escaping () -> Void) -> some View {
        Button(title, systemImage: symbol, action: act)
            .labelStyle(.iconOnly).buttonStyle(.iconAction).help(title).disabled(store.busy)
    }
}
