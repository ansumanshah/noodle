import SwiftUI

/// The bar across the bottom of the window: every runtime that exists or runs on the left, this Mac's CPU, memory
/// and free disk on the right, then Settings. Visible in every mode.
struct StatusFooter: View {
    let env: AppEnvironment
    @State private var stats: HostStatsStore
    @State private var open: FooterChip.Kind?
    @State private var memoryOpen = false
    @Environment(\.openSettings) private var openSettings

    /// What a narrower window gives up, in order: the charts, then the numbers, then the chips' words.
    enum Level { case full, numbers, chips, icons }
    /// Chips and buttons sit inside the bar with a margin, so their hover fill never touches the divider or the window edge.
    static let itemHeight = Control.chipHeight - 2 * Space.xxs

    init(env: AppEnvironment) {
        self.env = env
        _stats = State(initialValue: HostStatsStore(dataPath: env.paths.root.path, demo: env.demo))
    }

    private var showsSetup: Bool { env.connection.needsSetup && env.nav.mode == .containers }

    var body: some View {
        let chips = env.footerState(cliModel: stats.cliModelStatus).chips
        // Whole words or nothing: each level is tried at its natural width, and the first that fits is drawn.
        ViewThatFits(in: .horizontal) {
            bar(chips, level: .full)
            bar(chips, level: .numbers)
            bar(chips, level: .chips)
            bar(chips, level: .icons)
        }
        .frame(height: Control.chipHeight)
        .padding(.horizontal, Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WorkspaceStyle.sidebar)
        .overlay(alignment: .top) { Divider() }
        .background(KubernetesWindowVisibility { stats.setVisible($0) }.frame(width: 0, height: 0))
        .motion(Motion.snappy, value: chips)
        .motion(Motion.snappy, value: showsSetup)
        // Runner state is read from files: once on appear and per mode change, every 3 s while a Runners page shows.
        .task(id: env.sidebarRuntime == .runners) {
            env.runnerRepos.reload(env: env)
            guard env.sidebarRuntime == .runners else { return }
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(3)); env.runnerRepos.reload(env: env) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Status")
    }

    private func bar(_ chips: [FooterChip], level: Level) -> some View {
        HStack(spacing: Space.xxs) {
            if showsSetup {
                Button("Set Up Noodle…") { env.nav.requestSetup() }
                    .buttonStyle(.plain).font(.caption.weight(.semibold)).fixedSize()
                    .padding(.horizontal, Space.xs).frame(height: StatusFooter.itemHeight).contentShape(Rectangle())
                    .hoverFill(outset: 0)
                    .disabled(!env.nav.canChangeInstallation)
                    .transition(.row)
            }
            ForEach(chips) { chip in
                FooterChipButton(chip: chip, showsText: level != .icons,
                                 isOpen: Binding(get: { open == chip.kind }, set: { open = $0 ? chip.kind : nil })) {
                    FooterChipPopover(kind: chip.kind, env: env) { open = nil }
                }
            }
            Spacer(minLength: Space.m)
            statsView(level)
            Button("Settings", systemImage: "gearshape") { openSettings() }
                .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary)
                .padding(.horizontal, Space.xs).frame(height: StatusFooter.itemHeight).contentShape(Rectangle())
                .hoverFill(outset: 0)
                .help("Settings (⌘,)")
                .accessibilityIdentifier("footer-settings")
        }
    }

    @ViewBuilder private func statsView(_ level: Level) -> some View {
        if let s = stats.stats, level == .full || level == .numbers {
            let charts = level == .full
            HStack(spacing: Space.m) {
                stat(HostStats.cpuText(s.cpuPercent), label: "Mac CPU") {
                    if charts { FooterSparkline(values: s.cpuHistory.map { Double($0) / 100 }, style: .bars) }
                }
                Button { memoryOpen.toggle() } label: {
                    stat(HostStats.memoryText(used: s.memoryUsed, total: s.memoryTotal), label: "Mac memory") {
                        if charts { FooterSparkline(values: s.memoryHistory, style: .line) }
                    }
                    .padding(.horizontal, Space.xs).frame(height: StatusFooter.itemHeight).contentShape(Rectangle())
                }
                .buttonStyle(.plain).hoverFill(outset: 0)
                .help("Mac memory: see what uses it and free some")
                .accessibilityIdentifier("footer-memory")
                .popover(isPresented: $memoryOpen, arrowEdge: .top) { FreeMemoryLive(env: env, total: s.memoryTotal, used: s.memoryUsed) }
                if let free = s.diskFree {
                    stat(HostStats.diskText(free: free), label: "Free disk space") {
                        if charts, let used = s.diskUsedShare { FooterMeter(share: used) }
                    }
                }
            }
            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            .padding(.trailing, Space.xs)
        }
    }

    private func stat(_ text: String, label: LocalizedStringKey, @ViewBuilder chart: () -> some View) -> some View {
        HStack(spacing: Space.xxs) {
            chart()
            Text(verbatim: text).lineLimit(1).fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label)).accessibilityValue(Text(verbatim: text))
        .help(Text(label))
    }
}
