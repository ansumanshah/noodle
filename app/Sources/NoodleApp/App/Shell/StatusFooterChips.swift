import Foundation
import NoodleModels

/// One runtime in the status footer: an icon with a state dot, an optional count badge and at most a short word.
/// The full state words go to the tooltip and VoiceOver.
struct FooterChip: Identifiable, Equatable {
    enum Kind: String, CaseIterable { case model, linuxVM, macVM, machines, kubernetes, runners }
    var kind: Kind
    /// The runtime's name, read by VoiceOver as the button label.
    var label: String
    /// The few words the chip shows beside its icon: the model's name, "1 job". Nil for icon-only chips.
    var text: String?
    /// A count drawn as a badge: running containers, machines and jobs.
    var badge: Int?
    /// The state in full words.
    var state: String
    var running = false
    var busy = false
    var id: Kind { kind }
    /// VoiceOver value and tooltip: the shown words, then the state.
    var value: String { [text, state].compactMap { $0 }.joined(separator: ", ") }
}

/// Everything the footer chips read, as plain values. `AppEnvironment.footerState` fills it from the stores.
struct FooterState {
    struct Runtime: Equatable {
        var state: String
        var running = false
        var busy = false
    }
    /// Nil until the Models store exists, so the footer never loads chat history on its own.
    var model: (name: String, Runtime)?
    var linuxVM = Runtime(state: String(localized: "Offline"))
    var containers = 0
    var vmMemoryUsed: Int?
    var vmMemoryLimit: Int?
    var macVM: Runtime?
    var machines = 0
    var machinesRunning = 0
    /// Nil unless a cluster exists.
    var kubernetes: Runtime?
    /// Runners show once a repo is added or the helper is on.
    var runnersShown = false
    var runnersOn = false
    var runnersBusy = false
    var runnerJobs = 0

    var chips: [FooterChip] {
        var chips: [FooterChip] = []
        if let (name, server) = model {
            chips.append(FooterChip(kind: .model, label: String(localized: "Model server"), text: name, state: server.state,
                                    running: server.running, busy: server.busy))
        }
        chips.append(FooterChip(kind: .linuxVM, label: String(localized: "Linux VM"),
                                badge: linuxVM.running && containers > 0 ? containers : nil, state: linuxVMState,
                                running: linuxVM.running, busy: linuxVM.busy))
        if let macVM {
            chips.append(FooterChip(kind: .macVM, label: String(localized: "macOS VM"), state: macVM.state,
                                    running: macVM.running, busy: macVM.busy))
        }
        if machines > 0 {
            let count = machines == 1 ? String(localized: "1 machine") : String(localized: "\(machines) machines")
            chips.append(FooterChip(kind: .machines, label: String(localized: "Linux machines"),
                                    badge: machinesRunning > 0 ? machinesRunning : nil,
                                    state: count + ", " + String(localized: "\(machinesRunning) running"), running: machinesRunning > 0))
        }
        if let kubernetes {
            chips.append(FooterChip(kind: .kubernetes, label: String(localized: "Kubernetes"), state: kubernetes.state,
                                    running: kubernetes.running, busy: kubernetes.busy))
        }
        if runnersShown {
            let jobs = runnerJobs == 1 ? String(localized: "1 job") : String(localized: "\(runnerJobs) jobs")
            chips.append(FooterChip(kind: .runners, label: String(localized: "Runners"), text: runnersOn && runnerJobs > 0 ? jobs : nil,
                                    badge: runnersOn && runnerJobs > 0 ? runnerJobs : nil,
                                    state: runnersOn ? String(localized: "Runners on") : String(localized: "Runners off"),
                                    running: runnersOn, busy: runnersBusy))
        }
        return chips
    }

    /// "Running, 3 containers, 1 GB / 4 GB" while running, else the state alone.
    private var linuxVMState: String {
        guard linuxVM.running else { return linuxVM.state }
        let count = containers == 1 ? String(localized: "1 container") : String(localized: "\(containers) containers")
        let memory = vmMemoryLimit.map { limit in (vmMemoryUsed.map { Fmt.bytes($0) + " / " } ?? "") + Fmt.bytes(limit) }
        return [linuxVM.state, count, memory].compactMap { $0 }.joined(separator: ", ")
    }
}

extension FooterChip.Kind {
    /// The page a chip's popover opens.
    var route: Route {
        switch self {
        case .model: .connections
        case .linuxVM: .overview
        case .macVM, .machines: .machines
        case .kubernetes: .kubernetes
        case .runners: .runners
        }
    }
}

extension FooterState {
    /// The model chip from a status read off the CLI, before the Models store exists. No model loaded, no chip.
    static func modelServer(cli status: LocalModelStatus?) -> (name: String, Runtime)? {
        guard let status, let name = status.model else { return nil }
        let busy = status.phase == .starting
        return (name, Runtime(state: status.label(busy: busy), running: status.phase == .ready, busy: busy))
    }
}

extension AppEnvironment {
    /// `cliModel` is used only while the Models store does not exist; once it does, the store's status wins.
    func footerState(cliModel: LocalModelStatus? = nil) -> FooterState {
        var s = FooterState()
        if let store = ModelsPage.existingStore(demo: demo) {
            let status = store.status
            let busy = store.activity == .command(.stop) || status.phase == .starting
            let name = status.model.flatMap { id in store.models.first { $0.id == id }?.name ?? LocalModel.displayName(forID: id) }
                ?? store.selectedModel.flatMap { $0.installed ? $0.name : nil }   // the library also selects a suggestion
            if let name { s.model = (name, .init(state: status.label(busy: busy), running: status.phase == .ready, busy: busy)) }
        } else {
            s.model = FooterState.modelServer(cli: cliModel)
        }
        s.linuxVM = .init(state: connection.vmStateText, running: connection.vmRunningNow, busy: connection.engineBusy)
        s.containers = containers.runningCount
        if connection.vmRunningNow, let vm = connection.vmReadiness {
            s.vmMemoryLimit = vm.memoryLimitBytes
            s.vmMemoryUsed = vm.usage?.memoryUsed.flatMap { Int(exactly: $0) }
        }
        if macMachine.files != nil || macMachine.isActive {
            s.macVM = .init(state: macMachine.statusText, running: macMachine.isRunning, busy: macMachine.operation != nil)
        }
        s.machines = machines.items.count
        s.machinesRunning = machines.items.filter(\.isRunning).count
        // shortcut: the snapshot loads only on the Kubernetes page, so the chip appears after a first visit there.
        if let snapshot = kubernetes.snapshot, snapshot.exists {
            s.kubernetes = .init(state: kubernetes.action != nil ? String(localized: "Working") : snapshot.state,
                                 running: kubernetes.action == nil && snapshot.running, busy: kubernetes.action != nil)
        }
        s.runnersOn = runnerRepos.on
        s.runnersShown = runnerRepos.on || !runnerRepos.items.isEmpty
        s.runnersBusy = runnerRepos.busy
        s.runnerJobs = runnerRepos.jobs
        return s
    }
}
