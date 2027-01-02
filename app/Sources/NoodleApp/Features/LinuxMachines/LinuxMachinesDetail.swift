import SwiftUI

/// Fixed detail pane: how to get in, what it costs, and the actions. Only values Noodle can really read are shown.
struct LinuxMachineDetail: View {
    let store: LinuxMachinesStore
    let machine: LinuxMachine
    let demo: Bool
    let ask: (LinuxMachineRequest) -> Void
    let delete: () -> Void

    private var info: LinuxMachineInfo? { store.info[machine.name] }
    private var pending: String? { store.pending[machine.name] }
    private var usable: Bool { machine.state != "incomplete" }
    private var accessRows: [CopyRow] {
        var rows: [CopyRow] = []
        if usable {
            rows.append(CopyRow(label: String(localized: "Shell"), value: machine.shellCommand, copyLabel: String(localized: "Copy shell command"),
                                menuLabel: String(localized: "Copy Shell Command"), isCommand: true))
        }
        if machine.isRunning, let address = info?.address {
            rows.append(CopyRow(label: String(localized: "IP"), value: address, copyLabel: String(localized: "Copy IP address"),
                                menuLabel: String(localized: "Copy Ip Address")))
        }
        if let share = info?.sharedFolder {
            rows.append(CopyRow(label: String(localized: "Shared folder"), value: share, copyLabel: String(localized: "Copy shared folder path"),
                                menuLabel: String(localized: "Copy Shared Folder Path")))
        }
        return rows
    }

    @State private var narrow = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            actions.padding(.top, Space.m).padding(.bottom, Space.panel)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !accessRows.isEmpty {
                        VStack(spacing: 0) {
                            ForEach(Array(accessRows.enumerated()), id: \.offset) { index, row in
                                if index > 0 { Divider().padding(.horizontal, Space.panel) }
                                row
                            }
                        }
                        .box(padding: 0)
                        .padding(.bottom, Space.m)
                    }
                    resources
                    if !usable {
                        Text("Setup did not finish. Delete this machine and create it again.")
                            .foregroundStyle(.secondary).padding(.top, Space.panel)
                    }
                    if usable {
                        LinuxMachineSnapshotsCard(store: store, machine: machine, ask: ask).padding(.top, Space.m)
                    }
                }
                .padding(.bottom, Space.page)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        // The list runs to the footer, as on every other page; its last card keeps the space below it.
        .padding(.horizontal, Space.page).padding(.top, Space.m)
        .motion(Motion.snappy, value: machine.state)
        .motion(Motion.standard, loaded: info)
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                DetailTitle(machine.name, lines: 1)
                Text(machine.subtitle).font(.callout).foregroundStyle(.secondary)
                LinuxMachineState(machine: machine, pending: pending).padding(.top, 2)
            }
            Spacer()
            Button("Open Shell") { store.openShell(machine) }
                .buttonStyle(.primaryAction)
                .keyboardShortcut(.defaultAction)
                .disabled(!usable || demo || pending != nil)
                .help(demo ? "Shells are off in demo mode" : "Open a shell in \(machine.name). A stopped machine starts first.")
        }
    }

    private var resources: some View {
        // Same label column as the access rows above, so both panels read as one form.
        // Values take the rest of the row, so "8.2 GiB used of 64 GiB" stays on one line in a narrow pane.
        VStack(alignment: .leading, spacing: Space.s + 2) {
            resource("CPUs", "\(machine.cpus)")
            resource("Memory", machine.memoryText)
            resource("Disk", info?.diskUsed.map { String(localized: "\($0) used of \(machine.diskText)") } ?? machine.diskText)
        }
        .monospacedDigit()
        .frame(maxWidth: .infinity, alignment: .leading)
        .box()
        // The access rows put their names above the values at this width, so there is no shared edge to keep.
        .onGeometryChange(for: Bool.self) { $0.size.width < CopyRow.stackedWidth } action: { narrow = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Resources: \(machine.cpus) CPUs, \(machine.memoryText) memory, \(diskText)")
    }

    private func resource(_ label: LocalizedStringKey, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            // Same fixed 110 pt column as the Shell and IP rows, so both cards' values start at one edge.
            Text(label).foregroundStyle(.secondary).lineLimit(1).frame(width: narrow ? 64 : 110, alignment: .leading)
            Text(value).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading).layoutPriority(1)
        }
    }

    private var diskText: String {
        guard let used = info?.diskUsed else { return String(localized: "\(machine.diskText) disk") }
        return String(localized: "\(used) used of \(machine.diskText) disk")
    }

    /// Labels when they fit; icon-only (with the label as help and accessibility name) in a narrow detail pane.
    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            actionRow(labels: true).fixedSize(horizontal: true, vertical: false)
            actionRow(labels: false)
        }
        .disabled(store.busy)
    }

    private func actionRow(labels: Bool) -> some View {
        HStack(spacing: Control.gap) {
            if machine.isRunning {
                action("Stop", "stop.fill", Status.stopped, labels) { run("stop") }
                action("Restart", "arrow.trianglehead.2.clockwise", .primary, labels) { run("restart") }
            } else if usable {
                action("Start", "play.fill", Status.running, labels) { run("start") }
            }
            if usable { action("Duplicate", "plus.square.on.square", .primary, labels) { ask(.duplicate(machine, snapshot: nil)) } }
            action("Delete", "trash", .primary, labels, delete)
        }
    }

    @ViewBuilder
    private func action(_ title: LocalizedStringKey, _ symbol: String, _ tint: Color, _ labels: Bool,
                        _ perform: @escaping () -> Void) -> some View {
        if labels {
            Button(title, systemImage: symbol, action: perform).buttonStyle(ControlButtonStyle(tint: tint))
        } else {
            Button(action: perform) { Image(systemName: symbol) }
                .buttonStyle(ControlButtonStyle(tint: tint)).help(title).accessibilityLabel(title)
        }
    }

    private func run(_ action: String) { Task { await store.perform(action, machine: machine) } }
}
