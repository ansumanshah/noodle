import Foundation

/// One line of `noodle machine snapshots NAME --json`.
struct LinuxMachineSnapshot: Decodable, Identifiable, Equatable, Sendable {
    /// The disk a restore replaced. The command line keeps it under this name.
    static let beforeRestore = "before-restore"

    let name: String
    let date: Date
    /// What deleting it frees.
    let ownBytes: Int64
    var id: String { name }

    var title: String { name == Self.beforeRestore ? String(localized: "Before last restore") : name }
    var dateText: String { date.formatted(date: .abbreviated, time: .shortened) }

    private struct Listing: Decodable { let snapshots: [LinuxMachineSnapshot] }

    static func parse(_ output: String) throws -> [LinuxMachineSnapshot] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Listing.self, from: Data(output.utf8)).snapshots
    }

    /// The command's own sentences, without its progress and the "noodle:" for Terminal. What was done before it failed is
    /// kept: a machine that does not start after a restore was still restored, and doing it again would lose the kept disk.
    static func reason(_ result: CLI.Result, machine: String, stopsIt: Bool = false) -> String {
        if result.code == 124 {
            return stopsIt ? String(localized: "This took too long and was stopped. \(machine) may be off: start it before you try again.")
                : String(localized: "This took too long and was stopped. Try again.")
        }
        let lines = result.output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let said = lines.filter { $0.hasPrefix("noodle: ") }.map { String($0.dropFirst("noodle: ".count)) }
        let done = lines.filter { line in ["Saved ", "Restored ", "Cloned "].contains { line.hasPrefix($0) } }
        let sentences = (said.isEmpty ? lines : done + said).filter { !$0.isEmpty }.map { line in
            let start = line.hasPrefix(machine) ? line : line.prefix(1).uppercased() + line.dropFirst()
            return start.last.map { ".!?".contains($0) } == true ? start : start + "."
        }
        return sentences.isEmpty ? String(localized: "The command stopped with status \(result.code).") : sentences.joined(separator: " ")
    }
}

/// Machine and snapshot names follow one rule: lowercase letters, digits and dashes, at most 31.
enum LinuxMachineName {
    static func isValid(_ name: String) -> Bool {
        name.range(of: "^[a-z0-9][a-z0-9-]{0,30}$", options: .regularExpression) != nil
    }

    static func snapshot(after used: [String]) -> String { free("snapshot", from: 1, used) }
    static func copy(of name: String, taken: [String]) -> String { free(name, from: 2, taken) }

    private static func free(_ base: String, from first: Int, _ used: [String]) -> String {
        var number = first
        while true {
            let suffix = "-\(number)"
            let name = base.prefix(31 - suffix.count) + suffix
            if !used.contains(String(name)) { return String(name) }
            number += 1
        }
    }
}

extension LinuxMachinesStore {
    /// Read when a machine is selected, changes state, or after an action. Never on a timer.
    func loadSnapshots(of machine: LinuxMachine) async {
        guard machine.state != "incomplete" else { return }
        if demo { if snapshots[machine.name] == nil { snapshots[machine.name] = DemoLinuxMachines.snapshots[machine.name] ?? [] }; return }
        let result = await run(["machine", "snapshots", machine.name, "--json"], 20)
        guard !Task.isCancelled else { return }
        guard result.code == 0 else { snapshotsProblem[machine.name] = LinuxMachineSnapshot.reason(result, machine: machine.name); return }
        do {
            snapshots[machine.name] = try LinuxMachineSnapshot.parse(result.output)
            snapshotsProblem[machine.name] = nil
        } catch { snapshotsProblem[machine.name] = String(localized: "The list of snapshots could not be read.") }
    }

    /// The date of the kept disk that restoring `name` deletes. Restoring the kept disk itself swaps the two.
    func keptDiskLost(restoring name: String, of machine: LinuxMachine) -> Date? {
        guard name != LinuxMachineSnapshot.beforeRestore else { return nil }
        return snapshots[machine.name]?.first { $0.name == LinuxMachineSnapshot.beforeRestore }?.date
    }

    func takeSnapshot(_ name: String, of machine: LinuxMachine) async -> Bool {
        await change(machine, String(localized: "Taking snapshot"), ["snapshot", machine.name, name]) {
            snapshots[machine.name, default: []].insert(LinuxMachineSnapshot(name: name, date: .now, ownBytes: 0), at: 0)
        }
    }

    /// Why the question no longer fits, or nil. It named a snapshot and perhaps the kept disk by date, and another command may
    /// have replaced either since: the names alone would then act on a disk the person never saw.
    private func changed(_ snapshot: LinuxMachineSnapshot, losing: Date?? = nil, of machine: LinuxMachine) async -> String? {
        await loadSnapshots(of: machine)
        if let problem = snapshotsProblem[machine.name] { return String(localized: "Nothing was changed: \(problem)") }
        let same = snapshots[machine.name]?.contains { $0.name == snapshot.name && $0.date == snapshot.date } == true
        if same, losing.map({ $0 == keptDiskLost(restoring: snapshot.name, of: machine) }) ?? true { return nil }
        return String(localized: "Nothing was changed: the snapshots of \(machine.name) are not the same any more. Look at the list and try again.")
    }

    func restore(_ snapshot: LinuxMachineSnapshot, of machine: LinuxMachine, losing: Date?) async -> Bool {
        await change(machine, String(localized: "Restoring"), ["restore", machine.name, snapshot.name],
                     unless: { await self.changed(snapshot, losing: .some(losing), of: machine) }) {
            snapshots[machine.name]?.removeAll { $0.name == LinuxMachineSnapshot.beforeRestore }
            snapshots[machine.name]?.insert(LinuxMachineSnapshot(name: LinuxMachineSnapshot.beforeRestore, date: .now, ownBytes: 0), at: 0)
        }
    }

    func deleteSnapshot(_ snapshot: LinuxMachineSnapshot, of machine: LinuxMachine) async -> Bool {
        await change(machine, String(localized: "Deleting snapshot"), ["snapshot", machine.name, "--delete", snapshot.name], stopsIt: false,
                     unless: { await self.changed(snapshot, of: machine) }) {
            snapshots[machine.name]?.removeAll { $0.name == snapshot.name }
        }
    }

    func duplicate(_ machine: LinuxMachine, as new: String, from snapshot: LinuxMachineSnapshot?) async -> Bool {
        let source = snapshot.map { ["--snapshot", $0.name] } ?? []
        return await change(machine, String(localized: "Duplicating"), ["clone", machine.name, new] + source, stopsIt: snapshot == nil,
                            unless: { if let snapshot { await self.changed(snapshot, of: machine) } else { nil } }) {
            addSample(LinuxMachine(name: new, state: "stopped", distro: machine.distro, image: machine.image,
                                   cpus: machine.cpus, memoryMiB: machine.memoryMiB, diskGiB: machine.diskGiB))
        }
    }
}
