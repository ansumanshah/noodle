import SwiftUI

/// One runtime chip in the status footer: the product's icon in its colour with a state dot, a count badge and at
/// most a short word. Clicking it opens that runtime's card in a popover.
struct FooterChipButton<Popover: View>: View {
    let chip: FooterChip
    var showsText = true
    @Binding var isOpen: Bool
    @ViewBuilder var popover: () -> Popover

    var body: some View {
        Button { isOpen.toggle() } label: {
            HStack(spacing: Space.xxs) {
                icon
                if let badge = chip.badge {
                    Text(verbatim: "\(badge)").font(.caption2.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(chip.kind.tone.ink)
                        .padding(.horizontal, Space.xxs)
                        .background(Capsule().fill(chip.kind.tone.soft))
                }
                if showsText, let text = chip.words { Text(verbatim: text).foregroundStyle(.secondary) }
            }
            .font(.caption)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, Space.xs)
            .frame(height: StatusFooter.itemHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverFill(outset: 0)
        .popover(isPresented: $isOpen, arrowEdge: .top) { popover() }
        .accessibilityLabel(Text(verbatim: chip.label))
        .accessibilityValue(Text(verbatim: chip.value))
        .accessibilityIdentifier("footer-\(chip.kind.rawValue)")
        .help(chip.label + " · " + chip.value)
        .transition(.row)
    }

    /// The product symbol, with a green or gray dot on its corner, or a spinner while it starts or stops.
    @ViewBuilder private var icon: some View {
        if chip.busy {
            ProgressView().controlSize(.mini).frame(width: Space.panel, height: Space.panel)
        } else {
            Image(systemName: chip.kind.symbol)
                .foregroundStyle(chip.kind.tone.base)
                .frame(width: Space.panel, height: Space.panel)
                .overlay(alignment: .bottomTrailing) {
                    StateDot(state: chip.running ? "running" : "exited", size: Space.xs)
                        .padding(Control.hairline)
                        .background(Circle().fill(WorkspaceStyle.sidebar))
                        .offset(x: Space.xxs / 2, y: Space.xxs / 2)
                }
        }
    }
}

extension FooterChip {
    /// The words beside the icon. The top bar carries no status, so the model and containers say theirs here.
    var words: String? {
        let state = (state.split(separator: ",").first.map(String.init) ?? state).lowercased()
        switch kind {
        case .model: return [text, state].compactMap { $0 }.joined(separator: " ")
        // Count chips: the badge is the count, the words are lowercase and follow it ("7 containers running").
        case .linuxVM:
            guard let n = badge else {
                return running ? String(localized: "no containers running") : String(localized: "containers") + " " + state
            }
            return n == 1 ? String(localized: "container running") : String(localized: "containers running")
        case .machines:
            guard let n = badge else { return state }
            return n == 1 ? String(localized: "machine running") : String(localized: "machines running")
        case .runners:
            guard let n = badge else { return nil }
            return n == 1 ? String(localized: "job running") : String(localized: "jobs running")
        case .kubernetes: return label
        default: return text
        }
    }
}

extension FooterChip.Kind {
    var symbol: String {
        switch self {
        case .model: Route.Mode.models.symbol
        case .linuxVM: Route.Mode.containers.symbol
        case .macVM: "laptopcomputer"
        case .machines: Route.machines.symbol
        case .kubernetes: Route.kubernetes.symbol
        case .runners: Route.Mode.runners.symbol
        }
    }

    /// The colour of the product the runtime belongs to.
    var tone: WorkspaceStyle.Tone { route.mode.tone }
}

/// What a chip's popover holds: the runtime's card, with all its controls, and a button to its page.
struct FooterChipPopover: View {
    let kind: FooterChip.Kind
    let env: AppEnvironment
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            card
            Button(String(localized: "Open \(kind.route.title)")) {
                close()
                env.nav.selectedProject = nil
                if kind == .macVM { env.nav.machinePlatform = .macOS }
                if kind == .machines { env.nav.machinePlatform = .linux }
                Motion.animate(Motion.standard) { env.nav.route = kind.route }
            }
            .buttonStyle(ControlButtonStyle(tint: .primary, fill: true))
        }
        .padding(Space.panel)
        .frame(width: FooterChipPopover.width)
    }

    static let width: CGFloat = 260

    @ViewBuilder private var card: some View {
        switch kind {
        case .model: ModelServerStatusCard(env: env)
        case .linuxVM:
            LinuxVMStatusCard(connection: env.connection, env: env) { close(); env.nav.showDockerDefault = true }
        case .macVM: MacVMStatusCard(store: env.macMachine)
        case .machines: LinuxMachineStatusCard(env: env)
        case .kubernetes: KubernetesStatusCard(env: env)
        case .runners: RunnersStatusCard(env: env)
        }
    }
}
