import Foundation

// MARK: snapshot, snapshots, restore, clone

/// Names, `--yes`, and at most one option with a value. Nil when the arguments do not fit.
struct MachineArguments: Equatable {
    var names: [String] = []
    var value: String?

    init?(_ args: [String], names count: ClosedRange<Int>, option: String? = nil) {
        var it = args.makeIterator()
        while let a = it.next() {
            if yesFlags.contains(a) { continue }
            if let option, a == option {
                guard value == nil, let next = it.next(), !next.hasPrefix("-") else { return nil }
                value = next
            } else {
                guard !a.hasPrefix("-") else { return nil }
                names.append(a)
            }
        }
        guard count.contains(names.count) else { return nil }
    }
}

/// Asks on a terminal. Without one the answer has to be `--yes`.
func confirmMachine(_ args: [String], without: String, question: String, declined: String) {
    if hasYes(args) { return }
    guard isatty(0) != 0 else { usageDie("\(without) Pass --yes to confirm.") }
    FileHandle.standardError.write(Data("\(question) [y/N] ".utf8))
    guard readLine()?.lowercased().hasPrefix("y") == true else { die(declined, code: 1) }
}

private func loadReadyMachine(_ name: String) -> (dir: URL, cfg: MachineConfig) {
    let (dir, cfg) = loadMachine(name)
    guard cfg.setup != .incomplete else { die("machine \(name) was not set up completely. Delete it and create it again.") }
    return (dir, cfg)
}

private func attempt<T>(_ work: () throws -> T) -> T {
    do { return try work() } catch { die(error.localizedDescription, code: exitCode(for: error)) }
}

/// Everything a person has to agree to, in one question. Nil when there is nothing to ask.
func machineOffQuestion(_ name: String, running: Bool, deletesDiskOf kept: Date?) -> (without: String, question: String)? {
    let loss = kept.map { "This deletes \(MachineSnapshots.beforeRestore), the disk kept on \($0.formatted(date: .abbreviated, time: .shortened))." }
    let without = [loss, running ? "\(name) is running, and will stop and start again." : nil].compactMap { $0 }
    guard !without.isEmpty else { return nil }
    let question = [loss, running ? "\(name) will stop and start again." : nil, "Continue?"].compactMap { $0 }
    return (without.joined(separator: " "), question.joined(separator: " "))
}

/// Does `work` while the machine is off, and leaves the machine running or stopped as it was. `work` returns what to print.
private func whileOff(_ name: String, _ args: [String], deletesDiskOf kept: Date? = nil, work: () throws -> String) {
    let (dir, cfg) = loadReadyMachine(name)
    waitForMachineCommand(dir)
    let wasRunning = helperPID(dir) != nil
    if let ask = machineOffQuestion(name, running: wasRunning, deletesDiskOf: kept) {
        confirmMachine(args, without: ask.without, question: ask.question, declined: "nothing changed")
    }
    if wasRunning {
        // Ctrl-C from here on would leave the machine stopped, and so would a line to a reader that is gone.
        for sig in [SIGINT, SIGTERM, SIGHUP, SIGPIPE] { signal(sig, SIG_IGN) }
    }
    var failure: Error?
    do {
        if wasRunning {
            err("Stopping \(name)")
            guard powerOff(dir, seconds: shutdownSeconds(cfg)) else {
                throw CLIError("\(name) did not shut down cleanly, so its disk was left alone. Try again.")
            }
        }
        out(try holdingMachineOff(dir, work))
    } catch {
        failure = error
        err("noodle: \(error.localizedDescription)")
    }
    if wasRunning { machineStart(name: name) }
    if let failure { exit(exitCode(for: failure)) }
}

func machineSnapshot(_ args: [String]) {
    guard let given = MachineArguments(args, names: 1...2, option: "--delete"), given.value == nil || given.names.count == 1 else {
        usageDie("usage: noodle machine snapshot NAME [SNAPSHOT] [--yes], or noodle machine snapshot NAME --delete SNAPSHOT [--yes]")
    }
    let name = given.names[0]
    if let snapshot = given.value { deleteSnapshot(snapshot, of: name, args); return }
    let (dir, cfg) = loadReadyMachine(name)
    // Its disk still has the identity of the machine it came from, and a restore would bring that back.
    if cfg.setup == .needsIdentity { die("\(name) is a clone that has not finished its first start. Start it once, then take a snapshot.") }
    let snapshots = MachineSnapshots(machine: dir)
    let chosen = given.names.dropFirst().first
    attempt { try snapshots.requireAPFS(); try snapshots.requireRoom(); if let chosen { try snapshots.requireFree(chosen) } }
    whileOff(name, args) {
        try snapshots.recover()
        let snapshot = chosen ?? snapshots.nextName()
        try snapshots.take(snapshot)
        return "Saved \(snapshot) of \(name)"
    }
}

private func deleteSnapshot(_ snapshot: String, of name: String, _ args: [String]) {
    let (dir, _) = loadMachine(name)
    let snapshots = MachineSnapshots(machine: dir)
    _ = attempt { try snapshots.disk(of: snapshot) }
    confirmMachine(args, without: "deleting \(snapshot) cannot be undone.",
                   question: "Delete \(snapshot) of \(name)?", declined: "not deleted")
    attempt { try snapshots.delete(snapshot) }
    tidy(snapshots)
    out("Deleted \(snapshot) of \(name)")
}

/// Frees what a crash left. A running machine keeps it until the next time.
private func tidy(_ snapshots: MachineSnapshots) {
    guard snapshots.hasLeftovers, machineOwner(snapshots.machine) == nil else { return }
    try? holdingMachineOff(snapshots.machine, seconds: 1) { try snapshots.recover() }
}

func machineSnapshotList(_ args: [String]) {
    let names = args.filter { $0 != "--json" }
    guard names.count == 1, !names[0].hasPrefix("-") else { usageDie("usage: noodle machine snapshots NAME [--json]") }
    let snapshots = MachineSnapshots(machine: loadMachine(names[0]).dir)
    tidy(snapshots)
    let all = snapshots.list()
    if args.contains("--json") {
        jsonOut(["schemaVersion": 1, "machine": names[0], "snapshots": all.map {
            ["name": $0.name, "date": $0.date.formatted(.iso8601), "ownBytes": snapshots.ownBytes($0.name)] as [String: Any]
        }])
        return
    }
    if all.isEmpty { out("No snapshots of \(names[0]). Take one with `noodle machine snapshot \(names[0])`."); return }
    func pad(_ text: String, _ width: Int) -> String { text.padding(toLength: max(width, text.count + 2), withPad: " ", startingAt: 0) }
    out(pad("NAME", 20) + pad("DATE", 26) + "ONLY IN THIS SNAPSHOT")
    for one in all {
        out(pad(one.name, 20) + pad(one.date.formatted(date: .abbreviated, time: .shortened), 26) + fmtBytes(snapshots.ownBytes(one.name)))
    }
}

func machineRestore(_ args: [String]) {
    guard let given = MachineArguments(args, names: 2...2) else { usageDie("usage: noodle machine restore NAME SNAPSHOT [--yes]") }
    let (name, snapshot) = (given.names[0], given.names[1])
    let snapshots = MachineSnapshots(machine: loadReadyMachine(name).dir)
    attempt { try snapshots.requireAPFS(); _ = try snapshots.disk(of: snapshot) }
    tidy(snapshots)
    let kept = snapshots.keptDiskLost(restoring: snapshot)
    whileOff(name, args, deletesDiskOf: kept) {
        try snapshots.recover()
        // Another restore may have finished since the question.
        guard hasYes(args) || snapshots.keptDiskLost(restoring: snapshot) == kept else {
            throw CLIError("\(MachineSnapshots.beforeRestore) of \(name) changed in the meantime, so nothing was restored. Try again.")
        }
        try snapshots.restore(snapshot)
        return "Restored \(name) to \(snapshot). The disk it replaced is kept as \(MachineSnapshots.beforeRestore)."
    }
}

func machineClone(_ args: [String]) {
    guard let given = MachineArguments(args, names: 2...2, option: "--snapshot") else {
        usageDie("usage: noodle machine clone NAME NEW [--snapshot SNAPSHOT] [--yes]")
    }
    let (name, new) = (given.names[0], given.names[1])
    let (dir, cfg) = loadReadyMachine(name)
    guard validName(new) else { usageDie("a machine name has lowercase letters, digits and dashes: \(new)") }
    if FileManager.default.fileExists(atPath: machineDir(new).path) { die("machine \(new) already exists") }
    guard sock(machineDir(new)).utf8.count < 100 else { die("NOODLE_HOME is too deep for the machine socket path") }
    let snapshots = MachineSnapshots(machine: dir)
    attempt { try snapshots.requireAPFS(); try snapshots.requireRoom(); if let snapshot = given.value { _ = try snapshots.disk(of: snapshot) } }
    let clone: () throws -> String = {
        try snapshots.cloneMachine(as: cfg.clone(named: new), from: given.value)
        let share = cfg.share.map { " It shares the same Mac folder, \($0)." } ?? ""
        return "Cloned \(given.value.map { "\($0) of " } ?? "")\(name) to \(new).\(share) Start it with `noodle machine start \(new)`."
    }
    // A snapshot does not change while the machine runs, so there is nothing to stop.
    if given.value != nil { out(attempt(clone)) } else { whileOff(name, args, work: clone) }
}
